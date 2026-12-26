"""Quarantine inspection and gated patch promotion (`lab promote`)."""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
import fnmatch
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from .paths import LabConfigError
from . import sandbox as _sandbox_mod

MANIFEST_LOCKFILE_PATTERNS = (
    "package.json",
    "package-lock.json",
    "pnpm-lock.yaml",
    "yarn.lock",
    "bun.lock",
    "bun.lockb",
    "Cargo.toml",
    "Cargo.lock",
    "pyproject.toml",
    "requirements*.txt",
    "poetry.lock",
    "uv.lock",
    "go.mod",
    "go.sum",
    "Gemfile",
    "Gemfile.lock",
    "composer.json",
    "composer.lock",
    ".npmrc",
    ".yarnrc",
    ".yarnrc.yml",
)

INSTALL_HOOK_PATTERNS = (
    "install*",
    "*install*.sh",
    "postinstall*",
    "preinstall*",
    "uninstall*",
    "setup.py",
    "setup.cfg",
    "Makefile",
    "Justfile",
    "Dockerfile*",
)

SENSITIVE_BASENAME_PATTERNS = (
    ".env",
    ".env.*",
    ".bashrc",
    ".zshrc",
    ".profile",
    ".bash_profile",
    ".mcp.json",
)

SENSITIVE_DIR_PREFIXES = (
    ".git/",
    ".githooks/",
    ".husky/",
    ".github/workflows/",
    ".omp/",
    ".agents/",
    ".claude/",
)

DIFF_GIT_RE = re.compile(r"^diff --git a/(.+?) b/(.+)$")
MODE_RE = re.compile(r"^(new file mode|old file mode|deleted file mode|new mode|old mode)\s+([0-7]{6})$")

INCOMPLETE_RUN_CODES = frozenset({
    "MISSING_MANIFEST",
    "MANIFEST_CORRUPT",
    "RUN_TIMED_OUT",
    "NONZERO_EXIT",
    "EXPORT_FAILED",
})


@dataclass
class Finding:
    code: str
    severity: str
    path: str
    message: str


@dataclass
class AuditReport:
    run_dir: str
    patch_bytes: int
    touched_files: list[str] = field(default_factory=list)
    artifact_files: list[str] = field(default_factory=list)
    findings: list[Finding] = field(default_factory=list)

    @property
    def clean(self) -> bool:
        return len(self.findings) == 0


def _strip_diff_prefix(raw: str) -> str:
    raw = raw.strip()
    if raw.startswith('"') and raw.endswith('"'):
        raw = raw[1:-1]
    if raw in ("/dev/null", "dev/null"):
        return ""
    if raw.startswith("a/") or raw.startswith("b/"):
        return raw[2:]
    return raw


def _audit_path(rel_path: str, findings: list[Finding], seen_keys: set[tuple[str, str]]) -> None:
    def add(code: str, severity: str, msg: str) -> None:
        key = (code, rel_path)
        if key not in seen_keys:
            seen_keys.add(key)
            findings.append(Finding(code=code, severity=severity, path=rel_path, message=msg))

    if "\x00" in rel_path or rel_path.startswith("/") or ".." in Path(rel_path).parts:
        add("PATH_TRAVERSAL", "critical", f"Unsafe path in diff: {rel_path!r}")
        return

    norm = rel_path
    while norm.startswith("./"):
        norm = norm[2:]
    parts = Path(norm).parts
    base = parts[-1] if parts else norm

    if ".git" in parts or norm == ".git" or norm.startswith(".git/"):
        add("GIT_HOOK_OR_META", "critical", f"Diff touches git internals/hooks: {norm}")

    for prefix in SENSITIVE_DIR_PREFIXES:
        if prefix != ".git/" and (norm.startswith(prefix) or f"/{prefix}" in norm):
            add("HOOK_OR_WORKFLOW_DIR", "high", f"Diff touches sensitive hook/workflow/agent dir: {norm}")

    if norm == ".gitlab-ci.yml":
        add("CI_CONFIG", "high", f"Diff modifies CI pipeline: {norm}")

    for pat in MANIFEST_LOCKFILE_PATTERNS:
        if fnmatch.fnmatch(base, pat):
            add("MANIFEST_OR_LOCKFILE", "high", f"Diff modifies dependency manifest/lockfile ({pat}): {norm}")
            break

    for pat in INSTALL_HOOK_PATTERNS:
        if fnmatch.fnmatch(base.lower(), pat.lower()):
            add("INSTALL_OR_BUILD_SCRIPT", "high", f"Diff modifies install/build script ({pat}): {norm}")
            break

    for pat in SENSITIVE_BASENAME_PATTERNS:
        if fnmatch.fnmatch(base, pat):
            add("SENSITIVE_CONFIG", "high", f"Diff touches sensitive config/env file ({pat}): {norm}")
            break


def audit_quarantine(run_dir: Path) -> AuditReport:
    run_dir = run_dir.expanduser().resolve()
    if not run_dir.is_dir():
        raise LabConfigError(f"Quarantine run directory not found: {run_dir}")

    patch_path = run_dir / "patch.diff"
    if patch_path.is_symlink() or not patch_path.is_file():
        raise LabConfigError(f"Quarantine patch.diff missing in {run_dir}")

    patch_stat = patch_path.lstat()
    max_patch = _sandbox_mod.MAX_PATCH_BYTES
    findings: list[Finding] = []
    seen_keys: set[tuple[str, str]] = set()
    touched: list[str] = []
    current_file = "<unknown>"

    if patch_stat.st_size > max_patch:
        patch_bytes_len = patch_stat.st_size
        patch_text = ""
        findings.append(
            Finding(
                code="PATCH_TOO_LARGE",
                severity="critical",
                path="patch.diff",
                message=f"Quarantine patch.diff size ({patch_stat.st_size} bytes) exceeds MAX_PATCH_BYTES ({max_patch})",
            )
        )
    else:
        patch_bytes = patch_path.read_bytes()
        patch_bytes_len = len(patch_bytes)
        patch_text = patch_bytes.decode("utf-8", errors="replace")

    def record_file(p: str) -> None:
        if not p:
            return
        if p not in touched:
            touched.append(p)
        _audit_path(p, findings, seen_keys)

    for line in patch_text.splitlines():
        m = DIFF_GIT_RE.match(line)
        if m:
            a_path, b_path = m.group(1), m.group(2)
            current_file = b_path
            record_file(a_path)
            record_file(b_path)
            continue

        if line.startswith("--- ") or line.startswith("+++ "):
            p = _strip_diff_prefix(line[4:])
            if p:
                current_file = p
                record_file(p)
            continue

        if line.startswith("rename from ") or line.startswith("rename to ") or line.startswith("copy from ") or line.startswith("copy to "):
            p = line.split(" ", 2)[2].strip()
            current_file = p
            record_file(p)
            continue

        mm = MODE_RE.match(line)
        if mm:
            kind, mode_str = mm.group(1), mm.group(2)
            if mode_str == "120000":
                key = ("SYMLINK_IN_DIFF", current_file)
                if key not in seen_keys:
                    seen_keys.add(key)
                    findings.append(
                        Finding(
                            code="SYMLINK_IN_DIFF",
                            severity="critical",
                            path=current_file,
                            message=f"Symlink mode ({kind} {mode_str}) detected in diff",
                        )
                    )
            elif kind in ("new file mode", "new mode"):
                perm = int(mode_str, 8) & 0o777
                if perm & 0o111:
                    key = ("EXECUTABLE_BIT", current_file)
                    if key not in seen_keys:
                        seen_keys.add(key)
                        findings.append(
                            Finding(
                                code="EXECUTABLE_BIT",
                                severity="high",
                                path=current_file,
                                message=f"Executable mode ({kind} {mode_str}) introduced in diff",
                            )
                        )
            continue

        if line == "GIT binary patch" or (line.startswith("Binary files ") and line.endswith(" differ")):
            key = ("BINARY_PATCH", current_file)
            if key not in seen_keys:
                seen_keys.add(key)
                findings.append(
                    Finding(
                        code="BINARY_PATCH",
                        severity="medium",
                        path=current_file,
                        message="Binary patch detected in quarantine diff",
                    )
                )

    # Audit extracted artifacts directory (never follow symlinks).
    artifact_files: list[str] = []
    artifacts_dir = run_dir / "artifacts"
    if artifacts_dir.is_symlink():
        findings.append(
            Finding(
                code="ARTIFACT_SYMLINK",
                severity="critical",
                path="artifacts",
                message="Quarantine artifacts directory itself is a symlink",
            )
        )
    elif artifacts_dir.is_dir():
        for root, dirs, files in os.walk(artifacts_dir, followlinks=False):
            rel_root = Path(root).relative_to(artifacts_dir)
            for d in list(dirs):
                full_d = Path(root) / d
                if full_d.is_symlink():
                    findings.append(
                        Finding(
                            code="ARTIFACT_SYMLINK",
                            severity="critical",
                            path=str(rel_root / d),
                            message="Symlink directory found in quarantine artifacts",
                        )
                    )
                    dirs.remove(d)
            for fname in files:
                full_f = Path(root) / fname
                rel_f = str(rel_root / fname)
                if full_f.is_symlink():
                    findings.append(
                        Finding(
                            code="ARTIFACT_SYMLINK",
                            severity="critical",
                            path=rel_f,
                            message="Symlink file found in quarantine artifacts",
                        )
                    )
                    continue
                artifact_files.append(rel_f)
                st_art = full_f.lstat()
                if st_art.st_size > _sandbox_mod.MAX_SINGLE_FILE_BYTES:
                    findings.append(
                        Finding(
                            code="ARTIFACT_TOO_LARGE",
                            severity="critical",
                            path=rel_f,
                            message=(
                                f"Quarantine artifact size ({st_art.st_size} bytes) "
                                f"exceeds MAX_SINGLE_FILE_BYTES ({_sandbox_mod.MAX_SINGLE_FILE_BYTES})"
                            ),
                        )
                    )
                mode = st_art.st_mode
                if mode & 0o111:
                    findings.append(
                        Finding(
                            code="ARTIFACT_EXECUTABLE",
                            severity="high",
                            path=rel_f,
                            message="Executable bit set on quarantine artifact",
                        )
                    )

    # Require a valid manifest.json confirming a completed, non-timed-out, cleanly exported run.
    manifest_path = run_dir / "manifest.json"
    if manifest_path.is_symlink():
        findings.append(
            Finding(
                code="MANIFEST_CORRUPT",
                severity="critical",
                path="manifest.json",
                message="Quarantine manifest.json is a symlink (refused)",
            )
        )
    elif not manifest_path.is_file():
        findings.append(
            Finding(
                code="MISSING_MANIFEST",
                severity="critical",
                path="manifest.json",
                message="Quarantine manifest.json is missing; run completion and export provenance cannot be verified",
            )
        )
    else:
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            findings.append(
                Finding(
                    code="MANIFEST_CORRUPT",
                    severity="critical",
                    path="manifest.json",
                    message="Quarantine manifest.json could not be parsed",
                )
            )
        else:
            if not isinstance(manifest, dict):
                findings.append(
                    Finding(
                        code="MANIFEST_CORRUPT",
                        severity="critical",
                        path="manifest.json",
                        message="Quarantine manifest.json root must be a JSON object",
                    )
                )
            else:
                if manifest.get("git_tampered"):
                    findings.append(
                        Finding(
                            code="GIT_TAMPERED",
                            severity="critical",
                            path=".git",
                            message="Sandbox .git metadata was deleted or tampered with during run",
                        )
                    )
                for warn in manifest.get("symlink_warnings") or []:
                    findings.append(
                        Finding(
                            code="ARTIFACT_SYMLINK",
                            severity="critical",
                            path=".sandbox-artifacts",
                            message=str(warn),
                        )
                    )

                export_failed = manifest.get("export_failed", False)
                if not isinstance(export_failed, bool):
                    findings.append(
                        Finding(
                            code="MANIFEST_CORRUPT",
                            severity="critical",
                            path="manifest.json",
                            message=f"Quarantine manifest.json has invalid export_failed value: {export_failed!r}",
                        )
                    )
                elif export_failed:
                    err_detail = manifest.get("export_error")
                    msg = (
                        f"Quarantine export failed: {err_detail}"
                        if isinstance(err_detail, str) and err_detail.strip()
                        else "Quarantine export failed; patch.diff may be incomplete or invalid"
                    )
                    findings.append(
                        Finding(
                            code="EXPORT_FAILED",
                            severity="critical",
                            path="patch.diff",
                            message=msg,
                        )
                    )

                timed_out = manifest.get("timed_out")
                if not isinstance(timed_out, bool):
                    findings.append(
                        Finding(
                            code="MANIFEST_CORRUPT",
                            severity="critical",
                            path="manifest.json",
                            message="Quarantine manifest.json is missing a valid boolean timed_out field",
                        )
                    )
                elif timed_out:
                    findings.append(
                        Finding(
                            code="RUN_TIMED_OUT",
                            severity="high",
                            path="manifest.json",
                            message="Sandbox run timed out before completion; patch.diff may be partial",
                        )
                    )

                exit_code = manifest.get("exit_code")
                if isinstance(exit_code, bool) or not isinstance(exit_code, int):
                    findings.append(
                        Finding(
                            code="MANIFEST_CORRUPT",
                            severity="critical",
                            path="manifest.json",
                            message="Quarantine manifest.json is missing a valid integer exit_code field",
                        )
                    )
                elif exit_code != 0:
                    findings.append(
                        Finding(
                            code="NONZERO_EXIT",
                            severity="high",
                            path="manifest.json",
                            message=f"Sandbox run exited non-zero (exit_code={exit_code}); patch.diff may be incomplete",
                        )
                    )

    return AuditReport(
        run_dir=str(run_dir),
        patch_bytes=patch_bytes_len,
        touched_files=touched,
        artifact_files=artifact_files,
        findings=findings,
    )


def promote_run(
    run_dir: Path,
    *,
    target: Path | None = None,
    apply: bool = False,
    force: bool = False,
    allow_incomplete: bool = False,
    json_out: bool = False,
) -> int:
    report = audit_quarantine(run_dir)

    if json_out:
        payload = {
            **asdict(report),
            "clean": report.clean,
            "applied": False,
        }
    else:
        print(f"Quarantine: {report.run_dir}")
        print(f"Patch size: {report.patch_bytes} bytes; touched files: {len(report.touched_files)}; artifacts: {len(report.artifact_files)}")
        if report.touched_files:
            print("Touched files:")
            for f in report.touched_files:
                print(f"  - {f}")
        if report.artifact_files:
            print("Artifacts:")
            for a in report.artifact_files:
                print(f"  - {a}")
        if report.findings:
            print(f"SECURITY FLAGS ({len(report.findings)}):")
            for item in report.findings:
                print(f"  [{item.severity.upper()}] {item.code}: {item.path} — {item.message}")
        else:
            print("Security audit: CLEAN (0 flags)")

    if not apply:
        if json_out:
            payload["note"] = "Inspection only; pass --apply --target <worktree> to apply."
            print(json.dumps(payload, indent=2))
        else:
            print("Refusing blind apply: pass --apply --target <worktree> to apply patch.")
        return 0 if report.clean else 2

    if target is None:
        raise LabConfigError("--apply requires --target <worktree>")
    target = target.expanduser().resolve()
    if not target.is_dir():
        raise LabConfigError(f"--target directory does not exist: {target}")

    incomplete_findings = [f for f in report.findings if f.code in INCOMPLETE_RUN_CODES]
    security_findings = [f for f in report.findings if f.code not in INCOMPLETE_RUN_CODES]
    blocked_incomplete = bool(incomplete_findings) and not allow_incomplete
    blocked_security = bool(security_findings) and not force

    if blocked_incomplete or blocked_security:
        reasons: list[str] = []
        overrides: list[str] = []
        if blocked_incomplete:
            codes_str = ", ".join(sorted({f.code for f in incomplete_findings}))
            reasons.append(f"incomplete/unverified run ({codes_str})")
            overrides.append("--allow-incomplete")
        if blocked_security:
            codes_str = ", ".join(sorted({f.code for f in security_findings}))
            reasons.append(f"security flags ({codes_str})")
            overrides.append("--force")
        reason_text = " and ".join(reasons)
        override_text = " ".join(overrides)
        note = (
            f"Blocked by {reason_text}; inspect patch.diff and manifest.json manually "
            f"and pass {override_text} only if explicitly verified."
        )
        if json_out:
            payload["blocked"] = True
            payload["note"] = note
            print(json.dumps(payload, indent=2))
        else:
            print(
                f"BLOCKED: refusing to apply quarantine patch ({reason_text}). {note}",
                file=sys.stderr,
            )
        return 2

    patch_path = Path(report.run_dir) / "patch.diff"
    if report.patch_bytes == 0:
        if json_out:
            payload["applied"] = True
            payload["note"] = "Empty patch (nothing to apply)."
            print(json.dumps(payload, indent=2))
        else:
            print("Empty patch; nothing to apply.")
        return 0

    check = subprocess.run(
        ["git", "-C", str(target), "apply", "--check", str(patch_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if check.returncode != 0:
        raise LabConfigError(f"git apply --check failed on {target}: {check.stderr.strip()}")

    applied = subprocess.run(
        ["git", "-C", str(target), "apply", str(patch_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if applied.returncode != 0:
        raise LabConfigError(f"git apply failed on {target}: {applied.stderr.strip()}")

    if json_out:
        payload["applied"] = True
        print(json.dumps(payload, indent=2))
    else:
        print(f"Applied {patch_path} cleanly to {target}.")
    return 0
