"""CLI entrypoint for `lab` (Tier-1 Experiment Sandbox)."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import shlex
import subprocess
import sys

from .paths import (
    LabConfigError,
    default_out_dir,
    resolve_bwrap,
    resolve_guarded_run,
    resolve_omp_runtime,
    resolve_socat,
    resolve_timeout,
)
from .promote import audit_quarantine, promote_run
from .sandbox import SandboxConfig, run_sandbox


def _add_common_run_args(p: argparse.ArgumentParser) -> None:
    p.add_argument("source", type=Path, help="Source git repository or directory to snapshot")
    p.add_argument("--prompt", help="LLM prompt to run via scoped auth-gateway + omp-runtime")
    p.add_argument("--prompt-file", type=Path, help="Read LLM prompt text from a file")
    p.add_argument("--exec", dest="exec_cmd", help="Run deterministic offline shell command inside sandbox (no LLM/network)")
    p.add_argument("--model", help="Qualified model grant 'provider/model-id' for LLM mode (defaults to OMP modelRoles.default)")
    p.add_argument(
        "--allow-model",
        action="append",
        default=[],
        help="Additional scoped model grant ('provider/id' or 'provider/*') for auth-gateway client (repeatable)",
    )
    p.add_argument("--thinking", choices=("off", "minimal", "low", "medium", "high", "xhigh"), default=None, help="Optional reasoning effort passed to omp-runtime")
    p.add_argument("--max-cost", type=float, default=None, help="Hard host-side metering proxy cost cap (USD) with pre-flight reservation + advisory guest --max-cost")
    p.add_argument("--max-requests", type=int, default=60, help="Hard host-side metering proxy request cap for LLM mode (1..1000, default 60)")
    p.add_argument("--timeout", type=int, default=300, help="External wall-clock timeout in seconds (1..3600, default 300)")
    p.add_argument("--memory", default="2G", help="External guarded-run cgroup memory cap (default 2G)")
    p.add_argument("--tasks", type=int, default=128, help="External guarded-run PID/task cap (4..256, default 128)")
    p.add_argument("--with-history", action="store_true", help="Explicit opt-in: include git history (default strips history)")
    p.add_argument(
        "--hostile",
        action="store_true",
        help="Mark run as hostile/untrusted (inspection-only: records hostile=true, promote_allowed=false; blocks promote --apply unless --force)",
    )
    p.add_argument("--out-dir", type=Path, default=None, help="Quarantine output base directory")
    p.add_argument("--quiet", action="store_true", help="Suppress forwarding guest stdout/stderr to terminal")
    p.add_argument("--json", dest="json_out", action="store_true", help="Emit structured JSON summary (with embedded quarantine audit) for orchestrators")


def _resolve_prompt(args: argparse.Namespace) -> str | None:
    if args.prompt and args.prompt_file:
        raise LabConfigError("Specify either --prompt or --prompt-file, not both")
    if args.prompt_file is not None:
        if not args.prompt_file.is_file():
            raise LabConfigError(f"--prompt-file not found: {args.prompt_file}")
        return args.prompt_file.read_text(encoding="utf-8")
    return args.prompt


def _cmd_doctor(json_out: bool) -> int:
    info: dict[str, object] = {"ok": True}
    checks = {
        "bwrap": resolve_bwrap,
        "guarded_run": resolve_guarded_run,
        "socat": resolve_socat,
        "timeout": resolve_timeout,
    }
    for name, fn in checks.items():
        try:
            info[name] = str(fn())
        except LabConfigError as exc:
            info[name] = f"ERROR: {exc}"
            info["ok"] = False
    try:
        ver_dir, rt = resolve_omp_runtime()
        info["omp_version_dir"] = str(ver_dir)
        info["omp_runtime"] = str(rt)
        gw = subprocess.run(
            [str(rt), "auth-gateway", "status", "--json"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        if gw.stdout.strip():
            info["auth_gateway_status"] = json.loads(gw.stdout)
    except (LabConfigError, OSError, ValueError, subprocess.SubprocessError) as exc:
        info["omp_runtime"] = f"ERROR: {exc}"
        info["ok"] = False

    info["default_out_dir"] = str(default_out_dir())

    if json_out:
        print(json.dumps(info, indent=2))
    else:
        for k, v in info.items():
            print(f"{k}: {v}")
    return 0 if info["ok"] else 1


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="lab",
        description="Tier-1 Experiment Sandbox (bwrap + guarded-run + scoped omp auth-gateway)",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_explore = sub.add_parser("explore", help="Freehand minimal-prompt sandbox exploration")
    _add_common_run_args(p_explore)

    p_adapt = sub.add_parser("adapt", help="Contract-constrained sandbox experiment")
    _add_common_run_args(p_adapt)
    p_adapt.add_argument("--contract", type=Path, required=True, help="Explicit contract/invariants file to inject RO")

    p_repro = sub.add_parser("reproduce", help="Reproduce a scenario against an exact git revision")
    _add_common_run_args(p_repro)
    p_repro.add_argument("--scenario", type=Path, required=True, help="Explicit reproduction scenario file to inject RO")
    p_repro.add_argument("--rev", default="HEAD", help="Exact git revision to export via git archive (default HEAD)")

    p_promote = sub.add_parser("promote", help="Inspect quarantined patch/artifacts and optionally apply")
    p_promote.add_argument("run_dir", type=Path, help="Path to quarantined run directory containing patch.diff")
    p_promote.add_argument("--target", type=Path, default=None, help="Target git worktree for --apply")
    p_promote.add_argument("--apply", action="store_true", help="Actually apply clean patch to --target (refused without flag)")
    p_promote.add_argument("--force", action="store_true", help="Override security flags when applying (requires manual review)")
    p_promote.add_argument(
        "--allow-incomplete",
        action="store_true",
        help="Override incomplete/unverified run flags (missing manifest, timeout, non-zero exit, export failure) when applying",
    )
    p_promote.add_argument("--json", dest="json_out", action="store_true", help="Emit JSON audit report")

    p_doctor = sub.add_parser("doctor", help="Check host sandbox prerequisites and resolved active omp-runtime")
    p_doctor.add_argument("--json", dest="json_out", action="store_true", help="Emit JSON status")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        if args.command == "doctor":
            return _cmd_doctor(args.json_out)

        if args.command == "promote":
            return promote_run(
                args.run_dir,
                target=args.target,
                apply=args.apply,
                force=args.force,
                allow_incomplete=args.allow_incomplete,
                json_out=args.json_out,
            )

        prompt = _resolve_prompt(args)
        json_out = bool(getattr(args, "json_out", False))
        cfg = SandboxConfig(
            mode=args.command,
            source=args.source,
            exec_cmd=args.exec_cmd,
            prompt=prompt,
            contract_file=getattr(args, "contract", None),
            scenario_file=getattr(args, "scenario", None),
            rev=getattr(args, "rev", "HEAD"),
            with_history=args.with_history,
            model=args.model,
            allowed_models=args.allow_model,
            thinking=args.thinking,
            max_cost=args.max_cost,
            max_requests=args.max_requests,
            timeout_s=args.timeout,
            memory=args.memory,
            tasks=args.tasks,
            out_dir=args.out_dir,
            quiet=args.quiet or json_out,
            hostile=bool(getattr(args, "hostile", False)),
        )
        result = run_sandbox(cfg)
        if json_out:
            manifest = {}
            if result.manifest_path.is_file():
                try:
                    manifest = json.loads(result.manifest_path.read_text(encoding="utf-8"))
                except (OSError, ValueError):
                    manifest = {}
            audit = audit_quarantine(result.run_dir)
            payload = {
                "run_id": result.run_id,
                "run_dir": str(result.run_dir),
                "mode": cfg.mode,
                "hostile": manifest.get("hostile", cfg.hostile),
                "promote_allowed": manifest.get("promote_allowed", not cfg.hostile),
                "exit_code": result.exit_code,
                "timed_out": result.timed_out,
                "duration_s": result.duration_s,
                "export_failed": result.export_failed,
                "export_error": result.export_error,
                "patch_path": str(result.patch_path),
                "artifacts_dir": str(result.artifacts_dir),
                "manifest_path": str(result.manifest_path),
                "stdout_log": str(result.run_dir / "stdout.log"),
                "stderr_log": str(result.run_dir / "stderr.log"),
                "allowed_models": manifest.get("allowed_models", []),
                "changed_files": manifest.get("changed_files", []),
                "artifact_files": manifest.get("artifact_files", []),
                "promote_audit": {
                    "clean": audit.clean,
                    "patch_bytes": audit.patch_bytes,
                    "touched_files": audit.touched_files,
                    "artifact_files": audit.artifact_files,
                    "findings": [
                        {
                            "code": f.code,
                            "severity": f.severity,
                            "path": f.path,
                            "message": f.message,
                        }
                        for f in audit.findings
                    ],
                },
            }
            print(json.dumps(payload, indent=2))
        return result.exit_code
    except LabConfigError as exc:
        print(f"lab: error: {exc}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
