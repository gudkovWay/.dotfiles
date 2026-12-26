"""Bubblewrap + guarded-run sandbox execution, quarantine extraction, and cleanup."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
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
from .snapshot import SnapshotInfo, create_snapshot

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


def _extract_quarantine(
    work_dir: Path,
    baseline_sha: str,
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

    # Restore owner permissions inside work_dir so host git/artifact extraction can read everything.
    for root, dirs, files in os.walk(work_dir, followlinks=False):
        try:
            os.chmod(root, 0o700)
        except OSError:
            pass
        for name in dirs + files:
            full = os.path.join(root, name)
            if not os.path.islink(full):
                try:
                    mode = os.lstat(full).st_mode
                    if os.path.isdir(full):
                        os.chmod(full, mode | 0o700)
                    else:
                        os.chmod(full, mode | 0o600)
                except OSError:
                    pass

    git_dir = work_dir / ".git"
    if not git_dir.is_dir() or git_dir.is_symlink():
        git_tampered = True
        export_failed = True
        export_error = "Sandbox .git directory is missing or is a symlink"
        patch_path.write_text("", encoding="utf-8")
    else:
        # Mark untracked files (excluding .sandbox-artifacts) with intent-to-add so they appear in patch.diff.
        try:
            add_res = subprocess.run(
                [
                    "git",
                    "-C",
                    str(work_dir),
                    "-c",
                    "core.hooksPath=/dev/null",
                    "add",
                    "-N",
                    "--",
                    ".",
                    ":(exclude).sandbox-artifacts",
                ],
                capture_output=True,
                timeout=30,
                check=False,
            )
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
                    diff_res = subprocess.run(
                        [
                            "git",
                            "-C",
                            str(work_dir),
                            "-c",
                            "core.hooksPath=/dev/null",
                            "diff",
                            "--binary",
                            baseline_sha,
                            "--",
                            ".",
                            ":(exclude).sandbox-artifacts",
                        ],
                        capture_output=True,
                        timeout=60,
                        check=False,
                    )
                except (subprocess.SubprocessError, OSError) as exc:
                    git_tampered = True
                    export_failed = True
                    export_error = f"git diff failed: {exc}"
                    patch_path.write_text("", encoding="utf-8")
                else:
                    if diff_res.returncode != 0:
                        stderr = _decode_stderr(diff_res.stderr)
                        git_tampered = True
                        export_failed = True
                        export_error = f"git diff exited with code {diff_res.returncode}" + (f": {stderr}" if stderr else "")
                        patch_path.write_text("", encoding="utf-8")
                    else:
                        try:
                            names_res = subprocess.run(
                                [
                                    "git",
                                    "-C",
                                    str(work_dir),
                                    "-c",
                                    "core.hooksPath=/dev/null",
                                    "diff",
                                    "--name-only",
                                    baseline_sha,
                                    "--",
                                    ".",
                                    ":(exclude).sandbox-artifacts",
                                ],
                                capture_output=True,
                                text=True,
                                timeout=30,
                                check=False,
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
                                patch_path.write_bytes(diff_res.stdout)
                                changed_files = [line for line in names_res.stdout.splitlines() if line.strip()]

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
                if not src_f.is_file():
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

        if snapshot_info is not None:
            (
                patch_path,
                artifacts_dir,
                changed_files,
                artifact_files,
                symlink_warnings,
                git_tampered,
                export_failed,
                export_error,
            ) = _extract_quarantine(work_dir, snapshot_info.baseline_sha, run_dir)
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
