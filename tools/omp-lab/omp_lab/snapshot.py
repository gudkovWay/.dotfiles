"""Clean workspace snapshots without git local-clone history or host-hook leaks."""

from __future__ import annotations

from dataclasses import dataclass, field
import io
import os
from pathlib import Path
import shutil
import subprocess
import tarfile

from .paths import LabConfigError

SECRET_EXACT_NAMES = frozenset({
    ".env",
    ".npmrc",
    ".netrc",
    ".secrets",
    "credentials.json",
    "id_rsa",
    "id_ed25519",
    "id_ecdsa",
    "id_dsa",
    "auth-broker.token",
    "auth-gateway.token",
    "agent.db",
    "agent.db-wal",
    "agent.db-shm",
})

SECRET_ENV_ALLOWLIST = frozenset({
    ".env.example",
    ".env.sample",
    ".env.template",
    ".env.dist",
})

SECRET_SUFFIXES = (".pem", ".key", ".p12", ".pfx", ".kdbx", ".jks")

NON_GIT_SKIP_DIRS = frozenset({
    ".git",
    "node_modules",
    "__pycache__",
    ".venv",
    ".mypy_cache",
    ".pytest_cache",
})


@dataclass
class SnapshotInfo:
    source_path: str
    is_git: bool
    source_rev: str | None
    with_history: bool
    baseline_sha: str
    skipped_secrets: list[str] = field(default_factory=list)


def is_secret_filename(name: str) -> bool:
    low = name.lower()
    if low in SECRET_EXACT_NAMES:
        return True
    if low.startswith(".env.") and low not in SECRET_ENV_ALLOWLIST:
        return True
    if low.endswith(SECRET_SUFFIXES):
        return True
    return False


def is_git_repo(src: Path) -> bool:
    try:
        res = subprocess.run(
            ["git", "-C", str(src), "rev-parse", "--is-inside-work-tree"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        return res.returncode == 0 and res.stdout.strip() == "true"
    except OSError:
        return False


def _git_run(cwd: Path, *args: str) -> str:
    res = subprocess.run(
        ["git", "-C", str(cwd), "-c", "core.hooksPath=/dev/null", *args],
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    if res.returncode != 0:
        raise LabConfigError(f"git {' '.join(args)} failed in {cwd}: {res.stderr.strip() or res.stdout.strip()}")
    return res.stdout.strip()


def _init_fresh_sandbox_git(work_dir: Path) -> str:
    _git_run(work_dir, "-c", "init.defaultBranch=lab", "init", "-q")
    _git_run(work_dir, "config", "user.name", "lab-sandbox")
    _git_run(work_dir, "config", "user.email", "lab@sandbox.local")
    _git_run(work_dir, "config", "core.hooksPath", "/dev/null")
    _git_run(work_dir, "add", "-A")
    _git_run(work_dir, "commit", "-q", "--allow-empty", "-m", "lab snapshot")
    return _git_run(work_dir, "rev-parse", "HEAD")


def _extract_archive_safely(tar_bytes: bytes, work_dir: Path) -> list[str]:
    skipped: list[str] = []
    work_root = work_dir.resolve()
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:") as tf:
        for member in tf.getmembers():
            raw_name = member.name
            while raw_name.startswith("./"):
                raw_name = raw_name[2:]
            if not raw_name or raw_name == ".":
                continue
            parts = Path(raw_name).parts
            if not parts or parts[0] == ".git" or ".git" in parts or ".." in parts or Path(raw_name).is_absolute():
                skipped.append(raw_name)
                continue
            if is_secret_filename(parts[-1]):
                skipped.append(raw_name)
                continue
            if member.isdev() or member.ischr() or member.isblk() or member.isfifo():
                skipped.append(raw_name)
                continue
            dest = (work_root / raw_name).resolve()
            if dest != work_root and work_root not in dest.parents:
                skipped.append(raw_name)
                continue
            if member.isdir():
                dest.mkdir(parents=True, exist_ok=True)
            elif member.issym():
                # Keep relative symlinks that stay inside /work; drop escaping symlinks.
                link_target = member.linkname
                if os.path.isabs(link_target):
                    skipped.append(raw_name)
                    continue
                resolved_target = (dest.parent / link_target).resolve()
                if resolved_target != work_root and work_root not in resolved_target.parents:
                    skipped.append(raw_name)
                    continue
                dest.parent.mkdir(parents=True, exist_ok=True)
                if dest.exists() or dest.is_symlink():
                    dest.unlink()
                os.symlink(link_target, dest)
            elif member.isreg():
                dest.parent.mkdir(parents=True, exist_ok=True)
                src_f = tf.extractfile(member)
                if src_f is not None:
                    with src_f, open(dest, "wb") as out_f:
                        shutil.copyfileobj(src_f, out_f)
                    os.chmod(dest, member.mode & 0o777)
    return skipped


def _copy_non_git_tree(src: Path, work_dir: Path) -> list[str]:
    skipped: list[str] = []
    src_root = src.resolve()
    work_root = work_dir.resolve()
    for root, dirs, files in os.walk(src_root, followlinks=False):
        rel_root = Path(root).relative_to(src_root)
        # Prune skipped directories in place
        kept_dirs = []
        for d in dirs:
            if d in NON_GIT_SKIP_DIRS or is_secret_filename(d):
                skipped.append(str(rel_root / d))
                continue
            full_d = Path(root) / d
            if full_d.is_symlink():
                skipped.append(str(rel_root / d))
                continue
            kept_dirs.append(d)
        dirs[:] = kept_dirs

        dest_dir = work_root / rel_root
        dest_dir.mkdir(parents=True, exist_ok=True)
        for fname in files:
            rel_file = rel_root / fname
            if is_secret_filename(fname):
                skipped.append(str(rel_file))
                continue
            src_file = Path(root) / fname
            dest_file = dest_dir / fname
            if src_file.is_symlink():
                link_target = os.readlink(src_file)
                if os.path.isabs(link_target):
                    skipped.append(str(rel_file))
                    continue
                resolved_target = (dest_file.parent / link_target).resolve()
                if resolved_target != work_root and work_root not in resolved_target.parents:
                    skipped.append(str(rel_file))
                    continue
                os.symlink(link_target, dest_file)
            else:
                shutil.copy2(src_file, dest_file)
    return skipped


def create_snapshot(
    src: Path,
    work_dir: Path,
    *,
    rev: str = "HEAD",
    with_history: bool = False,
) -> SnapshotInfo:
    src = src.expanduser().resolve()
    if not src.exists() or not src.is_dir():
        raise LabConfigError(f"Source repository/directory does not exist: {src}")
    work_dir.mkdir(parents=True, exist_ok=True)

    if is_git_repo(src):
        resolved_rev = _git_run(src, "rev-parse", "--verify", f"{rev}^{{commit}}")
        if with_history:
            # Explicit opt-in ONLY: never use `git clone --local --depth 1` or hardlinks.
            res = subprocess.run(
                [
                    "git",
                    "clone",
                    "--no-local",
                    "--no-hardlinks",
                    "--quiet",
                    "--config",
                    "core.hooksPath=/dev/null",
                    str(src),
                    str(work_dir),
                ],
                capture_output=True,
                text=True,
                timeout=120,
                check=False,
            )
            if res.returncode != 0:
                raise LabConfigError(f"git clone (--with-history) failed: {res.stderr.strip()}")
            _git_run(work_dir, "checkout", "-q", "-B", "lab", resolved_rev)
            # Remove origin remote and hooks so sandbox has zero references to host repo.
            subprocess.run(
                ["git", "-C", str(work_dir), "remote", "remove", "origin"],
                capture_output=True,
                check=False,
            )
            hooks_dir = work_dir / ".git" / "hooks"
            if hooks_dir.is_dir():
                shutil.rmtree(hooks_dir, ignore_errors=True)
            _git_run(work_dir, "config", "core.hooksPath", "/dev/null")
            _git_run(work_dir, "config", "user.name", "lab-sandbox")
            _git_run(work_dir, "config", "user.email", "lab@sandbox.local")
            return SnapshotInfo(
                source_path=str(src),
                is_git=True,
                source_rev=resolved_rev,
                with_history=True,
                baseline_sha=resolved_rev,
                skipped_secrets=[],
            )

        # DEFAULT: clean tree archive (zero git history, zero host .git hooks/config).
        arch = subprocess.run(
            ["git", "-C", str(src), "archive", "--format=tar", resolved_rev],
            capture_output=True,
            timeout=120,
            check=False,
        )
        if arch.returncode != 0:
            raise LabConfigError(
                f"git archive {rev} failed: {arch.stderr.decode(errors='replace').strip()}"
            )
        skipped = _extract_archive_safely(arch.stdout, work_dir)
        baseline_sha = _init_fresh_sandbox_git(work_dir)
        return SnapshotInfo(
            source_path=str(src),
            is_git=True,
            source_rev=resolved_rev,
            with_history=False,
            baseline_sha=baseline_sha,
            skipped_secrets=skipped,
        )

    if with_history:
        raise LabConfigError(f"--with-history requires a git repository (not found at {src})")
    if rev != "HEAD":
        raise LabConfigError(f"--rev {rev!r} requires a git repository (not found at {src})")

    skipped = _copy_non_git_tree(src, work_dir)
    baseline_sha = _init_fresh_sandbox_git(work_dir)
    return SnapshotInfo(
        source_path=str(src),
        is_git=False,
        source_rev=None,
        with_history=False,
        baseline_sha=baseline_sha,
        skipped_secrets=skipped,
    )
