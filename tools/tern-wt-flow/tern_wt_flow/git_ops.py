"""Git & Worktrunk inspection and diff extraction."""

from __future__ import annotations

from pathlib import Path
import re
import subprocess
from typing import Any

from .registry import RegistryState, classify_repo, load_work_registry

MAX_PATCH_BYTES_DEFAULT = 80_000
MAX_PATCH_BYTES_FULL = 400_000
MAX_ALL_FILE_BYTES = 36_000
MAX_ALL_TOTAL_BYTES = 360_000
MAX_UNTRACKED_LINES = 400

_TEST_FILE_RE = re.compile(
    r"(^|/)(__tests__|__mocks__|__fixtures__|tests?|e2e|cypress|playwright)/"
    r"|\.(test|spec|e2e|cy)\.[^/]+$"
    r"|(^|/)test_[^/]+\.(py|ts|js|tsx|jsx|rs|go|sh|luau)$"
    r"|_test\.(py|go|rs|ts|js|tsx|jsx|sh)$"
    r"|(^|/)(tests)\.(py|rs|ts|js)$"
    r"|\.snap$",
    re.IGNORECASE,
)


def is_test_file(path: str) -> bool:
    return bool(_TEST_FILE_RE.search(path.replace("\\", "/")))


def _git(cwd: str | Path, args: list[str], *, timeout: float = 5.0) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", str(cwd), *args],
        capture_output=True,
        text=True,
        errors="replace",
        timeout=timeout,
        check=False,
    )


def resolve_repo_roots(cwd: str | Path) -> dict[str, Any] | None:
    p = Path(cwd).expanduser()
    if not p.exists():
        return None
    target = p if p.is_dir() else p.parent
    res = _git(
        target,
        ["rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel", "--git-dir"],
    )
    if res.returncode != 0:
        return None
    lines = [line.strip() for line in res.stdout.splitlines() if line.strip()]
    if len(lines) < 3:
        return None
    common_dir, toplevel, git_dir = Path(lines[0]), Path(lines[1]), Path(lines[2])
    primary_root = common_dir.parent if common_dir.name == ".git" else toplevel
    is_linked = git_dir.resolve() != common_dir.resolve()
    return {
        "commonDir": str(common_dir),
        "worktreePath": str(toplevel),
        "primaryRoot": str(primary_root),
        "isLinked": is_linked,
    }


def detect_default_branch(repo_path: str | Path, hint: str | None = None) -> str:
    if hint:
        return hint
    # Check origin/HEAD
    res = _git(repo_path, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"])
    if res.returncode == 0 and res.stdout.strip():
        ref = res.stdout.strip()
        if ref.startswith("origin/"):
            return ref.removeprefix("origin/")
        return ref
    for cand in ("main", "dev", "master"):
        r = _git(repo_path, ["show-ref", "--verify", "--quiet", f"refs/heads/{cand}"])
        if r.returncode == 0:
            return cand
        r2 = _git(repo_path, ["show-ref", "--verify", "--quiet", f"refs/remotes/origin/{cand}"])
        if r2.returncode == 0:
            return cand
    return "main"


def _base_ref(repo_path: str | Path, default_branch: str) -> str:
    for ref in (f"origin/{default_branch}", default_branch):
        res = _git(repo_path, ["rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"])
        if res.returncode == 0:
            return ref
    return "HEAD"


def _ahead_behind(wt_path: str | Path, base_ref: str) -> tuple[int, int]:
    res = _git(wt_path, ["rev-list", "--left-right", "--count", f"{base_ref}...HEAD"])
    if res.returncode != 0:
        return 0, 0
    parts = res.stdout.strip().split()
    if len(parts) != 2:
        return 0, 0
    try:
        return int(parts[1]), int(parts[0])  # ahead, behind
    except ValueError:
        return 0, 0


def _working_counts(wt_path: str | Path) -> dict[str, int]:
    res = _git(wt_path, ["status", "--porcelain=v1", "-z"])
    if res.returncode != 0:
        return {"staged": 0, "unstaged": 0, "untracked": 0, "total": 0}
    staged = unstaged = untracked = 0
    entries = res.stdout.split("\0")
    i = 0
    while i < len(entries):
        entry = entries[i]
        i += 1
        if len(entry) < 3:
            continue
        x, y = entry[0], entry[1]
        if x in ("R", "C"):
            i += 1  # skip source path in -z output
        if x == "?" and y == "?":
            untracked += 1
        else:
            if x != " ":
                staged += 1
            if y != " ":
                unstaged += 1
    return {
        "staged": staged,
        "unstaged": unstaged,
        "untracked": untracked,
        "total": staged + unstaged + untracked,
    }


def list_worktrees(
    primary_root: str | Path,
    default_branch: str,
    *,
    agent_panes_by_wt: dict[str, list[dict[str, Any]]] | None = None,
) -> list[dict[str, Any]]:
    res = _git(primary_root, ["worktree", "list", "--porcelain"])
    if res.returncode != 0:
        return []
    base = _base_ref(primary_root, default_branch)
    primary_resolved = str(Path(primary_root).resolve())
    items: list[dict[str, Any]] = []
    cur: dict[str, Any] = {}

    def flush() -> None:
        if not cur.get("path"):
            return
        wt_path = cur["path"]
        exists = Path(wt_path).is_dir()
        branch = cur.get("branch")
        head = cur.get("head", "")
        counts = _working_counts(wt_path) if exists else {"staged": 0, "unstaged": 0, "untracked": 0, "total": 0}
        ahead, behind = _ahead_behind(wt_path, base) if exists and head else (0, 0)
        resolved = str(Path(wt_path).resolve()) if exists else wt_path
        is_primary = resolved == primary_resolved
        short_name = branch or (head[:8] if head else Path(wt_path).name)
        agents = (agent_panes_by_wt or {}).get(resolved, [])
        items.append(
            {
                "path": wt_path,
                "branch": branch,
                "shortName": short_name,
                "headSha": head,
                "shortSha": head[:8] if head else "",
                "isPrimary": is_primary,
                "isDefaultBranch": branch == default_branch,
                "detached": bool(cur.get("detached")),
                "locked": bool(cur.get("locked")),
                "prunable": bool(cur.get("prunable")),
                "exists": exists,
                "ahead": ahead,
                "behind": behind,
                "dirty": counts["total"] > 0,
                "counts": counts,
                "agents": agents,
            }
        )

    for line in res.stdout.splitlines():
        if not line.strip():
            flush()
            cur = {}
            continue
        if line.startswith("worktree "):
            cur["path"] = line[len("worktree ") :].strip()
        elif line.startswith("HEAD "):
            cur["head"] = line[len("HEAD ") :].strip()
        elif line.startswith("branch "):
            ref = line[len("branch ") :].strip()
            cur["branch"] = ref.removeprefix("refs/heads/")
        elif line == "detached":
            cur["detached"] = True
        elif line.startswith("locked"):
            cur["locked"] = True
        elif line.startswith("prunable"):
            cur["prunable"] = True
    flush()
    return items


def _parse_numstat(stdout: str) -> dict[str, tuple[int, int, bool]]:
    stats: dict[str, tuple[int, int, bool]] = {}
    for line in stdout.splitlines():
        parts = line.split("\t")
        if len(parts) < 3:
            continue
        a_raw, d_raw = parts[0], parts[1]
        path = parts[-1]
        # Handle rename notation in numstat when -z is not used
        if " => " in path and "{" in path:
            pass
        binary = a_raw == "-" or d_raw == "-"
        adds = 0 if binary else int(a_raw or 0)
        dels = 0 if binary else int(d_raw or 0)
        stats[path] = (adds, dels, binary)
    return stats


def _parse_name_status_z(stdout: str) -> list[tuple[str, str, str | None]]:
    """Return list of (status_code, path, old_path)."""
    tokens = stdout.split("\0")
    out: list[tuple[str, str, str | None]] = []
    i = 0
    while i < len(tokens):
        code = tokens[i]
        i += 1
        if not code:
            continue
        letter = code[0]
        if letter in ("R", "C") and i + 1 < len(tokens):
            old_path = tokens[i]
            new_path = tokens[i + 1]
            i += 2
            out.append((letter, new_path, old_path))
        elif i < len(tokens):
            path = tokens[i]
            i += 1
            out.append((letter, path, None))
    return out


def _untracked_files(wt_path: str | Path) -> list[str]:
    res = _git(wt_path, ["ls-files", "--others", "--exclude-standard", "-z"])
    if res.returncode != 0:
        return []
    return [p for p in res.stdout.split("\0") if p]


def _count_file_lines(path: Path) -> tuple[int, bool]:
    try:
        data = path.read_bytes()
    except OSError:
        return 0, False
    if b"\x00" in data[:8192]:
        return 0, True
    if not data:
        return 0, False
    return data.count(b"\n") + (0 if data.endswith(b"\n") else 1), False


def _merge_base(wt_path: str | Path, base_ref: str) -> str | None:
    res = _git(wt_path, ["merge-base", base_ref, "HEAD"])
    if res.returncode == 0 and res.stdout.strip():
        return res.stdout.strip()
    return None


def list_diff_files(
    wt_path: str | Path,
    mode: str,
    default_branch: str,
    commit_sha: str | None = None,
) -> dict[str, Any]:
    wt = Path(wt_path)
    base_ref = _base_ref(wt, default_branch)
    mb = _merge_base(wt, base_ref)
    files: list[dict[str, Any]] = []
    seen: set[str] = set()
    total_adds = 0
    total_dels = 0

    if mode == "commits" and commit_sha:
        ns = _git(wt, ["diff-tree", "--no-commit-id", "--name-status", "-r", "-M", "-z", commit_sha])
        num = _git(wt, ["diff-tree", "--no-commit-id", "--numstat", "-r", "-M", commit_sha])
        stats = _parse_numstat(num.stdout)
        for status, path, old_path in _parse_name_status_z(ns.stdout):
            adds, dels, binary = stats.get(path, (0, 0, False))
            total_adds += adds
            total_dels += dels
            files.append(
                {
                    "path": path,
                    "oldPath": old_path,
                    "status": status,
                    "adds": adds,
                    "dels": dels,
                    "binary": binary,
                    "untracked": False,
                    "staged": False,
                    "unstaged": False,
                    "isTest": is_test_file(path),
                }
            )
        return {
            "mode": mode,
            "baseRef": base_ref,
            "mergeBase": mb,
            "commit": commit_sha,
            "files": files,
            "totalAdds": total_adds,
            "totalDels": total_dels,
        }

    if mode == "working":
        # Staged & unstaged vs HEAD
        has_head = _git(wt, ["rev-parse", "--verify", "--quiet", "HEAD"]).returncode == 0
        staged_set: set[str] = set()
        unstaged_set: set[str] = set()
        st = _git(wt, ["status", "--porcelain=v1", "-z"])
        tokens = st.stdout.split("\0")
        i = 0
        while i < len(tokens):
            entry = tokens[i]
            i += 1
            if len(entry) < 3:
                continue
            x, y, p = entry[0], entry[1], entry[3:]
            if x in ("R", "C"):
                i += 1
            if x != " " and x != "?":
                staged_set.add(p)
            if y != " " and y != "?":
                unstaged_set.add(p)

        if has_head:
            ns = _git(wt, ["diff", "--name-status", "-M", "-z", "HEAD"])
            num = _git(wt, ["diff", "--numstat", "-M", "HEAD"])
            stats = _parse_numstat(num.stdout)
            for status, path, old_path in _parse_name_status_z(ns.stdout):
                adds, dels, binary = stats.get(path, (0, 0, False))
                total_adds += adds
                total_dels += dels
                seen.add(path)
                files.append(
                    {
                        "path": path,
                        "oldPath": old_path,
                        "status": status,
                        "adds": adds,
                        "dels": dels,
                        "binary": binary,
                        "untracked": False,
                        "staged": path in staged_set,
                        "unstaged": path in unstaged_set,
                        "isTest": is_test_file(path),
                    }
                )
        for upath in _untracked_files(wt):
            if upath in seen:
                continue
            adds, binary = _count_file_lines(wt / upath)
            total_adds += adds
            files.append(
                {
                    "path": upath,
                    "oldPath": None,
                    "status": "?",
                    "adds": adds,
                    "dels": 0,
                    "binary": binary,
                    "untracked": True,
                    "staged": False,
                    "unstaged": True,
                    "isTest": is_test_file(upath),
                }
            )
    else:
        # "branch" mode: entire session diff (merge_base -> working tree + untracked)
        diff_base = mb or "HEAD"
        if _git(wt, ["rev-parse", "--verify", "--quiet", diff_base]).returncode == 0:
            ns = _git(wt, ["diff", "--name-status", "-M", "-z", diff_base])
            num = _git(wt, ["diff", "--numstat", "-M", diff_base])
            stats = _parse_numstat(num.stdout)
            for status, path, old_path in _parse_name_status_z(ns.stdout):
                adds, dels, binary = stats.get(path, (0, 0, False))
                total_adds += adds
                total_dels += dels
                seen.add(path)
                files.append(
                    {
                        "path": path,
                        "oldPath": old_path,
                        "status": status,
                        "adds": adds,
                        "dels": dels,
                        "binary": binary,
                        "untracked": False,
                        "staged": False,
                        "unstaged": False,
                        "isTest": is_test_file(path),
                    }
                )
        for upath in _untracked_files(wt):
            if upath in seen:
                continue
            adds, binary = _count_file_lines(wt / upath)
            total_adds += adds
            files.append(
                {
                    "path": upath,
                    "oldPath": None,
                    "status": "?",
                    "adds": adds,
                    "dels": 0,
                    "binary": binary,
                    "untracked": True,
                    "staged": False,
                    "unstaged": True,
                    "isTest": is_test_file(upath),
                }
            )

    return {
        "mode": mode,
        "baseRef": base_ref,
        "mergeBase": mb,
        "commit": commit_sha,
        "files": files,
        "totalAdds": total_adds,
        "totalDels": total_dels,
    }


def list_branch_commits(wt_path: str | Path, default_branch: str, limit: int = 30) -> list[dict[str, Any]]:
    wt = Path(wt_path)
    base_ref = _base_ref(wt, default_branch)
    mb = _merge_base(wt, base_ref)
    rev_range = f"{mb}..HEAD" if mb else f"-n {limit} HEAD"
    args = [
        "log",
        f"--max-count={limit}",
        "--pretty=format:%H%x1f%h%x1f%s%x1f%an%x1f%ar",
    ]
    if mb:
        args.append(f"{mb}..HEAD")
    res = _git(wt, args)
    if res.returncode != 0:
        return []
    commits: list[dict[str, Any]] = []
    for line in res.stdout.splitlines():
        parts = line.split("\x1f")
        if len(parts) < 5:
            continue
        commits.append(
            {
                "sha": parts[0],
                "shortSha": parts[1],
                "subject": parts[2],
                "author": parts[3],
                "when": parts[4],
            }
        )
    return commits


def get_file_patch(
    wt_path: str | Path,
    mode: str,
    file_path: str,
    default_branch: str,
    *,
    commit_sha: str | None = None,
    full: bool = False,
) -> dict[str, Any]:
    wt = Path(wt_path)
    max_bytes = MAX_PATCH_BYTES_FULL if full else MAX_PATCH_BYTES_DEFAULT
    target = wt / file_path

    # Check if untracked in working/branch mode
    if mode in ("working", "branch"):
        untracked = _git(wt, ["ls-files", "--others", "--exclude-standard", "--", file_path])
        if untracked.returncode == 0 and untracked.stdout.strip():
            return _synthetic_untracked_patch(target, file_path, max_bytes=max_bytes, full=full)

    if mode == "commits" and commit_sha:
        res = _git(wt, ["show", "--no-color", "--format=", "-U3", commit_sha, "--", file_path], timeout=8.0)
    elif mode == "working":
        res = _git(wt, ["diff", "--no-color", "-U3", "HEAD", "--", file_path], timeout=8.0)
    else:
        base_ref = _base_ref(wt, default_branch)
        mb = _merge_base(wt, base_ref) or "HEAD"
        res = _git(wt, ["diff", "--no-color", "-U3", mb, "--", file_path], timeout=8.0)

    patch = res.stdout or ""
    binary = "Binary files " in patch or "GIT binary patch" in patch
    truncated = False
    raw_len = len(patch.encode("utf-8", errors="replace"))
    if raw_len > max_bytes:
        patch = patch.encode("utf-8", errors="replace")[:max_bytes].decode("utf-8", errors="ignore")
        # Trim to last complete line
        nl = patch.rfind("\n")
        if nl > 0:
            patch = patch[:nl]
        truncated = True
    return {
        "path": file_path,
        "patch": patch,
        "binary": binary,
        "truncated": truncated,
        "bytes": raw_len,
    }


def _synthetic_untracked_patch(
    target: Path, rel_path: str, *, max_bytes: int, full: bool
) -> dict[str, Any]:
    try:
        data = target.read_bytes()
    except OSError as exc:
        return {
            "path": rel_path,
            "patch": "",
            "binary": False,
            "truncated": False,
            "bytes": 0,
            "error": str(exc),
        }
    if b"\x00" in data[:8192]:
        return {
            "path": rel_path,
            "patch": f"Binary file (untracked): {rel_path} ({len(data)} bytes)\n",
            "binary": True,
            "truncated": False,
            "bytes": len(data),
        }
    text = data.decode("utf-8", errors="replace")
    lines = text.splitlines()
    limit = len(lines) if full else MAX_UNTRACKED_LINES
    truncated = len(lines) > limit
    shown = lines[:limit]
    header = [
        f"--- /dev/null",
        f"+++ b/{rel_path}",
        f"@@ -0,0 +1,{len(shown)} @@",
    ]
    body = [f"+{line}" for line in shown]
    patch = "\n".join(header + body) + "\n"
    raw_len = len(patch.encode("utf-8", errors="replace"))
    if raw_len > max_bytes:
        patch = patch.encode("utf-8", errors="replace")[:max_bytes].decode("utf-8", errors="ignore")
        nl = patch.rfind("\n")
        if nl > 0:
            patch = patch[:nl]
        truncated = True
    return {
        "path": rel_path,
        "patch": patch,
        "binary": False,
        "truncated": truncated,
        "bytes": raw_len,
    }


def _split_multi_patch(raw_diff: str) -> dict[str, str]:
    """Split a combined `git diff` / `git show` stream into per-file unified patches."""
    by_path: dict[str, str] = {}
    if not raw_diff:
        return by_path
    chunks: list[list[str]] = []
    cur: list[str] = []
    for line in raw_diff.splitlines(keepends=True):
        if line.startswith("diff --git "):
            if cur:
                chunks.append(cur)
            cur = [line]
        elif cur:
            cur.append(line)
    if cur:
        chunks.append(cur)

    for lines in chunks:
        path: str | None = None
        # Prefer `+++ b/<path>` or `--- a/<path>` (handles spaces & renames cleanly)
        for ln in lines[1:12]:
            if ln.startswith("+++ b/"):
                path = ln[6:].rstrip("\r\n")
                break
            if ln.startswith("rename to "):
                path = ln[10:].rstrip("\r\n")
                break
        if path is None:
            for ln in lines[1:12]:
                if ln.startswith("--- a/"):
                    path = ln[6:].rstrip("\r\n")
                    break
        if path is None:
            # Fallback to `diff --git a/... b/...`
            hdr = lines[0][len("diff --git ") :].rstrip("\r\n")
            if " b/" in hdr:
                path = hdr.split(" b/", 1)[1]
        if path:
            # Unquote C-escaped git paths if surrounded by quotes
            if len(path) >= 2 and path[0] == '"' and path[-1] == '"':
                path = path[1:-1]
            by_path[path] = "".join(lines)
    return by_path


def _truncate_patch(patch: str, max_bytes: int) -> tuple[str, bool, int]:
    raw_bytes = patch.encode("utf-8", errors="replace")
    raw_len = len(raw_bytes)
    if raw_len <= max_bytes:
        return patch, False, raw_len
    cut = raw_bytes[:max_bytes].decode("utf-8", errors="ignore")
    nl = cut.rfind("\n")
    if nl > 0:
        cut = cut[:nl]
    return cut, True, raw_len


def get_all_patches(
    wt_path: str | Path,
    mode: str,
    default_branch: str,
    *,
    commit_sha: str | None = None,
    max_file_bytes: int = MAX_ALL_FILE_BYTES,
    max_total_bytes: int = MAX_ALL_TOTAL_BYTES,
) -> dict[str, Any]:
    """Return all files AND their unified patches in a single fast pass."""
    wt = Path(wt_path)
    listing = list_diff_files(wt, mode, default_branch, commit_sha=commit_sha)
    files = listing["files"]

    if not files:
        return {**listing, "budgetExhausted": False}

    # Fetch tracked diffs in ONE git invocation
    if mode == "commits" and commit_sha:
        res = _git(wt, ["show", "--no-color", "--format=", "-M", "-U3", commit_sha], timeout=12.0)
    elif mode == "working":
        has_head = _git(wt, ["rev-parse", "--verify", "--quiet", "HEAD"]).returncode == 0
        res = _git(wt, ["diff", "--no-color", "-M", "-U3", "HEAD"], timeout=12.0) if has_head else None
    else:
        base_ref = _base_ref(wt, default_branch)
        mb = _merge_base(wt, base_ref) or "HEAD"
        res = _git(wt, ["diff", "--no-color", "-M", "-U3", mb], timeout=12.0)

    tracked_map = _split_multi_patch(res.stdout if res and res.returncode == 0 else "")

    used_bytes = 0
    budget_exhausted = False
    enriched: list[dict[str, Any]] = []

    for f in files:
        path = f["path"]
        if f.get("binary"):
            enriched.append({**f, "patch": "", "truncated": False, "bytes": 0, "deferred": False})
            continue

        remaining = max_total_bytes - used_bytes
        if remaining <= 1024:
            budget_exhausted = True
            enriched.append({**f, "patch": "", "truncated": True, "bytes": 0, "deferred": True})
            continue

        cap = min(max_file_bytes, remaining)
        if f.get("untracked"):
            u = _synthetic_untracked_patch(wt / path, path, max_bytes=cap, full=False)
            used_bytes += len((u.get("patch") or "").encode("utf-8", errors="replace"))
            enriched.append(
                {
                    **f,
                    "patch": u.get("patch") or "",
                    "binary": bool(u.get("binary")),
                    "truncated": bool(u.get("truncated")),
                    "bytes": int(u.get("bytes") or 0),
                    "deferred": False,
                }
            )
        else:
            raw_patch = tracked_map.get(path)
            if raw_patch is None:
                # Fallback for unusual quoting/rename edge cases
                single = get_file_patch(wt, mode, path, default_branch, commit_sha=commit_sha, full=False)
                raw_patch = single.get("patch") or ""
            is_bin = "Binary files " in raw_patch or "GIT binary patch" in raw_patch
            if is_bin:
                enriched.append({**f, "patch": "", "binary": True, "truncated": False, "bytes": len(raw_patch), "deferred": False})
                continue
            clipped, trunc, raw_len = _truncate_patch(raw_patch, cap)
            used_bytes += len(clipped.encode("utf-8", errors="replace"))
            enriched.append(
                {
                    **f,
                    "patch": clipped,
                    "truncated": trunc,
                    "bytes": raw_len,
                    "deferred": False,
                }
            )

    return {
        **listing,
        "files": enriched,
        "budgetExhausted": budget_exhausted,
        "totalPatchBytes": used_bytes,
    }


def _worktree_mtime(wt_path: str) -> float:
    try:
        return Path(wt_path).stat().st_mtime
    except OSError:
        return 0.0


def scan_worktree(
    cwd: str | Path,
    *,
    registry: RegistryState | None = None,
    agent_panes_by_wt: dict[str, list[dict[str, Any]]] | None = None,
    repo_agents: list[dict[str, Any]] | None = None,
    prefer_active_wt: bool = True,
) -> dict[str, Any]:
    roots = resolve_repo_roots(cwd)
    if not roots:
        return {"ok": False, "error": f"Not a git repository: {cwd}"}
    reg = registry if registry is not None else load_work_registry()
    cls = classify_repo(roots["primaryRoot"], registry=reg)
    default_branch = detect_default_branch(roots["primaryRoot"], cls.default_branch)
    worktrees = list_worktrees(
        roots["primaryRoot"], default_branch, agent_panes_by_wt=agent_panes_by_wt
    )
    wt_resolved = str(Path(roots["worktreePath"]).resolve())
    current = next(
        (w for w in worktrees if str(Path(w["path"]).resolve()) == wt_resolved),
        worktrees[0] if worktrees else None,
    )
    auto_selected = False
    if (
        prefer_active_wt
        and current
        and current["isPrimary"]
        and current["isDefaultBranch"]
        and not current["dirty"]
        and current["ahead"] == 0
    ):
        linked_candidates = [
            w for w in worktrees if (not w["isPrimary"]) and w["exists"] and (w["dirty"] or w["ahead"] > 0)
        ]
        if linked_candidates:
            linked_candidates.sort(
                key=lambda w: (
                    0 if w["dirty"] else 1,
                    -_worktree_mtime(w["path"]),
                )
            )
            current = linked_candidates[0]
            roots = {**roots, "worktreePath": current["path"], "isLinked": True}
            auto_selected = True

    active_wt_path = current["path"] if current else roots["worktreePath"]
    branch_diff = list_diff_files(active_wt_path, "branch", default_branch)
    commits = list_branch_commits(active_wt_path, default_branch, limit=25)
    return {
        "ok": True,
        "roots": roots,
        "classification": cls.to_dict(),
        "defaultBranch": default_branch,
        "current": current,
        "autoSelectedWorktree": auto_selected,
        "worktrees": worktrees,
        "repoAgents": repo_agents or [],
        "branchSummary": {
            "files": len(branch_diff["files"]),
            "totalAdds": branch_diff["totalAdds"],
            "totalDels": branch_diff["totalDels"],
            "baseRef": branch_diff["baseRef"],
            "mergeBase": branch_diff["mergeBase"],
            "commits": len(commits),
        },
        "files": branch_diff["files"],
        "commits": commits,
    }
