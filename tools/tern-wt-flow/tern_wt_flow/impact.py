"""Fast read-only CodeGraph impact analysis for Worktrunk Flow (PC & Mobile).

Reads `<primaryRoot>/.codegraph/codegraph.db` via stdlib sqlite3 (read-only URI)
so linked `.worktrees/*` automatically reuse the primary checkout's CodeGraph
index with sub-20ms latency and zero Node startup overhead.
"""

from __future__ import annotations

from collections import defaultdict
from pathlib import Path
import sqlite3
from typing import Any
from urllib.parse import quote

from .git_ops import is_test_file

_EDGE_KINDS = ("calls", "imports", "references", "extends", "implements", "instantiates")


def _discover_nuxt_layer_apps(primary_root: Path) -> tuple[str, ...]:
    """Dynamically discover app scopes under `<primary_root>/apps/` (no hardcoded names)."""
    apps_dir = primary_root / "apps"
    if not apps_dir.is_dir():
        return ()
    try:
        return tuple(
            sorted(
                p.name
                for p in apps_dir.iterdir()
                if p.is_dir() and not p.name.startswith(".")
            )
        )
    except OSError:
        return ()


def find_codegraph_db(primary_root: str | Path, worktree_path: str | Path | None = None) -> Path | None:
    """Prefer worktree's own .codegraph if present, else primary checkout's."""
    candidates: list[Path] = []
    if worktree_path:
        candidates.append(Path(worktree_path).resolve() / ".codegraph" / "codegraph.db")
    candidates.append(Path(primary_root).resolve() / ".codegraph" / "codegraph.db")
    for cand in candidates:
        if cand.is_file():
            return cand
    return None


def _connect_ro(db_path: Path) -> sqlite3.Connection | None:
    try:
        uri = f"file:{quote(str(db_path.resolve()))}?mode=ro"
        con = sqlite3.connect(uri, uri=True, timeout=1.0)
        con.execute("PRAGMA query_only = ON")
        con.execute("PRAGMA busy_timeout = 400")
        return con
    except sqlite3.Error:
        return None


def _detect_repo_kind(primary_root: Path, repo_id: str) -> str:
    if (primary_root / "lib" / "common-layer").is_dir() and (primary_root / "apps").is_dir():
        return "nuxt_layers"
    if repo_id == "tern" or (
        (primary_root / "Cargo.toml").is_file()
        and (primary_root / "app" / "tern").is_dir()
        and (primary_root / "lib").is_dir()
    ):
        return "tern"
    return "generic"


def _scopes_for_path(path: str, repo_kind: str, layer_apps: tuple[str, ...] = ()) -> list[str]:
    norm = path.replace("\\", "/").lstrip("./")
    if repo_kind == "nuxt_layers":
        if norm.startswith("apps/"):
            parts = norm.split("/")
            if len(parts) >= 2:
                return [parts[1]]
        if norm.startswith("lib/common-layer/"):
            return list(layer_apps)
        if norm.startswith("lib/"):
            parts = norm.split("/")
            if len(parts) >= 2 and parts[1].endswith("-layer"):
                layer_kind = parts[1][: -len("-layer")]
                if layer_kind:
                    return [app for app in layer_apps if app.endswith(f"-{layer_kind}")]
        return []
    if repo_kind == "tern":
        parts = norm.split("/")
        if len(parts) >= 2 and parts[0] in ("app", "lib", "sdk", "tools"):
            return [f"{parts[0]}/{parts[1]}"]
        return []
    parts = norm.split("/")
    if len(parts) >= 2:
        return [f"{parts[0]}/{parts[1]}"]
    return [parts[0]] if parts and parts[0] else []


def _tern_flags(paths: list[str], caller_paths: set[str]) -> list[str]:
    all_p = [*paths, *caller_paths]
    flags: list[str] = []
    if any(p.startswith("tools/android/") for p in all_p):
        flags.append("android")
    if any(p.startswith("app/tern-surface/") for p in all_p):
        flags.append("surface")
    if any(p.startswith("lib/platform/") for p in all_p):
        flags.append("platform")
    if any(p.startswith("sdk/plugins/") for p in all_p):
        flags.append("plugins")
    return flags


def analyze_diff_impact(
    primary_root: str | Path,
    changed_files: list[str],
    *,
    worktree_path: str | Path | None = None,
    repo_id: str = "",
    db_path: Path | None = None,
    max_depth: int = 2,
) -> dict[str, Any]:
    """Compute structural blast radius for changed diff files.

    Never fails fatally: returns `available=False` when neither CodeGraph nor
    repo-specific layer scope yields useful signal.
    """
    primary = Path(primary_root).resolve()
    repo_kind = _detect_repo_kind(primary, repo_id)
    layer_apps = _discover_nuxt_layer_apps(primary) if repo_kind == "nuxt_layers" else ()
    prod_files = [p.replace("\\", "/").lstrip("./") for p in changed_files if p and not is_test_file(p)]

    if not prod_files:
        return {
            "ok": True,
            "available": False,
            "source": "none",
            "totalCallers": 0,
            "affectedFileCount": 0,
            "scopeKind": "apps" if repo_kind == "nuxt_layers" else ("crates" if repo_kind == "tern" else "areas"),
            "scopeTotal": len(layer_apps) if repo_kind == "nuxt_layers" else 0,
            "scopes": [],
            "flags": [],
            "fileImpact": {},
            "topFiles": [],
            "summary": "",
        }

    resolved_db = db_path if db_path is not None else find_codegraph_db(primary, worktree_path)
    con = _connect_ro(resolved_db) if resolved_db and resolved_db.is_file() else None

    file_callers: dict[str, set[str]] = defaultdict(set)
    all_caller_files: set[str] = set()
    used_codegraph = False

    if con is not None:
        try:
            used_codegraph = True
            changed_set = set(prod_files)
            edge_ph = ",".join("?" for _ in _EDGE_KINDS)

            for fpath in prod_files[:80]:
                # All symbol nodes defined in this changed file (incl. file/component nodes)
                seed_rows = con.execute(
                    "SELECT id FROM nodes WHERE file_path = ? AND kind != 'import' LIMIT 200",
                    [fpath],
                ).fetchall()
                frontier = [r[0] for r in seed_rows]
                visited_nodes = set(frontier)
                if not frontier:
                    continue

                for _depth in range(max(1, min(max_depth, 2))):
                    if not frontier:
                        break
                    ph = ",".join("?" for _ in frontier)
                    rows = con.execute(
                        f"SELECT DISTINCT e.source, n.file_path "
                        f"FROM edges e JOIN nodes n ON n.id = e.source "
                        f"WHERE e.target IN ({ph}) AND e.kind IN ({edge_ph}) "
                        f"LIMIT 400",
                        [*frontier, *_EDGE_KINDS],
                    ).fetchall()
                    next_frontier: list[str] = []
                    for src_id, src_file in rows:
                        if not src_file or is_test_file(src_file):
                            continue
                        norm_src = src_file.replace("\\", "/").lstrip("./")
                        if norm_src != fpath:
                            file_callers[fpath].add(norm_src)
                            if norm_src not in changed_set:
                                all_caller_files.add(norm_src)
                        if src_id not in visited_nodes and len(next_frontier) < 120:
                            visited_nodes.add(src_id)
                            next_frontier.append(src_id)
                    frontier = next_frontier
        except sqlite3.Error:
            used_codegraph = False
        finally:
            con.close()

    # Build scope -> changed files mapping
    scope_to_files: dict[str, set[str]] = defaultdict(set)
    file_scopes: dict[str, set[str]] = defaultdict(set)

    for fpath in prod_files:
        for sc in _scopes_for_path(fpath, repo_kind, layer_apps):
            scope_to_files[sc].add(fpath)
            file_scopes[fpath].add(sc)
        for caller_fp in file_callers.get(fpath, ()):
            for sc in _scopes_for_path(caller_fp, repo_kind, layer_apps):
                scope_to_files[sc].add(fpath)
                file_scopes[fpath].add(sc)

    total_callers = sum(len(v) for v in file_callers.values())
    flags = _tern_flags(prod_files, all_caller_files) if repo_kind == "tern" else []

    scopes_list = [
        {
            "name": name,
            "fileCount": len(fset),
            "files": sorted(fset),
        }
        for name, fset in sorted(scope_to_files.items(), key=lambda kv: (-len(kv[1]), kv[0]))
    ]

    file_impact: dict[str, dict[str, Any]] = {}
    for fpath in prod_files:
        callers = sorted(file_callers.get(fpath, ()))
        scopes = sorted(file_scopes.get(fpath, ()))
        file_impact[fpath] = {
            "callers": len(callers),
            "sampleCallers": callers[:6],
            "scopes": scopes,
        }

    top_files = [
        {
            "path": fpath,
            "callers": info["callers"],
            "scopes": info["scopes"],
        }
        for fpath, info in sorted(
            file_impact.items(),
            key=lambda kv: (-kv[1]["callers"], -len(kv[1]["scopes"]), kv[0]),
        )
        if info["callers"] > 0
    ][:8]

    scope_kind = "apps" if repo_kind == "nuxt_layers" else ("crates" if repo_kind == "tern" else "areas")
    scope_total = len(layer_apps) if repo_kind == "nuxt_layers" else 0

    parts: list[str] = []
    if repo_kind == "nuxt_layers" and scopes_list:
        if scope_total > 0:
            parts.append(f"{len(scopes_list)}/{scope_total} apps")
        else:
            parts.append(f"{len(scopes_list)} apps")
    elif scopes_list:
        label = "crates" if repo_kind == "tern" else "areas"
        parts.append(f"{len(scopes_list)} {label}")
    if used_codegraph:
        parts.append(f"{total_callers} callers")
    if flags:
        parts.append(" · ".join(flags[:3]))

    available = bool(used_codegraph or (repo_kind in ("nuxt_layers", "tern") and scopes_list))
    return {
        "ok": True,
        "available": available,
        "source": "codegraph" if used_codegraph else ("layers" if available else "none"),
        "totalCallers": total_callers,
        "affectedFileCount": len(all_caller_files),
        "scopeKind": scope_kind,
        "scopeTotal": scope_total,
        "scopes": scopes_list[:12],
        "flags": flags,
        "fileImpact": file_impact,
        "topFiles": top_files,
        "summary": " · ".join(parts),
    }
