"""Dynamic resolution of installed host tools and active omp-runtime."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil


class LabConfigError(RuntimeError):
    """Fail-closed configuration or missing-host-tool error."""


def _require_executable(path: Path, label: str) -> Path:
    try:
        st = path.stat()
    except OSError as exc:
        raise LabConfigError(f"Required tool '{label}' not found at {path}: {exc}") from exc
    if not path.is_file() or not os.access(path, os.X_OK):
        raise LabConfigError(f"Required tool '{label}' is not executable: {path}")
    return path


def resolve_bwrap() -> Path:
    override = os.environ.get("LAB_BWRAP_BIN")
    if override is not None:
        if not override.strip():
            raise LabConfigError("LAB_BWRAP_BIN is empty (fail-closed)")
        return _require_executable(Path(override), "bwrap")
    candidate = Path("/usr/bin/bwrap")
    if candidate.exists():
        return _require_executable(candidate, "bwrap")
    found = shutil.which("bwrap")
    if not found:
        raise LabConfigError("Required tool 'bwrap' not found in /usr/bin or PATH")
    return _require_executable(Path(found), "bwrap")


def resolve_guarded_run() -> Path:
    override = os.environ.get("LAB_GUARDED_RUN_BIN")
    if override is not None:
        if not override.strip():
            raise LabConfigError("LAB_GUARDED_RUN_BIN is empty (fail-closed)")
        return _require_executable(Path(override), "guarded-run")
    candidate = Path.home() / ".config" / "worktrunk" / "projects" / "guarded-run"
    return _require_executable(candidate, "guarded-run")


def resolve_socat() -> Path:
    override = os.environ.get("LAB_SOCAT_BIN")
    if override is not None:
        if not override.strip():
            raise LabConfigError("LAB_SOCAT_BIN is empty (fail-closed)")
        return _require_executable(Path(override), "socat")
    candidate = Path("/usr/bin/socat")
    if candidate.exists():
        return _require_executable(candidate, "socat")
    found = shutil.which("socat")
    if not found:
        raise LabConfigError("Required tool 'socat' not found in /usr/bin or PATH")
    return _require_executable(Path(found), "socat")


def resolve_timeout() -> Path:
    candidate = Path("/usr/bin/timeout")
    if candidate.exists():
        return _require_executable(candidate, "timeout")
    found = shutil.which("timeout")
    if not found:
        raise LabConfigError("Required tool 'timeout' not found in /usr/bin or PATH")
    return _require_executable(Path(found), "timeout")


def resolve_omp_runtime() -> tuple[Path, Path]:
    """Resolve (active_version_dir, omp_runtime_binary) dynamically without hardcoded versions."""
    override = os.environ.get("LAB_OMP_RUNTIME")
    if override is not None:
        if not override.strip():
            raise LabConfigError("LAB_OMP_RUNTIME is empty (fail-closed)")
        rt = _require_executable(Path(override), "omp-runtime").resolve()
        return rt.parent, rt

    omp_local = Path.home() / ".local" / "share" / "omp-local"
    manager_json = omp_local / "manager.json"
    if manager_json.is_file():
        try:
            meta = json.loads(manager_json.read_text(encoding="utf-8"))
            build = meta.get("build")
            if isinstance(build, str) and build:
                ver_dir = omp_local / "versions" / build
                rt = ver_dir / "omp-runtime"
                if rt.is_file() and os.access(rt, os.X_OK):
                    return ver_dir.resolve(), rt.resolve()
        except (OSError, ValueError):
            pass

    omp_bin = shutil.which("omp")
    if omp_bin:
        resolved = Path(omp_bin).resolve()
        sibling = resolved.parent / "omp-runtime"
        if sibling.is_file() and os.access(sibling, os.X_OK):
            return sibling.parent.resolve(), sibling.resolve()

    versions_dir = omp_local / "versions"
    if versions_dir.is_dir():
        candidates = sorted(
            (p for p in versions_dir.glob("*/omp-runtime") if p.is_file() and os.access(p, os.X_OK)),
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )
        if candidates:
            rt = candidates[0].resolve()
            return rt.parent, rt

    raise LabConfigError(
        "Could not resolve active standalone 'omp-runtime' under ~/.local/share/omp-local/versions/*/omp-runtime"
    )


def default_out_dir() -> Path:
    override = os.environ.get("LAB_OUT_DIR")
    if override:
        return Path(override).expanduser().resolve()
    xdg_state = os.environ.get("XDG_STATE_HOME")
    base = Path(xdg_state) if xdg_state and Path(xdg_state).is_absolute() else (Path.home() / ".local" / "state")
    return (base / "omp-lab" / "runs").resolve()


def resolve_default_model(config_path: Path | None = None) -> tuple[str, str | None]:
    """Resolve (provider/model-id, optional_thinking) from ~/.omp/agent/config.yml modelRoles.default."""
    env_cfg = os.environ.get("LAB_OMP_CONFIG")
    cfg_path = config_path if config_path is not None else (
        Path(env_cfg).expanduser() if env_cfg else (Path.home() / ".omp" / "agent" / "config.yml")
    )
    if not cfg_path.is_file():
        raise LabConfigError(
            f"No --model specified and OMP config not found at {cfg_path}; pass --model provider/model-id"
        )
    try:
        lines = cfg_path.read_text(encoding="utf-8").splitlines()
    except OSError as exc:
        raise LabConfigError(f"Failed to read OMP config {cfg_path}: {exc}") from exc

    roles: dict[str, str] = {}
    in_roles = False
    for raw_line in lines:
        stripped = raw_line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if not raw_line.startswith((" ", "\t")):
            in_roles = stripped == "modelRoles:"
            continue
        if not in_roles:
            continue
        if ":" not in stripped:
            continue
        k, v = stripped.split(":", 1)
        val = v.strip().strip('"').strip("'")
        if val:
            roles[k.strip()] = val

    raw_val = roles.get("default", "")
    seen: set[str] = set()
    while raw_val.startswith("@"):
        alias = raw_val[1:].strip()
        if not alias or alias in seen:
            raise LabConfigError(f"Cyclic or invalid modelRoles alias in {cfg_path}: {raw_val!r}")
        seen.add(alias)
        raw_val = roles.get(alias, "")

    if not raw_val or "/" not in raw_val:
        raise LabConfigError(
            f"Could not resolve qualified modelRoles.default ('provider/model-id') from {cfg_path}; pass --model explicitly"
        )

    provider, rest = raw_val.split("/", 1)
    thinking: str | None = None
    if ":" in rest:
        model_id, maybe_tier = rest.rsplit(":", 1)
        if maybe_tier in ("off", "minimal", "low", "medium", "high", "xhigh"):
            thinking = maybe_tier
        else:
            model_id = rest
    else:
        model_id = rest

    qualified = f"{provider.strip()}/{model_id.strip()}"
    if not provider.strip() or not model_id.strip() or "*" in qualified:
        raise LabConfigError(f"Invalid modelRoles.default value in {cfg_path}: {raw_val!r}")
    return qualified, thinking
