"""Fail-closed repository classification using ~/.config/agents/work-repos.yaml."""

from __future__ import annotations

from dataclasses import dataclass
import os
from pathlib import Path
import re
import subprocess
import tomllib
from typing import Any
from urllib.parse import urlparse
import yaml

WORK_REGISTRY_PATH = Path.home() / ".config/agents/work-repos.yaml"
DEPLOY_DIR = Path.home() / ".config/worktrunk/deploy"
WORKTRUNK_PROJECTS_DIR = Path.home() / ".config/worktrunk/projects"
PUBLIC_FORGE_HOSTS = frozenset({"github.com", "gitlab.com", "codeberg.org", "bitbucket.org"})


def _canon(path: str | Path) -> Path:
    try:
        return Path(path).expanduser().resolve()
    except OSError:
        return Path(path).expanduser()


def extract_host(remote_url: str | None) -> str | None:
    if not remote_url:
        return None
    u = remote_url.strip()
    if not u:
        return None
    if "://" in u:
        parsed = urlparse(u)
        return parsed.hostname.lower() if parsed.hostname else None
    m = re.match(r"^(?:[^@]+@)?([^:/]+):.+", u)
    if m:
        return m.group(1).lower()
    return None


@dataclass(frozen=True)
class WorkRepoEntry:
    id: str
    path: Path
    remote: str
    forge: str
    default_branch: str
    linear: bool
    linear_team: str | None
    linear_done_state: str | None
    cleanup: str | None
    hook_dir: Path | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "path": str(self.path),
            "remote": self.remote,
            "forge": self.forge,
            "defaultBranch": self.default_branch,
            "linear": self.linear,
            "linearTeam": self.linear_team,
            "linearDoneState": self.linear_done_state,
            "cleanup": self.cleanup,
            "hookDir": str(self.hook_dir) if self.hook_dir else None,
        }


@dataclass(frozen=True)
class RegistryState:
    ok: bool
    error: str | None
    repos: tuple[WorkRepoEntry, ...]
    work_hosts: frozenset[str]


def load_work_registry(path: Path = WORK_REGISTRY_PATH) -> RegistryState:
    if not path.is_file():
        return RegistryState(
            ok=False,
            error=f"work-repos.yaml missing at {path}",
            repos=(),
            work_hosts=frozenset(),
        )
    try:
        raw = yaml.safe_load(path.read_text(encoding="utf-8"))
    except Exception as exc:
        return RegistryState(
            ok=False,
            error=f"work-repos.yaml unreadable: {exc}",
            repos=(),
            work_hosts=frozenset(),
        )
    if not isinstance(raw, dict) or not isinstance(raw.get("repos"), list):
        return RegistryState(
            ok=False,
            error="work-repos.yaml invalid structure",
            repos=(),
            work_hosts=frozenset(),
        )
    entries: list[WorkRepoEntry] = []
    hosts: set[str] = set()
    for item in raw["repos"]:
        if not isinstance(item, dict) or not item.get("id") or not item.get("path"):
            continue
        remote = str(item.get("remote") or "")
        host = extract_host(remote)
        if host and host not in PUBLIC_FORGE_HOSTS:
            hosts.add(host)
        entries.append(
            WorkRepoEntry(
                id=str(item["id"]),
                path=_canon(str(item["path"])),
                remote=remote,
                forge=str(item.get("forge") or "unknown"),
                default_branch=str(item.get("default_branch") or "dev"),
                linear=bool(item.get("linear", False)),
                linear_team=str(item["linear_team"]) if item.get("linear_team") else None,
                linear_done_state=(
                    str(item["linear_done_state"]) if item.get("linear_done_state") else None
                ),
                cleanup=str(item["cleanup"]) if item.get("cleanup") else None,
                hook_dir=_canon(str(item["hook_dir"])) if item.get("hook_dir") else None,
            )
        )
    return RegistryState(ok=True, error=None, repos=tuple(entries), work_hosts=frozenset(hosts))


def _is_under(path: Path, root: Path) -> bool:
    try:
        path.relative_to(root)
        return True
    except ValueError:
        return False


def _git_origin_url(repo_path: Path) -> str:
    try:
        res = subprocess.run(
            ["git", "-C", str(repo_path), "remote", "get-url", "origin"],
            capture_output=True,
            text=True,
            timeout=2.0,
            check=False,
        )
        return res.stdout.strip() if res.returncode == 0 else ""
    except Exception:
        return ""


def _find_deploy_manifest(primary_root: Path) -> Path | None:
    local = primary_root / ".wt-ship.toml"
    if local.is_file():
        return local
    name = primary_root.name.lstrip(".")
    for candidate in (DEPLOY_DIR / f"{primary_root.name}.toml", DEPLOY_DIR / f"{name}.toml"):
        if candidate.is_file():
            return candidate
    return None


def _has_work_ship_hook(
    repo_id: str,
    primary_root: Path,
    work_entry: WorkRepoEntry | None,
) -> bool:
    """Detect generically whether a work repo defines a project-scoped `wt ship` hook/alias."""
    if work_entry and work_entry.hook_dir:
        if (work_entry.hook_dir / "ship").is_file() or (work_entry.hook_dir / "ship-command").is_file():
            return True
    if repo_id and "/" not in repo_id and repo_id not in (".", ".."):
        proj_dir = WORKTRUNK_PROJECTS_DIR / repo_id
        if (proj_dir / "ship").is_file() or (proj_dir / "ship-command").is_file():
            return True
    local_wt_cfg = primary_root / ".config" / "wt.toml"
    if local_wt_cfg.is_file():
        try:
            lcfg = tomllib.loads(local_wt_cfg.read_text(encoding="utf-8"))
        except Exception:
            lcfg = {}
        aliases = lcfg.get("aliases")
        if isinstance(aliases, dict) and aliases.get("ship"):
            return True
    return False


@dataclass(frozen=True)
class RepoClassification:
    repo_class: str  # "work" | "personal" | "unknown"
    repo_id: str
    forge: str
    default_branch: str | None
    origin_url: str
    work_entry: WorkRepoEntry | None
    deploy_manifest: str | None
    guard_reason: str | None
    has_work_ship: bool = False

    def to_dict(self) -> dict[str, Any]:
        return {
            "repoClass": self.repo_class,
            "repoId": self.repo_id,
            "forge": self.forge,
            "defaultBranch": self.default_branch,
            "originUrl": self.origin_url,
            "workMeta": self.work_entry.to_dict() if self.work_entry else None,
            "deployManifest": self.deploy_manifest,
            "guardReason": self.guard_reason,
            "canPersonalShip": self.repo_class == "personal",
            "hasWorkShip": bool(self.repo_class == "work" and self.has_work_ship),
            "isGitlabWork": bool(self.repo_class == "work" and self.forge == "gitlab"),
            "hasLinear": bool(self.work_entry and self.work_entry.linear),
        }


def classify_repo(
    primary_root: str | Path,
    *,
    origin_url: str | None = None,
    registry: RegistryState | None = None,
) -> RepoClassification:
    reg = registry if registry is not None else load_work_registry()
    root = _canon(primary_root)
    url = origin_url if origin_url is not None else _git_origin_url(root)
    host = extract_host(url)

    work_roots_env = os.environ.get("WT_WORK_ROOTS", str(Path.home() / "dev/work"))
    work_roots = [_canon(p) for p in work_roots_env.split(":") if p.strip()]

    personal_roots_env = os.environ.get(
        "WT_PERSONAL_ROOTS",
        f"{Path.home() / 'dev/qol'}:{Path.home() / 'dev/ai'}:{Path.home() / '.dotfiles'}:{Path.home() / '.config/dotfiles-private'}",
    )
    personal_roots = [_canon(p) for p in personal_roots_env.split(":") if p.strip()]

    # Fail-closed if registry broken
    if not reg.ok:
        return RepoClassification(
            repo_class="unknown",
            repo_id=root.name,
            forge="unknown",
            default_branch=None,
            origin_url=url,
            work_entry=None,
            deploy_manifest=None,
            guard_reason=reg.error or "work-repos.yaml unavailable (fail-closed)",
        )

    # 1. Exact registry path match
    for entry in reg.repos:
        if root == entry.path or _is_under(root, entry.path):
            return RepoClassification(
                repo_class="work",
                repo_id=entry.id,
                forge=entry.forge,
                default_branch=entry.default_branch,
                origin_url=url or entry.remote,
                work_entry=entry,
                deploy_manifest=None,
                guard_reason="Registered in work-repos.yaml (merge requires explicit owner action)",
                has_work_ship=_has_work_ship_hook(entry.id, root, entry),
            )

    # 2. Remote URL match against registry or corporate forge host
    if url:
        for entry in reg.repos:
            if entry.remote and url.rstrip("/") == entry.remote.rstrip("/"):
                return RepoClassification(
                    repo_class="work",
                    repo_id=entry.id,
                    forge=entry.forge,
                    default_branch=entry.default_branch,
                    origin_url=url,
                    work_entry=entry,
                    deploy_manifest=None,
                    guard_reason="Remote matches work-repos.yaml",
                    has_work_ship=_has_work_ship_hook(entry.id, root, entry),
                )
        if host and host in reg.work_hosts:
            return RepoClassification(
                repo_class="work",
                repo_id=root.name,
                forge="gitlab",
                default_branch=None,
                origin_url=url,
                work_entry=None,
                deploy_manifest=None,
                guard_reason=f"Corporate forge host {host}",
            )

    # 3. Unregistered path inside ~/dev/work
    for wr in work_roots:
        if root == wr or _is_under(root, wr):
            return RepoClassification(
                repo_class="work",
                repo_id=root.name,
                forge="unknown",
                default_branch=None,
                origin_url=url,
                work_entry=None,
                deploy_manifest=None,
                guard_reason=f"Inside work root {wr}",
            )

    # 4. Personal repo
    deploy = _find_deploy_manifest(root)
    forge = "local"
    if host == "github.com":
        forge = "github"
    elif host == "gitlab.com":
        forge = "gitlab"
    elif host:
        forge = host

    if deploy is not None or any(root == pr or _is_under(root, pr) for pr in personal_roots):
        return RepoClassification(
            repo_class="personal",
            repo_id=root.name,
            forge=forge,
            default_branch=None,
            origin_url=url,
            work_entry=None,
            deploy_manifest=str(deploy) if deploy else None,
            guard_reason=None,
        )

    return RepoClassification(
        repo_class="unknown",
        repo_id=root.name,
        forge=forge,
        default_branch=None,
        origin_url=url,
        work_entry=None,
        deploy_manifest=None,
        guard_reason="Outside personal roots and without .wt-ship.toml",
    )
