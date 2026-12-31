"""Configuration and filesystem path helpers for web-scout."""

from __future__ import annotations

import math
import os
import stat
import tomllib
from dataclasses import dataclass
from pathlib import Path
from typing import Any

DEFAULT_MONTHLY_CAP_USD = 10.0
DEFAULT_WARN_RATIO = 0.80
DEFAULT_MAX_CHARS = 12000
DEFAULT_CACHE_TTL_SECONDS = 86400  # 24h
DEFAULT_SEARCH_TTL_SECONDS = 21600  # 6h
DEFAULT_METRICS_RETENTION_DAYS = 30


@dataclass(frozen=True)
class ScoutConfig:
    monthly_cap_usd: float = DEFAULT_MONTHLY_CAP_USD
    warn_ratio: float = DEFAULT_WARN_RATIO
    ru_ca_bundle: str | None = None
    default_max_chars: int = DEFAULT_MAX_CHARS
    cache_ttl_seconds: int = DEFAULT_CACHE_TTL_SECONDS
    search_ttl_seconds: int = DEFAULT_SEARCH_TTL_SECONDS
    config_path: Path = Path.home() / ".config" / "scout" / "config.toml"
    cap_source: str = "default"


def config_dir() -> Path:
    override = os.environ.get("SCOUT_CONFIG_DIR")
    if override:
        return Path(override).expanduser()
    return Path.home() / ".config" / "scout"


def config_file_path() -> Path:
    override = os.environ.get("SCOUT_CONFIG_FILE")
    if override:
        return Path(override).expanduser()
    return config_dir() / "config.toml"


def cache_root() -> Path:
    override = os.environ.get("SCOUT_CACHE_DIR")
    if override:
        return Path(override).expanduser()
    return Path.home() / ".cache" / "scout"


def ensure_private_dir(path: Path) -> Path:
    path.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(path, 0o700)
    except OSError:
        pass
    return path


def ensure_private_file(path: Path) -> None:
    if path.exists():
        try:
            mode = stat.S_IMODE(path.stat().st_mode)
            if mode & 0o077:
                os.chmod(path, 0o600)
        except OSError:
            pass


def personal_cache_db() -> Path:
    return ensure_private_dir(cache_root()) / "cache.sqlite"


def work_cache_db(repo_id: str) -> Path:
    safe_id = "".join(ch if ch.isalnum() or ch in ("-", "_", ".") else "_" for ch in (repo_id or "work"))
    safe_id = safe_id.strip(".") or "work"
    return ensure_private_dir(cache_root() / "work") / f"{safe_id}.sqlite"


def ledger_db_path() -> Path:
    return ensure_private_dir(cache_root()) / "ledger.sqlite"


def metrics_db_path() -> Path:
    return ensure_private_dir(cache_root()) / "metrics.sqlite"


def bundles_dir(work: bool = False) -> Path:
    if work:
        return ensure_private_dir(cache_root() / "work" / "bundles")
    return ensure_private_dir(cache_root() / "bundles")


def _validate_cap(value: Any, source: str) -> float:
    try:
        val = float(value)
    except (TypeError, ValueError) as exc:
        raise ValueError(f"Invalid monthly_cap_usd from {source}: {value!r}") from exc
    if not math.isfinite(val) or val <= 0:
        raise ValueError(f"monthly_cap_usd from {source} must be finite and > 0 (got {value!r})")
    return round(val, 6)


def load_config(path: Path | None = None) -> ScoutConfig:
    cfg_path = path or config_file_path()
    raw: dict[str, Any] = {}
    if cfg_path.exists():
        text = cfg_path.read_text(encoding="utf-8")
        if text.strip():
            raw = tomllib.loads(text)

    cap = DEFAULT_MONTHLY_CAP_USD
    cap_source = "default"
    if "monthly_cap_usd" in raw:
        cap = _validate_cap(raw["monthly_cap_usd"], str(cfg_path))
        cap_source = "config"

    env_cap = os.environ.get("SCOUT_MONTHLY_CAP_USD")
    if env_cap is not None and env_cap.strip():
        cap = _validate_cap(env_cap.strip(), "SCOUT_MONTHLY_CAP_USD")
        cap_source = "env"

    warn_ratio = float(raw.get("warn_ratio", DEFAULT_WARN_RATIO))
    if not (0.0 < warn_ratio <= 1.0):
        warn_ratio = DEFAULT_WARN_RATIO

    ru_ca = os.environ.get("SCOUT_RU_CA_BUNDLE") or raw.get("ru_ca_bundle")
    if isinstance(ru_ca, str):
        ru_ca = ru_ca.strip() or None
    else:
        ru_ca = None

    return ScoutConfig(
        monthly_cap_usd=cap,
        warn_ratio=warn_ratio,
        ru_ca_bundle=ru_ca,
        default_max_chars=int(raw.get("default_max_chars", DEFAULT_MAX_CHARS)),
        cache_ttl_seconds=int(raw.get("cache_ttl_seconds", DEFAULT_CACHE_TTL_SECONDS)),
        search_ttl_seconds=int(raw.get("search_ttl_seconds", DEFAULT_SEARCH_TTL_SECONDS)),
        config_path=cfg_path,
        cap_source=cap_source,
    )


def save_monthly_cap(cap_usd: float, path: Path | None = None) -> ScoutConfig:
    validated = _validate_cap(cap_usd, "--set-cap")
    cfg_path = path or config_file_path()
    ensure_private_dir(cfg_path.parent)

    existing: dict[str, Any] = {}
    if cfg_path.exists():
        text = cfg_path.read_text(encoding="utf-8")
        if text.strip():
            existing = tomllib.loads(text)

    existing["monthly_cap_usd"] = validated
    lines: list[str] = ["# web-scout configuration"]
    for key, val in sorted(existing.items()):
        if isinstance(val, bool):
            lines.append(f"{key} = {'true' if val else 'false'}")
        elif isinstance(val, (int, float)):
            lines.append(f"{key} = {val}")
        elif isinstance(val, str):
            escaped = val.replace("\\", "\\\\").replace('"', '\\"')
            lines.append(f'{key} = "{escaped}"')
    tmp_path = cfg_path.with_suffix(".toml.tmp")
    tmp_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, cfg_path)
    ensure_private_file(cfg_path)
    return load_config(cfg_path)
