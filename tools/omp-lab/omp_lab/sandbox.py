"""Bubblewrap + guarded-run sandbox execution, quarantine extraction, and cleanup."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import uuid

from .gateway import GUEST_LOOPBACK_PORT, GatewayBridge, validate_allowed_models
from .paths import (
    LabConfigError,
    default_out_dir,
    resolve_bwrap,
    resolve_default_model,
    resolve_guarded_run,
    resolve_omp_runtime,
    resolve_timeout,
)
from .snapshot import HARDENED_GIT_CONFIG_FLAGS, SnapshotInfo, create_snapshot, hardened_git_env

MEMORY_RE = re.compile(r"^[1-9]\d*[KMG](?:i?B)?$", re.IGNORECASE)

MINIMAL_ETC_FILES = (
    "/etc/passwd",
    "/etc/group",
    "/etc/hosts",
    "/etc/resolv.conf",
    "/etc/nsswitch.conf",
    "/etc/ld.so.cache",
    "/etc/localtime",
)

MINIMAL_ETC_DIRS = (
    "/etc/ssl",
    "/etc/ca-certificates",
)

DEFAULT_LAB_SYSTEM_APPEND = (
    "You are running inside an isolated ephemeral Tier-1 experiment sandbox (/work). "
    "The host filesystem, secrets, SSH keys, D-Bus/Wayland, MCPs, and host loopback services are unreachable. "
    "Make changes directly inside /work; put any supplementary reports or files into /work/.sandbox-artifacts/. "
    "Your changes will be extracted as a quarantined git diff on exit."
)


@dataclass
class SandboxConfig:
    mode: str  # explore | adapt | reproduce
    source: Path
    exec_cmd: str | None = None
    exec_argv: list[str] | None = None
    prompt: str | None = None
    contract_file: Path | None = None
    scenario_file: Path | None = None
    rev: str = "HEAD"
    with_history: bool = False
    model: str | None = None
    allowed_models: list[str] | None = None
    thinking: str | None = None
    max_cost: float | None = None
    timeout_s: int = 300
    memory: str = "2G"
    tasks: int = 128
    out_dir: Path | None = None
    quiet: bool = False
    gateway_isolated_home: Path | None = None


@dataclass
class SandboxResult:
    run_id: str
    run_dir: Path
    patch_path: Path
    artifacts_dir: Path
    manifest_path: Path
    exit_code: int
    timed_out: bool
    duration_s: float
    stdout: str
    stderr: str
    export_failed: bool = False
    export_error: str | None = None


def validate_policy(cfg: SandboxConfig) -> None:
    if cfg.mode not in ("explore", "adapt", "reproduce"):
        raise LabConfigError(f"Invalid mode: {cfg.mode!r}")
    if not isinstance(cfg.timeout_s, int) or cfg.timeout_s < 1 or cfg.timeout_s > 3600:
        raise LabConfigError(f"Invalid --timeout {cfg.timeout_s!r}: must be integer seconds in 1..3600")
    if not isinstance(cfg.memory, str) or not MEMORY_RE.fullmatch(cfg.memory.strip()):
        raise LabConfigError(f"Invalid --memory {cfg.memory!r}: expected e.g. 512M, 2G")
    if not isinstance(cfg.tasks, int) or cfg.tasks < 4 or cfg.tasks > 256:
        raise LabConfigError(f"Invalid --tasks {cfg.tasks!r}: must be integer in 4..256")
    if cfg.max_cost is not None and (cfg.max_cost <= 0 or cfg.max_cost > 100.0):
        raise LabConfigError(f"Invalid --max-cost {cfg.max_cost!r}: must be in (0, 100]")

    has_exec = cfg.exec_cmd is not None or bool(cfg.exec_argv)
    has_prompt = cfg.prompt is not None
    if has_exec and has_prompt:
        raise LabConfigError("Specify either --exec or --prompt, not both")
    if not has_exec and not has_prompt:
        raise LabConfigError("Must specify either --prompt <text> or --exec <cmd>")

    if cfg.mode == "adapt":
        if cfg.contract_file is None or not cfg.contract_file.is_file():
            raise LabConfigError(f"'lab adapt' requires an existing --contract file (got {cfg.contract_file})")
    if cfg.mode == "reproduce":
        if cfg.scenario_file is None or not cfg.scenario_file.is_file():
            raise LabConfigError(f"'lab reproduce' requires an existing --scenario file (got {cfg.scenario_file})")

    if has_prompt:
        grants = list(cfg.allowed_models or [])
        if cfg.model and cfg.model not in grants:
            grants.insert(0, cfg.model)
        validate_allowed_models(grants)


def _add_root_mount_or_symlink(args: list[str], path_str: str) -> None:
    p = Path(path_str)
    if p.is_symlink():
        args.extend(["--symlink", os.readlink(p), path_str])
    elif p.is_dir():
        args.extend(["--ro-bind", path_str, path_str])


def build_bwrap_command(
    *,
    bwrap_bin: Path,
    omp_version_dir: Path,
    work_dir: Path,
    meta_files: dict[str, Path],
    bridge_dir: Path | None,
    guest_models_yml: Path | None,
    guest_cmd: list[str],
) -> list[str]:
    args: list[str] = [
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
        "--tmpfs",
        "/run",
        "--tmpfs",
        "/var/tmp",
        "--tmpfs",
        "/home/sandbox",
        "--ro-bind",
        "/usr",
        "/usr",
    ]
    for root_entry in ("/bin", "/sbin", "/lib", "/lib64"):
        _add_root_mount_or_symlink(args, root_entry)

    args.extend(["--dir", "/etc"])
    for etc_file in MINIMAL_ETC_FILES:
        if os.path.exists(etc_file):
            args.extend(["--ro-bind", etc_file, etc_file])
    for etc_dir in MINIMAL_ETC_DIRS:
        if os.path.isdir(etc_dir):
            args.extend(["--ro-bind", etc_dir, etc_dir])

    args.extend([
        "--dir",
        "/opt",
        "--ro-bind",
        str(omp_version_dir),
        "/opt/omp",
        "--dir",
        "/work",
        "--bind",
        str(work_dir),
        "/work",
        "--chdir",
        "/work",
    ])

    if meta_files:
        args.extend(["--dir", "/run/lab-meta"])
        for guest_name, host_path in sorted(meta_files.items()):
            args.extend(["--ro-bind", str(host_path), f"/run/lab-meta/{guest_name}"])

    if bridge_dir is not None and guest_models_yml is not None:
        args.extend([
            "--dir",
            "/run/lab-bridge",
            "--bind",
            str(bridge_dir),
            "/run/lab-bridge",
            "--dir",
            "/home/sandbox/.omp",
            "--dir",
            "/home/sandbox/.omp/agent",
            "--ro-bind",
            str(guest_models_yml),
            "/home/sandbox/.omp/agent/models.yml",
        ])

    env_pairs = [
        ("HOME", "/home/sandbox"),
        ("USER", "sandbox"),
        ("LOGNAME", "sandbox"),
        ("TMPDIR", "/tmp"),
        ("XDG_CONFIG_HOME", "/home/sandbox/.config"),
        ("XDG_DATA_HOME", "/home/sandbox/.local/share"),
        ("XDG_STATE_HOME", "/home/sandbox/.local/state"),
        ("XDG_CACHE_HOME", "/home/sandbox/.cache"),
        ("XDG_RUNTIME_DIR", "/tmp/runtime"),
        ("PATH", "/opt/omp:/usr/bin:/bin"),
        ("TERM", "xterm-256color"),
        ("LANG", "C.UTF-8"),
        ("LC_ALL", "C.UTF-8"),
        ("PI_CODING_AGENT_DIR", "/home/sandbox/.omp/agent"),
        ("OMP_NO_TITLE", "1"),
        ("GIT_AUTHOR_NAME", "lab-sandbox"),
        ("GIT_AUTHOR_EMAIL", "lab@sandbox.local"),
        ("GIT_COMMITTER_NAME", "lab-sandbox"),
        ("GIT_COMMITTER_EMAIL", "lab@sandbox.local"),
    ]
    if "contract.md" in meta_files:
        env_pairs.append(("LAB_CONTRACT_FILE", "/run/lab-meta/contract.md"))
    if "scenario.md" in meta_files:
        env_pairs.append(("LAB_SCENARIO_FILE", "/run/lab-meta/scenario.md"))

    for key, val in env_pairs:
        args.extend(["--setenv", key, val])

    args.append("--")
    args.extend(guest_cmd)
    return args


def _build_guest_omp_command(cfg: SandboxConfig, primary_model: str, meta_files: dict[str, Path]) -> list[str]:
    omp_args = [
        "/opt/omp/omp-runtime",
        "-p",
        "--no-session",
        "--no-extensions",
        "--no-skills",
        "--no-rules",
        "--no-context-files",
        "--no-lsp",
        "--no-title",
        "--approval-mode=yolo",
        f"--model={primary_model}",
        f"--max-time={cfg.timeout_s}",
        f"--append-system-prompt={DEFAULT_LAB_SYSTEM_APPEND}",
    ]
    if cfg.thinking:
        omp_args.append(f"--thinking={cfg.thinking}")
    if cfg.max_cost is not None:
        omp_args.append(f"--max-cost={cfg.max_cost}")

    prompt_parts: list[str] = []
    if "contract.md" in meta_files:
        contract_text = meta_files["contract.md"].read_text(encoding="utf-8", errors="replace")
        prompt_parts.append(f"=== EXPLICIT CONTRACT / INVARIANTS (/run/lab-meta/contract.md) ===\n{contract_text}\n")
    if "scenario.md" in meta_files:
        scenario_text = meta_files["scenario.md"].read_text(encoding="utf-8", errors="replace")
        prompt_parts.append(f"=== REPRODUCTION SCENARIO (/run/lab-meta/scenario.md) ===\n{scenario_text}\n")
    if cfg.prompt:
        prompt_parts.append(cfg.prompt)
    omp_args.append("\n".join(prompt_parts))

    # Inside the isolated netns, bridge guest 127.0.0.1:18080 -> /run/lab-bridge/gateway.sock via socat.
    quoted_omp = " ".join(shlex.quote(a) for a in omp_args)
    guest_script = (
        f"socat TCP-LISTEN:{GUEST_LOOPBACK_PORT},bind=127.0.0.1,reuseaddr,fork "
        f"UNIX-CONNECT:/run/lab-bridge/gateway.sock >/tmp/socat-guest.log 2>&1 &\n"
        f"SOCAT_PID=$!\n"
        f"trap 'kill $SOCAT_PID 2>/dev/null || true' EXIT INT TERM\n"
        f"i=0\n"
        f"while [ $i -lt 40 ]; do\n"
        f"  if python3 -c 'import socket; s=socket.create_connection((\"127.0.0.1\", {GUEST_LOOPBACK_PORT}), 0.1); s.close()' 2>/dev/null; then break; fi\n"
        f"  sleep 0.05\n"
        f"  i=$((i+1))\n"
        f"done\n"
        f"{quoted_omp}\n"
    )
    return ["/usr/bin/sh", "-c", guest_script]


def _rmtree_force(path: Path) -> None:
    if not path.exists() and not path.is_symlink():
        return

    def _onerror(func, p, _exc_info):
        try:
            os.chmod(p, 0o700)
            parent = os.path.dirname(p)
            if parent:
                os.chmod(parent, 0o700)
            func(p)
        except OSError:
            pass

    shutil.rmtree(path, onerror=_onerror)


def _decode_stderr(raw: bytes | str | None) -> str:
    if raw is None:
        return ""
    if isinstance(raw, bytes):
        return raw.decode("utf-8", errors="replace").strip()
    return str(raw).strip()


@dataclass(frozen=True)
class _BaselineEntry:
    size: int
    sha256: str
    executable: bool
    is_symlink: bool
    link_target: str | None = None


def _run_host_git(
    repo_dir: Path,
    *args: str,
    timeout: int = 60,
    text: bool = False,
) -> subprocess.CompletedProcess:
    """Run git strictly on a host-owned repository with all dangerous config disabled."""
    return subprocess.run(
        ["git", "-C", str(repo_dir), *HARDENED_GIT_CONFIG_FLAGS, *args],
        env=hardened_git_env(),
        capture_output=True,
        text=text,
        timeout=timeout,
        check=False,
    )


def _sha256_file(path: Path, chunk_size: int = 65536) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        while True:
            chunk = fh.read(chunk_size)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def _init_host_baseline_repo(
    work_dir: Path,
    baseline_dir: Path,
) -> tuple[str, dict[str, _BaselineEntry]]:
    """Create a host-only git repository mirroring the clean pre-run snapshot.

    `baseline_dir` is NEVER mounted into bwrap and serves as the sole trusted git
    origin for post-run diff extraction.
    """
    baseline_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    baseline_index: dict[str, _BaselineEntry] = {}
    work_root = work_dir.resolve()

    for root, dirs, files in os.walk(work_root, followlinks=False):
        rel_root = Path(root).relative_to(work_root)
        is_top = rel_root == Path(".")
        kept_dirs: list[str] = []
        for d in dirs:
            if d == ".git" or (is_top and d == ".sandbox-artifacts"):
                continue
            full_d = Path(root) / d
            st_d = full_d.lstat()
            rel_d = (rel_root / d).as_posix() if not is_top else d
            if stat.S_ISLNK(st_d.st_mode):
                target = os.readlink(full_d)
                dst_d = baseline_dir / rel_d
                dst_d.parent.mkdir(parents=True, exist_ok=True)
                os.symlink(target, dst_d)
                baseline_index[rel_d] = _BaselineEntry(
                    size=0, sha256="", executable=False, is_symlink=True, link_target=target
                )
            elif stat.S_ISDIR(st_d.st_mode):
                (baseline_dir / rel_d).mkdir(parents=True, exist_ok=True)
                kept_dirs.append(d)
        dirs[:] = kept_dirs

        for fname in files:
            if fname == ".git" or (is_top and fname == ".sandbox-artifacts"):
                continue
            src_f = Path(root) / fname
            rel_f = (rel_root / fname).as_posix() if not is_top else fname
            dst_f = baseline_dir / rel_f
            st = src_f.lstat()
            if stat.S_ISLNK(st.st_mode):
                target = os.readlink(src_f)
                dst_f.parent.mkdir(parents=True, exist_ok=True)
                os.symlink(target, dst_f)
                baseline_index[rel_f] = _BaselineEntry(
                    size=0, sha256="", executable=False, is_symlink=True, link_target=target
                )
            elif stat.S_ISREG(st.st_mode):
                dst_f.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(src_f, dst_f)
                is_exec = bool(st.st_mode & 0o111)
                os.chmod(dst_f, 0o755 if is_exec else 0o644)
                baseline_index[rel_f] = _BaselineEntry(
                    size=st.st_size,
                    sha256=_sha256_file(dst_f),
                    executable=is_exec,
                    is_symlink=False,
                )

    for git_args in (
        ("-c", "init.defaultBranch=lab", "init", "-q"),
        ("config", "user.name", "lab-sandbox"),
        ("config", "user.email", "lab@sandbox.local"),
        ("config", "core.hooksPath", "/dev/null"),
        ("config", "core.fsmonitor", "false"),
        ("config", "diff.external", "false"),
        ("add", "-A"),
        ("commit", "-q", "--allow-empty", "-m", "lab host baseline"),
    ):
        res = _run_host_git(baseline_dir, *git_args, timeout=60, text=True)
        if res.returncode != 0:
            raise LabConfigError(
                f"Host baseline git {' '.join(git_args)} failed: {_decode_stderr(res.stderr)}"
            )

    sha_res = _run_host_git(baseline_dir, "rev-parse", "HEAD", timeout=30, text=True)
    if sha_res.returncode != 0:
        raise LabConfigError(f"Host baseline rev-parse failed: {_decode_stderr(sha_res.stderr)}")
    return sha_res.stdout.strip(), baseline_index


def _restore_work_permissions(work_dir: Path) -> None:
    """Restore owner read/traverse permissions on guest files without entering .git or following symlinks."""
    for root, dirs, files in os.walk(work_dir, followlinks=False):
        try:
            os.chmod(root, 0o700)
        except OSError:
            pass
        kept_dirs: list[str] = []
        for d in dirs:
            if d == ".git":
                continue
            full_d = os.path.join(root, d)
            if not os.path.islink(full_d):
                try:
                    st = os.lstat(full_d)
                    if stat.S_ISDIR(st.st_mode):
                        os.chmod(full_d, st.st_mode | 0o700)
                        kept_dirs.append(d)
                except OSError:
                    pass
        dirs[:] = kept_dirs
        for fname in files:
            if fname == ".git":
                continue
            full_f = os.path.join(root, fname)
            if not os.path.islink(full_f):
                try:
                    st = os.lstat(full_f)
                    if stat.S_ISREG(st.st_mode):
                        os.chmod(full_f, st.st_mode | 0o600)
                except OSError:
                    pass


def _sync_work_into_staging(
    work_dir: Path,
    baseline_dir: Path,
    baseline_index: dict[str, _BaselineEntry],
    staging_dir: Path,
) -> None:
    """Safely materialize guest workspace changes into a host-owned staging git repo.

    Never reads guest `.git/` or follows symlinks or opens FIFOs/devices/sockets.
    """
    shutil.copytree(baseline_dir, staging_dir, symlinks=True)
    work_root = work_dir.resolve()
    seen_paths: set[str] = set()

    def _clear_conflict(dst: Path) -> None:
        if dst.is_symlink() or dst.is_file():
            dst.unlink()
        elif dst.is_dir():
            _rmtree_force(dst)

    def _ensure_parent_dirs(dst: Path) -> None:
        # Handle case where an ancestor in baseline was a file/symlink and guest replaced it with a dir.
        cur = staging_dir
        for part in dst.relative_to(staging_dir).parent.parts:
            cur = cur / part
            if cur.is_symlink() or cur.is_file():
                cur.unlink()
            cur.mkdir(exist_ok=True)

    for root, dirs, files in os.walk(work_root, followlinks=False):
        rel_root = Path(root).relative_to(work_root)
        is_top = rel_root == Path(".")
        kept_dirs: list[str] = []
        for d in dirs:
            if d == ".git" or (is_top and d == ".sandbox-artifacts"):
                continue
            full_d = Path(root) / d
            st_d = full_d.lstat()
            rel_d = (rel_root / d).as_posix() if not is_top else d
            if stat.S_ISLNK(st_d.st_mode):
                seen_paths.add(rel_d)
                link_target = os.readlink(full_d)
                base = baseline_index.get(rel_d)
                if base and base.is_symlink and base.link_target == link_target:
                    continue
                dst_d = staging_dir / rel_d
                _ensure_parent_dirs(dst_d)
                _clear_conflict(dst_d)
                os.symlink(link_target, dst_d)
            elif stat.S_ISDIR(st_d.st_mode):
                kept_dirs.append(d)
        dirs[:] = kept_dirs

        for fname in files:
            if fname == ".git" or (is_top and fname == ".sandbox-artifacts"):
                continue
            src_f = Path(root) / fname
            rel_f = (rel_root / fname).as_posix() if not is_top else fname
            st = src_f.lstat()
            if stat.S_ISLNK(st.st_mode):
                seen_paths.add(rel_f)
                link_target = os.readlink(src_f)
                base = baseline_index.get(rel_f)
                if base and base.is_symlink and base.link_target == link_target:
                    continue
                dst_f = staging_dir / rel_f
                _ensure_parent_dirs(dst_f)
                _clear_conflict(dst_f)
                os.symlink(link_target, dst_f)
            elif stat.S_ISREG(st.st_mode):
                seen_paths.add(rel_f)
                is_exec = bool(st.st_mode & 0o111)
                base = baseline_index.get(rel_f)
                if (
                    base is not None
                    and not base.is_symlink
                    and base.size == st.st_size
                    and base.executable == is_exec
                    and _sha256_file(src_f) == base.sha256
                ):
                    continue
                dst_f = staging_dir / rel_f
                _ensure_parent_dirs(dst_f)
                _clear_conflict(dst_f)
                shutil.copyfile(src_f, dst_f)
                os.chmod(dst_f, 0o755 if is_exec else 0o644)
            # Skip FIFOs, sockets, block/char devices without opening them.

    # Delete any baseline files/symlinks removed by the guest.
    for base_rel in baseline_index:
        if base_rel not in seen_paths:
            dst = staging_dir / base_rel
            if dst.is_symlink() or dst.is_file():
                dst.unlink(missing_ok=True)


def _extract_quarantine(
    work_dir: Path,
    baseline_dir: Path,
    host_baseline_sha: str,
    baseline_index: dict[str, _BaselineEntry],
    staging_dir: Path,
    run_dir: Path,
) -> tuple[Path, Path, list[str], list[str], list[str], bool, bool, str | None]:
    run_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    patch_path = run_dir / "patch.diff"
    artifacts_dir = run_dir / "artifacts"
    changed_files: list[str] = []
    artifact_files: list[str] = []
    symlink_warnings: list[str] = []
    git_tampered = False
    export_failed = False
    export_error: str | None = None

    _restore_work_permissions(work_dir)

    try:
        _sync_work_into_staging(work_dir, baseline_dir, baseline_index, staging_dir)
    except OSError as exc:
        export_failed = True
        export_error = f"Workspace staging failed: {exc}"
        patch_path.write_text("", encoding="utf-8")

    if not export_failed:
        # Mark untracked files with intent-to-add inside the HOST-OWNED staging git repo only.
        try:
            add_res = _run_host_git(staging_dir, "add", "-N", "--", ".", timeout=30)
        except (subprocess.SubprocessError, OSError) as exc:
            export_failed = True
            export_error = f"git add -N failed: {exc}"
            patch_path.write_text("", encoding="utf-8")
        else:
            if add_res.returncode != 0:
                stderr = _decode_stderr(add_res.stderr)
                export_failed = True
                export_error = f"git add -N exited with code {add_res.returncode}" + (f": {stderr}" if stderr else "")
                patch_path.write_text("", encoding="utf-8")
            else:
                try:
                    diff_res = _run_host_git(
                        staging_dir,
                        "diff",
                        "--binary",
                        "--no-ext-diff",
                        "--no-textconv",
                        host_baseline_sha,
                        "--",
                        ".",
                        timeout=60,
                    )
                except (subprocess.SubprocessError, OSError) as exc:
                    export_failed = True
                    export_error = f"git diff failed: {exc}"
                    patch_path.write_text("", encoding="utf-8")
                else:
                    if diff_res.returncode != 0:
                        stderr = _decode_stderr(diff_res.stderr)
                        export_failed = True
                        export_error = f"git diff exited with code {diff_res.returncode}" + (f": {stderr}" if stderr else "")
                        patch_path.write_text("", encoding="utf-8")
                    else:
                        try:
                            names_res = _run_host_git(
                                staging_dir,
                                "diff",
                                "-z",
                                "--name-only",
                                "--no-ext-diff",
                                "--no-textconv",
                                host_baseline_sha,
                                "--",
                                ".",
                                timeout=30,
                            )
                        except (subprocess.SubprocessError, OSError) as exc:
                            export_failed = True
                            export_error = f"git diff --name-only failed: {exc}"
                            patch_path.write_text("", encoding="utf-8")
                        else:
                            if names_res.returncode != 0:
                                stderr = _decode_stderr(names_res.stderr)
                                export_failed = True
                                export_error = (
                                    f"git diff --name-only exited with code {names_res.returncode}"
                                    + (f": {stderr}" if stderr else "")
                                )
                                patch_path.write_text("", encoding="utf-8")
                            else:
                                patch_bytes = (
                                    diff_res.stdout
                                    if isinstance(diff_res.stdout, bytes)
                                    else diff_res.stdout.encode("utf-8")
                                )
                                patch_path.write_bytes(patch_bytes)
                                raw_names = names_res.stdout
                                if isinstance(raw_names, bytes):
                                    changed_files = [
                                        entry.decode("utf-8", errors="replace")
                                        for entry in raw_names.split(b"\x00")
                                        if entry
                                    ]
                                else:
                                    changed_files = [
                                        entry for entry in raw_names.split("\x00") if entry
                                    ]

    src_artifacts = work_dir / ".sandbox-artifacts"
    artifacts_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    if src_artifacts.is_symlink():
        symlink_warnings.append(".sandbox-artifacts itself is a symlink (refused to copy)")
    elif src_artifacts.is_dir():
        for root, dirs, files in os.walk(src_artifacts, followlinks=False):
            rel_root = Path(root).relative_to(src_artifacts)
            kept_dirs = []
            for d in dirs:
                full_d = Path(root) / d
                if full_d.is_symlink():
                    symlink_warnings.append(f"artifact symlink dir skipped: {rel_root / d}")
                else:
                    kept_dirs.append(d)
            dirs[:] = kept_dirs
            for fname in files:
                src_f = Path(root) / fname
                rel_f = rel_root / fname
                if src_f.is_symlink():
                    symlink_warnings.append(f"artifact symlink file skipped: {rel_f}")
                    continue
                st_a = src_f.lstat()
                if not stat.S_ISREG(st_a.st_mode):
                    continue
                dst_f = artifacts_dir / rel_f
                dst_f.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                shutil.copyfile(src_f, dst_f)
                # Strip execute bits on extracted artifacts (non-executable quarantine).
                os.chmod(dst_f, 0o600)
                artifact_files.append(str(rel_f))

    return (
        patch_path,
        artifacts_dir,
        changed_files,
        artifact_files,
        symlink_warnings,
        git_tampered,
        export_failed,
        export_error,
    )


def run_sandbox(cfg: SandboxConfig) -> SandboxResult:
    validate_policy(cfg)
    bwrap_bin = resolve_bwrap()
    guarded_run_bin = resolve_guarded_run()
    timeout_bin = resolve_timeout()
    omp_version_dir, _ = resolve_omp_runtime()

    run_id = f"{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}-{uuid.uuid4().hex[:8]}"
    ephemeral_root = Path(tempfile.mkdtemp(prefix=f"omp-lab-{run_id}-", dir="/tmp"))
    os.chmod(ephemeral_root, 0o700)
    work_dir = ephemeral_root / "work"
    baseline_dir = ephemeral_root / "baseline"
    staging_dir = ephemeral_root / "staging"
    host_dir = ephemeral_root / "host"
    bridge_dir = ephemeral_root / "bridge"
    meta_dir = ephemeral_root / "meta"

    out_base = cfg.out_dir.expanduser().resolve() if cfg.out_dir else default_out_dir()
    run_dir = out_base / run_id

    llm_enabled = cfg.prompt is not None
    allowed_models: list[str] = []
    if llm_enabled:
        grants = list(cfg.allowed_models or [])
        resolved_model = cfg.model
        if not resolved_model and not grants:
            resolved_model, default_thinking = resolve_default_model()
            if cfg.thinking is None and default_thinking is not None:
                cfg.thinking = default_thinking
        if resolved_model and resolved_model not in grants:
            grants.insert(0, resolved_model)
        allowed_models = validate_allowed_models(grants)
        primary_model = resolved_model or allowed_models[0]
        if not cfg.quiet:
            print(
                "[lab] WARNING: LLM inference bridge active via scoped auth-gateway. "
                "Prompts and repo snippets leave the local sandbox — do NOT expose unredacted secrets.",
                file=sys.stderr,
                flush=True,
            )
    else:
        primary_model = ""

    started_at = datetime.now(timezone.utc).isoformat()
    t0 = time.monotonic()
    gateway: GatewayBridge | None = None
    snapshot_info: SnapshotInfo | None = None
    host_baseline_sha: str | None = None
    baseline_index: dict[str, _BaselineEntry] = {}
    stdout_text = ""
    stderr_text = ""
    exit_code = 1
    timed_out = False
    export_failed = False
    export_error: str | None = None

    try:
        snapshot_info = create_snapshot(
            cfg.source,
            work_dir,
            rev=cfg.rev,
            with_history=cfg.with_history,
        )
        host_baseline_sha, baseline_index = _init_host_baseline_repo(work_dir, baseline_dir)

        meta_files: dict[str, Path] = {}
        if cfg.contract_file is not None:
            meta_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
            dst = meta_dir / "contract.md"
            shutil.copyfile(cfg.contract_file, dst)
            os.chmod(dst, 0o400)
            meta_files["contract.md"] = dst
        if cfg.scenario_file is not None:
            meta_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
            dst = meta_dir / "scenario.md"
            shutil.copyfile(cfg.scenario_file, dst)
            os.chmod(dst, 0o400)
            meta_files["scenario.md"] = dst

        if llm_enabled:
            gateway = GatewayBridge(
                run_id=run_id,
                host_dir=host_dir,
                bridge_dir=bridge_dir,
                allowed_models=allowed_models,
                isolated_home=cfg.gateway_isolated_home,
            )
            gateway.start()
            guest_cmd = _build_guest_omp_command(cfg, primary_model, meta_files)
        elif cfg.exec_argv:
            guest_cmd = list(cfg.exec_argv)
        else:
            guest_cmd = ["/usr/bin/sh", "-c", cfg.exec_cmd or ""]

        bwrap_cmd = build_bwrap_command(
            bwrap_bin=bwrap_bin,
            omp_version_dir=omp_version_dir,
            work_dir=work_dir,
            meta_files=meta_files,
            bridge_dir=bridge_dir if gateway else None,
            guest_models_yml=gateway.guest_models_yml if gateway else None,
            guest_cmd=guest_cmd,
        )

        # Enforce external cgroup memory/CPU/tasks/runtime via guarded-run + exact wall-clock via timeout.
        guarded_runtime = min(cfg.timeout_s + 10, 3600)
        host_cmd = [
            str(guarded_run_bin),
            "--memory",
            cfg.memory,
            "--tasks",
            str(cfg.tasks),
            "--runtime",
            str(guarded_runtime),
            "--",
            str(timeout_bin),
            "--signal=TERM",
            "--kill-after=3",
            str(cfg.timeout_s),
            *bwrap_cmd,
        ]

        proc = subprocess.Popen(
            host_cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            start_new_session=True,
        )
        try:
            stdout_text, stderr_text = proc.communicate(timeout=cfg.timeout_s + 15)
            exit_code = int(proc.returncode)
            if exit_code in (124, 137):
                timed_out = True
        except subprocess.TimeoutExpired:
            timed_out = True
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except OSError:
                pass
            try:
                stdout_text, stderr_text = proc.communicate(timeout=3)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except OSError:
                    pass
                stdout_text, stderr_text = proc.communicate()
            exit_code = 124
    finally:
        if gateway is not None:
            gateway.close()

        duration_s = round(time.monotonic() - t0, 3)
        finished_at = datetime.now(timezone.utc).isoformat()

        if snapshot_info is not None and host_baseline_sha is not None:
            (
                patch_path,
                artifacts_dir,
                changed_files,
                artifact_files,
                symlink_warnings,
                git_tampered,
                export_failed,
                export_error,
            ) = _extract_quarantine(
                work_dir,
                baseline_dir,
                host_baseline_sha,
                baseline_index,
                staging_dir,
                run_dir,
            )
            (run_dir / "stdout.log").write_text(stdout_text, encoding="utf-8")
            (run_dir / "stderr.log").write_text(stderr_text, encoding="utf-8")
            manifest = {
                "run_id": run_id,
                "mode": cfg.mode,
                "source_path": snapshot_info.source_path,
                "source_is_git": snapshot_info.is_git,
                "source_rev": snapshot_info.source_rev,
                "with_history": snapshot_info.with_history,
                "baseline_sha": snapshot_info.baseline_sha,
                "skipped_secrets": snapshot_info.skipped_secrets,
                "started_at": started_at,
                "finished_at": finished_at,
                "duration_s": duration_s,
                "exit_code": exit_code,
                "timed_out": timed_out,
                "memory_limit": cfg.memory,
                "wall_timeout_s": cfg.timeout_s,
                "tasks_limit": cfg.tasks,
                "llm_enabled": llm_enabled,
                "allowed_models": allowed_models,
                "changed_files": changed_files,
                "artifact_files": artifact_files,
                "symlink_warnings": symlink_warnings,
                "git_tampered": git_tampered,
                "export_failed": export_failed,
                "export_error": export_error,
            }
            manifest_path = run_dir / "manifest.json"
            manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

        # Always wipe mutable ephemeral workspace on exit.
        _rmtree_force(ephemeral_root)

    effective_exit_code = exit_code if exit_code != 0 else (2 if export_failed else 0)

    if not cfg.quiet:
        if stdout_text:
            sys.stdout.write(stdout_text)
            sys.stdout.flush()
        if stderr_text:
            sys.stderr.write(stderr_text)
            sys.stderr.flush()
        if export_failed:
            print(f"[lab] ERROR: quarantine export failed: {export_error}", file=sys.stderr)
        print(
            f"[lab] quarantine: {run_dir} (exit={effective_exit_code}, timed_out={timed_out}, export_failed={export_failed})",
            file=sys.stderr,
        )

    return SandboxResult(
        run_id=run_id,
        run_dir=run_dir,
        patch_path=patch_path,
        artifacts_dir=artifacts_dir,
        manifest_path=manifest_path,
        exit_code=effective_exit_code,
        timed_out=timed_out,
        duration_s=duration_s,
        stdout=stdout_text,
        stderr=stderr_text,
        export_failed=export_failed,
        export_error=export_error,
    )
