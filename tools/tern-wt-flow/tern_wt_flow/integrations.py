"""Tern sessions, Linear status, GitLab MR/CI, and cross-repo overview."""

from __future__ import annotations

import json
from pathlib import Path
import re
import shutil
import subprocess
from typing import Any

from .git_ops import detect_default_branch, list_worktrees, resolve_repo_roots
from .registry import classify_repo, load_work_registry


def _run_cmd(argv: list[str], *, cwd: str | Path | None = None, timeout: float = 5.0) -> subprocess.CompletedProcess[str] | None:
    try:
        return subprocess.run(
            argv,
            cwd=str(cwd) if cwd else None,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=timeout,
            check=False,
        )
    except Exception:
        return None


def list_tern_panes() -> list[dict[str, Any]]:
    tern_bin = shutil.which("tern")
    if not tern_bin:
        return []
    res = _run_cmd([tern_bin, "ls", "--json"], timeout=2.0)
    if not res or res.returncode != 0:
        return []
    try:
        data = json.loads(res.stdout)
    except Exception:
        return []
    panes: list[dict[str, Any]] = []

    def walk(obj: Any) -> None:
        if isinstance(obj, list):
            for item in obj:
                walk(item)
        elif isinstance(obj, dict):
            if "id" in obj and ("cwd" in obj or "program" in obj or "title" in obj):
                if isinstance(obj.get("id"), int) and ("cwd" in obj or "program" in obj):
                    panes.append(obj)
            for v in obj.values():
                if isinstance(v, (list, dict)):
                    walk(v)

    walk(data)
    return panes


def detect_agent_kind(pane: dict[str, Any]) -> str | None:
    prog = str(pane.get("program") or "").lower()
    title = str(pane.get("title") or "").lower()
    kind = str(pane.get("kind") or "").lower()
    combined = f"{prog} {title} {kind}"
    if "agy" in combined or "antigravity" in combined:
        return "agy"
    if "omp" in combined or "oh-my-pi" in combined:
        return "omp"
    if "claude" in combined:
        return "claude"
    if "codex" in combined:
        return "codex"
    # Native Tern ACP/omp sessions launched from fish often keep program=/bin/fish
    # while carrying a descriptive session title (not a bare shell path).
    if pane.get("live") and pane.get("exited") is None:
        t_raw = str(pane.get("title") or "").strip()
        if t_raw and not t_raw.startswith(("/", "~")) and t_raw not in ("fish", "bash", "zsh", "sh"):
            return "session"
    return None


def map_agents_by_worktree(
    panes: list[dict[str, Any]] | None = None,
) -> tuple[dict[str, list[dict[str, Any]]], dict[str, list[dict[str, Any]]]]:
    """Return (by_worktree_path, by_common_dir) maps of live Tern session panes."""
    rows = panes if panes is not None else list_tern_panes()
    by_wt: dict[str, list[dict[str, Any]]] = {}
    by_common: dict[str, list[dict[str, Any]]] = {}
    seen_ids: set[int] = set()
    for p in rows:
        pid = p.get("id")
        if not isinstance(pid, int) or pid in seen_ids:
            continue
        seen_ids.add(pid)
        if p.get("exited") is not None:
            continue
        harness = detect_agent_kind(p)
        cwd = str(p.get("cwd") or "").strip()
        if not harness or not cwd:
            continue
        roots = resolve_repo_roots(cwd)
        entry = {
            "pane": pid,
            "harness": harness,
            "title": str(p.get("title") or harness),
            "cwd": cwd,
            "focused": bool(p.get("focused")),
            "busy": bool(p.get("busy")),
        }
        if roots:
            wt_key = str(Path(roots["worktreePath"]).resolve())
            common_key = str(Path(roots["commonDir"]).resolve())
            by_wt.setdefault(wt_key, []).append(entry)
            by_common.setdefault(common_key, []).append(entry)
        else:
            by_wt.setdefault(str(Path(cwd).expanduser()), []).append(entry)
    return by_wt, by_common


def fetch_linear_status(wt_path: str | Path) -> dict[str, Any] | None:
    wt_bin = shutil.which("wt")
    if not wt_bin:
        return None
    res = _run_cmd([wt_bin, "linear", "--", "status", "--root", str(wt_path)], cwd=wt_path, timeout=6.0)
    if not res:
        return None
    raw = (res.stdout or "").strip()
    if not raw:
        return None
    try:
        parsed = json.loads(raw)
        if isinstance(parsed, dict):
            return {"ok": True, "data": parsed}
    except Exception:
        pass
    # Parse human-readable fallback
    m_id = re.search(r"\b([A-Z]{2,8}-\d+)\b", raw)
    m_url = re.search(r"https://linear\.app/\S+", raw)
    return {
        "ok": res.returncode == 0,
        "identifier": m_id.group(1) if m_id else None,
        "url": m_url.group(0) if m_url else None,
        "summary": raw.splitlines()[0][:140] if raw else "",
        "raw": raw[:800],
    }


def fetch_gitlab_mr(wt_path: str | Path, branch: str | None) -> dict[str, Any] | None:
    if not branch:
        return None
    glab_bin = shutil.which("glab")
    if not glab_bin:
        return {"ok": False, "error": "glab not found"}
    res = _run_cmd(
        [glab_bin, "mr", "list", "--source-branch", branch, "--all", "--output", "json"],
        cwd=wt_path,
        timeout=8.0,
    )
    if not res:
        return {"ok": False, "error": "glab timeout"}
    if res.returncode != 0:
        return {"ok": False, "error": (res.stderr or res.stdout or "glab failed").strip()[:240]}
    try:
        items = json.loads(res.stdout or "[]")
    except Exception as exc:
        return {"ok": False, "error": f"invalid glab json: {exc}"}
    if not isinstance(items, list) or not items:
        return {"ok": True, "mr": None}
    # Prefer opened MR, else latest
    items.sort(key=lambda m: (0 if m.get("state") == "opened" else 1, -int(m.get("iid") or 0)))
    mr = items[0]
    iid = mr.get("iid")
    detail = mr
    if iid is not None and mr.get("state") == "opened":
        v = _run_cmd([glab_bin, "mr", "view", str(iid), "--output", "json"], cwd=wt_path, timeout=8.0)
        if v and v.returncode == 0:
            try:
                parsed = json.loads(v.stdout)
                if isinstance(parsed, dict):
                    detail = parsed
            except Exception:
                pass
    pipe = detail.get("head_pipeline") or detail.get("pipeline") or {}
    return {
        "ok": True,
        "mr": {
            "iid": detail.get("iid"),
            "title": detail.get("title"),
            "state": detail.get("state"),
            "draft": bool(detail.get("draft") or detail.get("work_in_progress")),
            "sourceBranch": detail.get("source_branch"),
            "targetBranch": detail.get("target_branch"),
            "headSha": detail.get("sha") or pipe.get("sha"),
            "webUrl": detail.get("web_url"),
            "mergeStatus": detail.get("detailed_merge_status") or detail.get("merge_status"),
            "hasConflicts": bool(detail.get("has_conflicts")),
            "pipelineStatus": pipe.get("status"),
            "pipelineUrl": pipe.get("web_url"),
            "pipelineId": pipe.get("id"),
        },
    }


def fetch_extras(wt_path: str | Path) -> dict[str, Any]:
    roots = resolve_repo_roots(wt_path)
    if not roots:
        return {"ok": False, "error": "not a git repo"}
    reg = load_work_registry()
    cls = classify_repo(roots["primaryRoot"], registry=reg)
    br_res = _run_cmd(["git", "-C", roots["worktreePath"], "branch", "--show-current"], timeout=2.0)
    branch = br_res.stdout.strip() if br_res and br_res.returncode == 0 else None
    out: dict[str, Any] = {
        "ok": True,
        "worktreePath": roots["worktreePath"],
        "branch": branch,
        "linear": None,
        "gitlab": None,
    }
    if cls.work_entry and cls.work_entry.linear:
        out["linear"] = fetch_linear_status(roots["worktreePath"])
    if cls.repo_class == "work" and cls.forge == "gitlab" and branch and branch != cls.default_branch:
        out["gitlab"] = fetch_gitlab_mr(roots["worktreePath"], branch)
    return out


def build_overview() -> dict[str, Any]:
    """Fast scan of active worktrees across work + personal repos for widget & switcher."""
    reg = load_work_registry()
    panes = list_tern_panes()
    agents_by_wt, agents_by_common = map_agents_by_worktree(panes)

    candidate_roots: list[Path] = []
    seen_roots: set[str] = set()

    def add_root(p: Path) -> None:
        if not p.is_dir():
            return
        roots = resolve_repo_roots(p)
        if not roots:
            return
        pr = str(Path(roots["primaryRoot"]).resolve())
        if pr not in seen_roots:
            seen_roots.add(pr)
            candidate_roots.append(Path(pr))

    # 1. Repos from active Tern panes first (highest relevance)
    for p in panes:
        cwd = str(p.get("cwd") or "").strip()
        if cwd:
            add_root(Path(cwd))

    # 2. Registered work repos
    for entry in reg.repos:
        add_root(entry.path)

    # 3. Personal repos with linked worktrees or in ~/dev/qol/workflow
    for base in (Path.home() / "dev/qol/workflow", Path.home() / "dev/qol/linux", Path.home() / "dev/ai"):
        if base.is_dir():
            for child in sorted(base.iterdir()):
                if child.is_dir() and ((child / ".git").exists() or (child / ".worktrees").is_dir()):
                    add_root(child)

    active: list[dict[str, Any]] = []
    dirty_total = 0
    work_active = 0
    personal_active = 0

    for root in candidate_roots:
        cls = classify_repo(root, registry=reg)
        default_branch = detect_default_branch(root, cls.default_branch)
        common_key = str((root / ".git").resolve())
        repo_agents = agents_by_common.get(common_key, [])
        wts = list_worktrees(root, default_branch, agent_panes_by_wt=agents_by_wt)
        for wt in wts:
            has_direct_agent = bool(wt["agents"])
            has_repo_agent = bool(repo_agents)
            interesting = (not wt["isPrimary"]) or wt["dirty"] or wt["ahead"] > 0 or has_direct_agent
            if not interesting:
                continue
            if wt["dirty"]:
                dirty_total += 1
            if cls.repo_class == "work":
                work_active += 1
            elif cls.repo_class == "personal":
                personal_active += 1
            active.append(
                {
                    "repoId": cls.repo_id,
                    "repoClass": cls.repo_class,
                    "forge": cls.forge,
                    "defaultBranch": default_branch,
                    "primaryRoot": str(root),
                    "hasRepoAgent": has_repo_agent,
                    "repoAgents": repo_agents,
                    **wt,
                }
            )

    # Sort: live-session repos first (especially linked dirty/ahead worktrees), then dirty, then ahead
    active.sort(
        key=lambda w: (
            0 if (w["agents"] or (w["hasRepoAgent"] and not w["isPrimary"])) else (1 if w["hasRepoAgent"] else 2),
            0 if w["dirty"] else 1,
            0 if w["ahead"] > 0 else 1,
            0 if not w["isPrimary"] else 1,
            w["repoId"],
            w["shortName"],
        )
    )

    return {
        "ok": True,
        "summary": {
            "total": len(active),
            "dirty": dirty_total,
            "work": work_active,
            "personal": personal_active,
        },
        "worktrees": active[:40],
    }
