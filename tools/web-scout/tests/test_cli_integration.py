from __future__ import annotations

import json
from pathlib import Path

import pytest

from web_scout.cli import main


def test_cli_budget_set_cap_and_doctor_json(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("SCOUT_CACHE_DIR", str(tmp_path / "cache"))
    monkeypatch.setenv("SCOUT_CONFIG_DIR", str(tmp_path / "config"))
    monkeypatch.delenv("SCOUT_MONTHLY_CAP_USD", raising=False)
    monkeypatch.delenv("SCOUT_WORK_SCOPE", raising=False)

    rc = main(["budget", "--set-cap", "25.0", "--json"])
    assert rc == 0
    out = json.loads(capsys.readouterr().out)
    assert out["cap_usd"] == 25.0
    assert out["cap_source"] == "config"

    rc2 = main(["doctor", "--profile", "default", "--json"])
    assert rc2 == 0
    doc = json.loads(capsys.readouterr().out)
    assert doc["ok"] is True
    assert doc["config"]["monthly_cap_usd"] == 25.0
    # Secret value must NEVER appear in doctor output
    assert "value" not in doc["exa_secret"]


def test_cli_work_profile_blocks_dirty_search_with_exit_3(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("SCOUT_CACHE_DIR", str(tmp_path / "cache"))
    monkeypatch.setenv("SCOUT_CONFIG_DIR", str(tmp_path / "config"))
    rc = main(["search", "secret token eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3OCJ9.abcdef12345678", "--profile", "work", "--json"])
    assert rc == 3
    err = json.loads(capsys.readouterr().out)
    assert err["completeness"] == "error"
    assert "jwt_token" in err["status"]
    assert "eyJhbGci" not in json.dumps(err)


def test_cli_bundle_list_empty(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("SCOUT_CACHE_DIR", str(tmp_path / "cache"))
    rc = main(["bundle", "list", "--profile", "default", "--json"])
    assert rc == 0
    data = json.loads(capsys.readouterr().out)
    assert data["bundles"] == []
