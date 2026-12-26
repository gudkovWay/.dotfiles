"""Worktrunk delivery & merge actions with strict work-repo fail-closed guards."""

from __future__ import annotations

import fnmatch
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tomllib
from typing import Any
from urllib.parse import urlparse

from .git_ops import detect_default_branch, resolve_repo_roots
from .integrations import fetch_gitlab_mr
from .registry import RepoClassification, classify_repo, load_work_registry

PERSONAL_SHIP = Path.home() / ".config/worktrunk/projects/personal-ship"
POST_MERGE_CLEANUP = Path.home() / ".config/worktrunk/projects/post-merge-cleanup"
GUARDED_RUN = Path.home() / ".config/worktrunk/projects/guarded-run"
WORKTRUNK_CONFIG = Path.home() / ".config/worktrunk/config.toml"
WORKTRUNK_PROJECTS_DIR = Path.home() / ".config/worktrunk/projects"


def _wrap_guarded(
    cmd: list[str],
    *,
    need: str = "4G",
    wait: int = 60,
) -> tuple[list[str] | None, dict[str, Any] | None]:
    """Fail-closed wrapper ensuring heavy actions never fall back to unguarded execution."""
    if not GUARDED_RUN.is_file() or not os.access(GUARDED_RUN, os.X_OK):
        return None, {
            "ok": False,
            "code": "missing_guarded_run",
            "error": (
                f"Заблокировано fail-closed: guarded-run не найден или не исполняем ({GUARDED_RUN}). "
                "Тяжёлые действия не выполняются без resource guard."
            ),
        }
    return [str(GUARDED_RUN), "--need", need, "--wait", str(wait), "--", *cmd], None


def _normalize_remote_key(url: str | None) -> str:
    if not url:
        return ""
    u = url.strip().rstrip("/")
    if u.endswith(".git"):
        u = u[:-4]
    if "://" in u:
        parsed = urlparse(u)
        host = (parsed.hostname or "").lower()
        path = parsed.path.lstrip("/")
        return f"{host}/{path}".lower() if host and path else ""
    m = re.match(r"^(?:[^@]+@)?([^:/]+):(.+)$", u)
    if m:
        return f"{m.group(1).lower()}/{m.group(2).lstrip('/').lower()}"
    return u.lower()


def _uses_guarded_wt_mr(cls: RepoClassification, primary_root: str | Path) -> bool:
    """Return True when merge MUST go through project-scoped `wt mr -- merge` (never raw `glab`)."""
    if cls.work_entry and cls.work_entry.cleanup and cls.work_entry.cleanup.endswith("-mr"):
        return True
    if cls.work_entry and cls.work_entry.hook_dir:
        if (cls.work_entry.hook_dir / "mr").is_file() or (cls.work_entry.hook_dir / "mr-command").is_file():
            return True

    if cls.repo_id and "/" not in cls.repo_id and cls.repo_id not in (".", ".."):
        proj_dir = WORKTRUNK_PROJECTS_DIR / cls.repo_id
        if (proj_dir / "mr").is_file() or (proj_dir / "mr-command").is_file():
            return True

    norm_remote = _normalize_remote_key(cls.origin_url)
    if norm_remote and WORKTRUNK_CONFIG.is_file():
        try:
            cfg = tomllib.loads(WORKTRUNK_CONFIG.read_text(encoding="utf-8"))
        except Exception:
            cfg = {}
        projects = cfg.get("projects")
        if isinstance(projects, dict):
            for proj_key, proj_cfg in projects.items():
                if not isinstance(proj_cfg, dict):
                    continue
                if fnmatch.fnmatchcase(norm_remote, str(proj_key).lower()):
                    aliases = proj_cfg.get("aliases")
                    if isinstance(aliases, dict) and aliases.get("mr"):
                        return True

    local_wt_cfg = Path(primary_root) / ".config" / "wt.toml"
    if local_wt_cfg.is_file():
        try:
            lcfg = tomllib.loads(local_wt_cfg.read_text(encoding="utf-8"))
        except Exception:
            lcfg = {}
        aliases = lcfg.get("aliases")
        if isinstance(aliases, dict) and aliases.get("mr"):
            return True

    return False


def _run(argv: list[str], *, cwd: str | Path, timeout: float = 300.0) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        argv,
        cwd=str(cwd),
        capture_output=True,
        text=True,
        errors="replace",
        timeout=timeout,
        check=False,
    )


def _current_branch(wt: str | Path) -> str:
    res = _run(["git", "branch", "--show-current"], cwd=wt, timeout=3.0)
    return res.stdout.strip() if res.returncode == 0 else ""


def _current_head(wt: str | Path) -> str:
    res = _run(["git", "rev-parse", "HEAD"], cwd=wt, timeout=3.0)
    return res.stdout.strip() if res.returncode == 0 else ""


def action_personal_ship(
    cwd: str | Path,
    *,
    dry_run: bool = False,
    rebase: bool = False,
    local_only: bool = False,
    no_cleanup: bool = False,
) -> dict[str, Any]:
    roots = resolve_repo_roots(cwd)
    if not roots:
        return {"ok": False, "code": "not_git", "error": f"Not a git repo: {cwd}"}
    reg = load_work_registry()
    cls = classify_repo(roots["primaryRoot"], registry=reg)
    if cls.repo_class != "personal":
        return {
            "ok": False,
            "code": "work_repo_guard",
            "error": f"Заблокировано fail-closed: {cls.repo_id} ({cls.repo_class}). personal-ship разрешён только для личных репозиториев.",
        }
    if not PERSONAL_SHIP.is_file():
        return {"ok": False, "code": "missing_tool", "error": f"Не найден {PERSONAL_SHIP}"}

    cmd = ["python3", str(PERSONAL_SHIP), "--cwd", roots["worktreePath"], "--json"]
    if dry_run:
        cmd.append("--dry-run")
    if rebase:
        cmd.append("--rebase")
    if local_only:
        cmd.append("--local-only")
    if no_cleanup:
        cmd.append("--no-cleanup")

    if not dry_run:
        guarded_cmd, guard_err = _wrap_guarded(cmd, need="4G", wait=60)
        if guard_err is not None:
            return guard_err
        assert guarded_cmd is not None
        cmd = guarded_cmd

    res = _run(cmd, cwd=roots["worktreePath"], timeout=600.0)
    parsed: Any = None
    try:
        parsed = json.loads(res.stdout) if res.stdout.strip() else None
    except Exception:
        parsed = None

    return {
        "ok": res.returncode == 0,
        "action": "dry-run-ship" if dry_run else "ship",
        "exitCode": res.returncode,
        "result": parsed,
        "stdout": (res.stdout or "")[-4000:],
        "stderr": (res.stderr or "")[-2000:],
        "error": None if res.returncode == 0 else ((parsed or {}).get("error") if isinstance(parsed, dict) else (res.stderr or res.stdout or "wt ship failed").strip()[-600:]),
    }


def action_work_ship(cwd: str | Path) -> dict[str, Any]:
    """Run project-scoped `wt ship` on a configured work repo (push + open/update MR, NEVER merge)."""
    roots = resolve_repo_roots(cwd)
    if not roots:
        return {"ok": False, "code": "not_git", "error": f"Not a git repo: {cwd}"}
    reg = load_work_registry()
    cls = classify_repo(roots["primaryRoot"], registry=reg)
    if not (cls.repo_class == "work" and cls.has_work_ship):
        return {
            "ok": False,
            "code": "not_work_ship",
            "error": "work-ship доступен только для work-репозиториев с project-scoped `wt ship` (push + MR без мержа).",
        }
    wt_bin = shutil.which("wt")
    if not wt_bin:
        return {"ok": False, "code": "missing_tool", "error": "wt не найден в PATH"}

    res = _run([wt_bin, "ship"], cwd=roots["worktreePath"], timeout=180.0)
    return {
        "ok": res.returncode == 0,
        "action": "work-ship",
        "exitCode": res.returncode,
        "stdout": (res.stdout or "")[-4000:],
        "stderr": (res.stderr or "")[-2000:],
        "error": None if res.returncode == 0 else (res.stderr or res.stdout or "wt ship failed").strip()[-600:],
    }


def action_gitlab_merge(
    cwd: str | Path,
    *,
    iid: int,
    expected_head_sha: str,
) -> dict[str, Any]:
    """Explicit owner-confirmed GitLab MR merge with exact SHA + green pipeline check."""
    roots = resolve_repo_roots(cwd)
    if not roots:
        return {"ok": False, "code": "not_git", "error": f"Not a git repo: {cwd}"}
    reg = load_work_registry()
    cls = classify_repo(roots["primaryRoot"], registry=reg)
    if cls.repo_class != "work" or cls.forge != "gitlab":
        return {"ok": False, "code": "not_gitlab_work", "error": "MR merge доступен только для GitLab-репозиториев из реестра."}
    if not expected_head_sha or len(expected_head_sha) < 7:
        return {"ok": False, "code": "missing_sha", "error": "Требуется точный SHA просмотренного коммита."}

    branch = _current_branch(roots["worktreePath"])
    info = fetch_gitlab_mr(roots["worktreePath"], branch)
    if not info or not info.get("ok") or not info.get("mr"):
        return {"ok": False, "code": "mr_not_found", "error": "Не удалось получить актуальный MR из GitLab."}
    mr = info["mr"]
    if int(mr.get("iid") or 0) != int(iid):
        return {"ok": False, "code": "mr_mismatch", "error": f"Ожидался MR !{iid}, найден !{mr.get('iid')}."}
    if mr.get("state") != "opened":
        return {"ok": False, "code": "mr_not_open", "error": f"MR !{iid} не открыт (state={mr.get('state')})."}
    if mr.get("draft"):
        return {"ok": False, "code": "mr_draft", "error": f"MR !{iid} в статусе Draft."}
    live_sha = str(mr.get("headSha") or "")
    if not live_sha or (not live_sha.startswith(expected_head_sha) and live_sha != expected_head_sha):
        return {
            "ok": False,
            "code": "stale_head_sha",
            "error": f"SHA MR изменился ({live_sha[:8]} != {expected_head_sha[:8]}). Обновите и перепроверьте diff.",
        }
    if mr.get("pipelineStatus") != "success":
        return {
            "ok": False,
            "code": "pipeline_not_green",
            "error": f"Pipeline не зелёный (status={mr.get('pipelineStatus')}). Мерж заблокирован.",
        }

    if _uses_guarded_wt_mr(cls, roots["primaryRoot"]):
        wt_bin = shutil.which("wt")
        if not wt_bin:
            return {
                "ok": False,
                "code": "missing_tool",
                "error": "wt не найден в PATH (требуется для guarded `wt mr -- merge`; прямой `glab mr merge` заблокирован).",
            }
        res = _run(
            [wt_bin, "mr", "--", "merge", str(iid), "--sha", live_sha, "--yes"],
            cwd=roots["worktreePath"],
            timeout=660.0,
        )
        return {
            "ok": res.returncode == 0,
            "action": "gitlab-merge",
            "via": "wt-mr",
            "iid": iid,
            "sha": live_sha,
            "exitCode": res.returncode,
            "stdout": (res.stdout or "")[-4000:],
            "stderr": (res.stderr or "")[-2000:],
            "error": None if res.returncode == 0 else (res.stderr or res.stdout or "wt mr merge failed").strip()[-600:],
        }

    glab_bin = shutil.which("glab")
    if not glab_bin:
        return {"ok": False, "code": "missing_tool", "error": "glab не найден в PATH"}
    res = _run(
        [glab_bin, "mr", "merge", str(iid), "--sha", live_sha, "--yes"],
        cwd=roots["worktreePath"],
        timeout=60.0,
    )
    return {
        "ok": res.returncode == 0,
        "action": "gitlab-merge",
        "via": "glab",
        "iid": iid,
        "sha": live_sha,
        "exitCode": res.returncode,
        "stdout": (res.stdout or "")[-4000:],
        "stderr": (res.stderr or "")[-2000:],
        "error": None if res.returncode == 0 else (res.stderr or res.stdout or "glab mr merge failed").strip()[-600:],
    }


def action_cleanup(cwd: str | Path, *, branch: str | None = None) -> dict[str, Any]:
    """Run fail-closed post-merge `wt cleanup` from primary checkout."""
    roots = resolve_repo_roots(cwd)
    if not roots:
        return {"ok": False, "code": "not_git", "error": f"Not a git repo: {cwd}"}
    target_branch = branch or _current_branch(roots["worktreePath"])
    reg = load_work_registry()
    cls = classify_repo(roots["primaryRoot"], registry=reg)
    default_branch = detect_default_branch(roots["primaryRoot"], cls.default_branch)
    if not target_branch or target_branch == default_branch:
        return {
            "ok": False,
            "code": "protected_branch",
            "error": f"Нельзя делать cleanup для защищённой ветки '{target_branch or 'detached'}'.",
        }

    wt_bin = shutil.which("wt")
    if wt_bin:
        cmd = [wt_bin, "cleanup", "--branch", target_branch]
    elif POST_MERGE_CLEANUP.is_file():
        cmd = ["python3", str(POST_MERGE_CLEANUP), "--branch", target_branch]
    else:
        return {"ok": False, "code": "missing_tool", "error": "wt cleanup не найден"}

    res = _run(cmd, cwd=roots["primaryRoot"], timeout=120.0)
    return {
        "ok": res.returncode == 0,
        "action": "cleanup",
        "branch": target_branch,
        "exitCode": res.returncode,
        "stdout": (res.stdout or "")[-4000:],
        "stderr": (res.stderr or "")[-2000:],
        "error": None if res.returncode == 0 else (res.stderr or res.stdout or "wt cleanup failed").strip()[-600:],
    }


def action_personal_commit(cwd: str | Path, *, message: str) -> dict[str, Any]:
    """Stage all & commit in PERSONAL repos only (refused on work repos)."""
    roots = resolve_repo_roots(cwd)
    if not roots:
        return {"ok": False, "code": "not_git", "error": f"Not a git repo: {cwd}"}
    reg = load_work_registry()
    cls = classify_repo(roots["primaryRoot"], registry=reg)
    if cls.repo_class != "personal":
        return {
            "ok": False,
            "code": "work_repo_guard",
            "error": "Быстрый коммит из плагина доступен только в личных репозиториях. Для work-репо используйте «Отправить на финалайз».",
        }
    msg = message.strip()
    if not msg:
        return {"ok": False, "code": "empty_message", "error": "Укажите сообщение коммита."}
    add_res = _run(["git", "add", "-A"], cwd=roots["worktreePath"], timeout=15.0)
    if add_res.returncode != 0:
        return {"ok": False, "code": "git_add_failed", "error": add_res.stderr.strip()}
    cm_res = _run(["git", "commit", "-m", msg], cwd=roots["worktreePath"], timeout=30.0)
    return {
        "ok": cm_res.returncode == 0,
        "action": "commit",
        "headSha": _current_head(roots["worktreePath"]),
        "exitCode": cm_res.returncode,
        "stdout": (cm_res.stdout or "")[-2000:],
        "stderr": (cm_res.stderr or "")[-2000:],
        "error": None if cm_res.returncode == 0 else (cm_res.stderr or cm_res.stdout or "git commit failed").strip()[-600:],
    }
