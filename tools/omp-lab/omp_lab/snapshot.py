"""Clean workspace snapshots without git local-clone history or host-hook leaks."""

from __future__ import annotations

from dataclasses import dataclass, field
import io
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tarfile
import tempfile

from .paths import LabConfigError, resolve_bwrap

SECRET_EXACT_NAMES = frozenset({
    ".env",
    ".npmrc",
    ".netrc",
    ".secrets",
    ".ssh",
    ".gnupg",
    ".aws",
    ".kube",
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

HARDENED_GIT_CONFIG_FLAGS = (
    "-c",
    "core.hooksPath=/dev/null",
    "-c",
    "core.fsmonitor=false",
    "-c",
    "core.sshCommand=false",
    "-c",
    "protocol.file.allow=never",
    "-c",
    "diff.external=false",
)

_STRIP_GIT_ENV_KEYS = (
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_INDEX_FILE",
    "GIT_CONFIG",
    "GIT_CONFIG_PARAMETERS",
    "GIT_CONFIG_COUNT",
    "GIT_EXTERNAL_DIFF",
    "GIT_SSH",
    "GIT_SSH_COMMAND",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_OBJECT_DIRECTORY",
    "GIT_COMMON_DIR",
)


@dataclass
class SnapshotInfo:
    source_path: str
    is_git: bool
    source_rev: str | None
    with_history: bool
    baseline_sha: str
    skipped_secrets: list[str] = field(default_factory=list)


def hardened_git_env() -> dict[str, str]:
    """Return a host environment stripped of Git override variables and host config files."""
    env = os.environ.copy()
    for key in _STRIP_GIT_ENV_KEYS:
        env.pop(key, None)
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_TERMINAL_PROMPT"] = "0"
    return env


def is_secret_filename(name: str) -> bool:
    low = name.lower()
    if low in SECRET_EXACT_NAMES:
        return True
    if low.startswith(".env.") and low not in SECRET_ENV_ALLOWLIST:
        return True
    if low.endswith(SECRET_SUFFIXES):
        return True
    return False


def is_secret_path(rel_path: str | Path) -> bool:
    """Return True if ANY path segment matches a secret file or secret directory."""
    parts = Path(rel_path).parts
    return any(is_secret_filename(part) for part in parts if part not in ("", "."))


def _try_resolve_bwrap() -> Path | None:
    try:
        return resolve_bwrap()
    except LabConfigError:
        return None


def _add_ro_root_entry(cmd: list[str], path_str: str) -> None:
    p = Path(path_str)
    if p.is_symlink():
        cmd.extend(["--symlink", os.readlink(p), path_str])
    elif p.is_dir():
        cmd.extend(["--ro-bind", path_str, path_str])


def _run_git_on_untrusted_src(
    src: Path,
    *git_args: str,
    timeout: int = 60,
    text: bool = False,
) -> subprocess.CompletedProcess:
    """Execute read-only git inspection/archive against an untrusted source repo.

    When `bwrap` is available, runs inside a read-only, networkless, clearenv bwrap
    namespace (`--unshare-all --clearenv --ro-bind <src> /src`) so a malicious
    `.git/config` inside the source repo cannot touch the host filesystem or network.
    """
    bwrap_bin = _try_resolve_bwrap()
    if bwrap_bin is not None:
        cmd: list[str] = [
            str(bwrap_bin),
            "--unshare-all",
            "--die-with-parent",
            "--new-session",
            "--clearenv",
            "--proc",
            "/proc",
            "--dev",
            "/dev",
            "--tmpfs",
            "/tmp",
            "--ro-bind",
            "/usr",
            "/usr",
        ]
        for root_entry in ("/bin", "/sbin", "/lib", "/lib64"):
            _add_ro_root_entry(cmd, root_entry)
        cmd.extend(["--dir", "/etc"])
        for etc_file in ("/etc/passwd", "/etc/group", "/etc/ld.so.cache"):
            if os.path.exists(etc_file):
                cmd.extend(["--ro-bind", etc_file, etc_file])
        cmd.extend([
            "--dir",
            "/src",
            "--ro-bind",
            str(src),
            "/src",
            "--setenv",
            "PATH",
            "/usr/bin:/bin",
            "--setenv",
            "HOME",
            "/tmp",
            "--setenv",
            "GIT_CONFIG_NOSYSTEM",
            "1",
            "--setenv",
            "GIT_CONFIG_GLOBAL",
            "/dev/null",
            "--setenv",
            "GIT_TERMINAL_PROMPT",
            "0",
            "--",
            "git",
            "-c",
            "safe.directory=/src",
            "-C",
            "/src",
            *HARDENED_GIT_CONFIG_FLAGS,
            *git_args,
        ])
        return subprocess.run(
            cmd,
            capture_output=True,
            text=text,
            timeout=timeout,
            check=False,
        )

    return subprocess.run(
        ["git", "-C", str(src), *HARDENED_GIT_CONFIG_FLAGS, *git_args],
        env=hardened_git_env(),
        capture_output=True,
        text=text,
        timeout=timeout,
        check=False,
    )


def is_git_repo(src: Path) -> bool:
    try:
        res = _run_git_on_untrusted_src(src, "rev-parse", "--is-inside-work-tree", timeout=10, text=True)
        return res.returncode == 0 and res.stdout.strip() == "true"
    except (OSError, subprocess.SubprocessError):
        return False


def _git_run(cwd: Path, *args: str) -> str:
    res = subprocess.run(
        ["git", "-C", str(cwd), *HARDENED_GIT_CONFIG_FLAGS, *args],
        env=hardened_git_env(),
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
            if is_secret_path(raw_name):
                skipped.append(raw_name)
                continue
            if member.isdev() or member.ischr() or member.isblk() or member.isfifo() or member.islnk():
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
            if is_secret_path(rel_file):
                skipped.append(str(rel_file))
                continue
            src_file = Path(root) / fname
            dest_file = dest_dir / fname
            st = src_file.lstat()
            if stat.S_ISLNK(st.st_mode):
                link_target = os.readlink(src_file)
                if os.path.isabs(link_target):
                    skipped.append(str(rel_file))
                    continue
                resolved_target = (dest_file.parent / link_target).resolve()
                if resolved_target != work_root and work_root not in resolved_target.parents:
                    skipped.append(str(rel_file))
                    continue
                os.symlink(link_target, dest_file)
            elif stat.S_ISREG(st.st_mode):
                shutil.copy2(src_file, dest_file)
            else:
                skipped.append(str(rel_file))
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
        rev_res = _run_git_on_untrusted_src(src, "rev-parse", "--verify", f"{rev}^{{commit}}", timeout=30, text=True)
        if rev_res.returncode != 0:
            raise LabConfigError(
                f"git rev-parse {rev} failed in {src}: {rev_res.stderr.strip() or rev_res.stdout.strip()}"
            )
        resolved_rev = rev_res.stdout.strip()
        if with_history:
            # Explicit opt-in ONLY: export git bundle from read-only bwrap and unbundle into fresh host repo.
            bundle_res = _run_git_on_untrusted_src(
                src,
                "bundle",
                "create",
                "-",
                "--all",
                "HEAD",
                timeout=120,
                text=False,
            )
            if bundle_res.returncode != 0:
                raise LabConfigError(
                    f"git bundle (--with-history) failed: {bundle_res.stderr.decode(errors='replace').strip()}"
                )
            _git_run(work_dir, "-c", "init.defaultBranch=lab", "init", "-q")
            _git_run(work_dir, "config", "core.hooksPath", "/dev/null")
            _git_run(work_dir, "config", "user.name", "lab-sandbox")
            _git_run(work_dir, "config", "user.email", "lab@sandbox.local")
            with tempfile.NamedTemporaryFile(prefix="omp-lab-bundle-", suffix=".bundle", delete=False) as bf:
                bundle_path = Path(bf.name)
                bf.write(bundle_res.stdout)
            try:
                _git_run(work_dir, "bundle", "unbundle", str(bundle_path))
            finally:
                bundle_path.unlink(missing_ok=True)
            _git_run(work_dir, "checkout", "-q", "-B", "lab", resolved_rev)
            hooks_dir = work_dir / ".git" / "hooks"
            if hooks_dir.is_dir():
                shutil.rmtree(hooks_dir, ignore_errors=True)
            return SnapshotInfo(
                source_path=str(src),
                is_git=True,
                source_rev=resolved_rev,
                with_history=True,
                baseline_sha=resolved_rev,
                skipped_secrets=[],
            )

        # DEFAULT: clean tree archive inside read-only bwrap (zero git history, zero host .git hooks/config).
        arch = _run_git_on_untrusted_src(
            src,
            "archive",
            "--format=tar",
            resolved_rev,
            timeout=120,
            text=False,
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
