"""Safe secret reader for ~/.secrets/exa_api_key.

Hard security invariants:
- Reads the Exa key directly from ~/.secrets/exa_api_key at request time ONLY.
- NEVER exports EXA_API_KEY into os.environ or subprocesses.
- NEVER logs, prints, or returns the secret value in error messages or diagnostics.
"""

from __future__ import annotations

import os
import stat
from dataclasses import dataclass
from pathlib import Path

SENSITIVE_ENV_VARS = ("EXA_API_KEY",)


@dataclass(frozen=True)
class SecretStatus:
    path: Path
    exists: bool
    configured: bool
    mode_octal: str | None
    perms_ok: bool
    warning: str | None


def exa_key_path() -> Path:
    override = os.environ.get("SCOUT_EXA_KEY_FILE")
    if override:
        return Path(override).expanduser()
    return Path.home() / ".secrets" / "exa_api_key"


def inspect_exa_key(path: Path | None = None) -> SecretStatus:
    """Inspect key presence and permissions without ever exposing the key value."""
    p = path or exa_key_path()
    if not p.exists():
        return SecretStatus(
            path=p,
            exists=False,
            configured=False,
            mode_octal=None,
            perms_ok=True,
            warning=f"Exa key file not found at {p}",
        )
    try:
        st = p.stat()
    except OSError as exc:
        return SecretStatus(
            path=p,
            exists=True,
            configured=False,
            mode_octal=None,
            perms_ok=False,
            warning=f"Cannot stat Exa key file {p}: {exc}",
        )
    mode = stat.S_IMODE(st.st_mode)
    perms_ok = (mode & 0o077) == 0
    warning: str | None = None
    if not perms_ok:
        warning = (
            f"Insecure permissions {oct(mode)} on {p}; expected 0600 (run chmod 600 {p})"
        )
    if st.st_size == 0:
        return SecretStatus(
            path=p,
            exists=True,
            configured=False,
            mode_octal=oct(mode),
            perms_ok=perms_ok,
            warning=warning or f"Exa key file {p} is empty (unconfigured)",
        )
    try:
        has_content = bool(p.read_text(encoding="utf-8").strip())
    except OSError as exc:
        return SecretStatus(
            path=p,
            exists=True,
            configured=False,
            mode_octal=oct(mode),
            perms_ok=perms_ok,
            warning=f"Cannot read Exa key file {p}: {exc}",
        )
    if not has_content and warning is None:
        warning = f"Exa key file {p} is whitespace-only (unconfigured)"
    return SecretStatus(
        path=p,
        exists=True,
        configured=has_content,
        mode_octal=oct(mode),
        perms_ok=perms_ok,
        warning=warning,
    )


def read_exa_api_key(path: Path | None = None) -> tuple[str | None, list[str]]:
    """Read Exa API key on demand at request time. Returns (key_or_none, warnings)."""
    p = path or exa_key_path()
    warnings: list[str] = []
    if not p.exists():
        return None, warnings
    try:
        st = p.stat()
    except OSError:
        return None, [f"Unable to stat Exa key file {p}"]
    mode = stat.S_IMODE(st.st_mode)
    if mode & 0o077:
        warnings.append(
            f"Insecure permissions {oct(mode)} on {p}; recommended chmod 600 {p}"
        )
    if st.st_size == 0:
        return None, warnings
    try:
        val = p.read_text(encoding="utf-8").strip()
    except OSError:
        return None, warnings + [f"Unable to read Exa key file {p}"]
    if not val:
        return None, warnings
    return val, warnings


def sanitized_subprocess_env(extra: dict[str, str] | None = None) -> dict[str, str]:
    """Return subprocess environment with EXA_API_KEY strictly stripped."""
    env = dict(os.environ)
    for key in SENSITIVE_ENV_VARS:
        env.pop(key, None)
    if extra:
        for k, v in extra.items():
            if k not in SENSITIVE_ENV_VARS:
                env[k] = v
    return env


def scrub_secret(text: str, secret: str | None = None) -> str:
    """Remove any accidental occurrence of the secret value from strings."""
    if not text or not secret:
        return text
    return text.replace(secret, "[REDACTED]")
