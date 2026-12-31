from __future__ import annotations

import os
import stat
from pathlib import Path

import pytest

from web_scout.config import DEFAULT_MONTHLY_CAP_USD, load_config, save_monthly_cap
from web_scout.secrets import (
    inspect_exa_key,
    read_exa_api_key,
    sanitized_subprocess_env,
    scrub_secret,
)


def test_secret_missing_and_empty(tmp_path: Path) -> None:
    missing = tmp_path / "missing_key"
    val, warns = read_exa_api_key(missing)
    assert val is None
    assert warns == []
    st = inspect_exa_key(missing)
    assert not st.exists and not st.configured

    empty = tmp_path / "empty_key"
    empty.write_text("", encoding="utf-8")
    os.chmod(empty, 0o600)
    val2, warns2 = read_exa_api_key(empty)
    assert val2 is None
    assert warns2 == []
    st2 = inspect_exa_key(empty)
    assert st2.exists and not st2.configured and st2.perms_ok


def test_secret_insecure_perms_warns_without_leaking_value(tmp_path: Path) -> None:
    key_file = tmp_path / "exa_api_key"
    secret = "exa_super_secret_test_value_12345"
    key_file.write_text(secret + "\n", encoding="utf-8")
    os.chmod(key_file, 0o644)

    val, warns = read_exa_api_key(key_file)
    assert val == secret
    assert len(warns) == 1
    assert "0o644" in warns[0]
    assert secret not in warns[0]

    st = inspect_exa_key(key_file)
    assert st.configured and not st.perms_ok
    assert st.warning and secret not in st.warning

    os.chmod(key_file, 0o600)
    val_ok, warns_ok = read_exa_api_key(key_file)
    assert val_ok == secret
    assert warns_ok == []


def test_subprocess_env_strips_exa_api_key(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("EXA_API_KEY", "should-never-leak")
    env = sanitized_subprocess_env({"EXA_API_KEY": "also-blocked", "SAFE_VAR": "1"})
    assert "EXA_API_KEY" not in env
    assert env["SAFE_VAR"] == "1"
    assert scrub_secret("err: secret123 failed", "secret123") == "err: [REDACTED] failed"


def test_config_cap_default_save_and_env_override(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    cfg_file = tmp_path / "scout" / "config.toml"
    monkeypatch.delenv("SCOUT_MONTHLY_CAP_USD", raising=False)

    cfg0 = load_config(cfg_file)
    assert cfg0.monthly_cap_usd == DEFAULT_MONTHLY_CAP_USD
    assert cfg0.cap_source == "default"

    cfg1 = save_monthly_cap(50.0, cfg_file)
    assert cfg1.monthly_cap_usd == 50.0
    assert cfg1.cap_source == "config"
    assert stat.S_IMODE(cfg_file.stat().st_mode) == 0o600

    monkeypatch.setenv("SCOUT_MONTHLY_CAP_USD", "75.5")
    cfg2 = load_config(cfg_file)
    assert cfg2.monthly_cap_usd == 75.5
    assert cfg2.cap_source == "env"

    with pytest.raises(ValueError):
        save_monthly_cap(0.0, cfg_file)
    with pytest.raises(ValueError):
        save_monthly_cap(-5.0, cfg_file)
    with pytest.raises(ValueError):
        save_monthly_cap(float("nan"), cfg_file)
