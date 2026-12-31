from __future__ import annotations

import json
from pathlib import Path
from unittest.mock import patch

import httpx
import pytest

from web_scout.config import ScoutConfig
from web_scout.egress import EgressRoute
from web_scout.exa import (
    ExaRequestError,
    ExaValidationError,
    build_contents_payload,
    build_search_payload,
    run_exa_contents,
    run_exa_search,
    validate_no_deprecated_params,
)
from web_scout.privacy import PrivacyViolationError, WorkContext
from web_scout.store import BudgetLedger, CacheStore, MetricsStore


def test_search_payload_lite_strict_allowlist_zero_deprecated() -> None:
    p = build_search_payload(
        "Exa dynamic highlights",
        mode="lite",
        num_results=5,
        include_domains=["docs.exa.ai"],
        exclude_domains=["medium.com"],
        after="2026-01-01",
        highlights_chars=600,
    )
    assert p["type"] == "lite"
    assert p["startPublishedDate"] == "2026-01-01T00:00:00.000Z"
    assert p["contents"] == {"highlights": {"maxCharacters": 600}}
    assert "livecrawl" not in p
    assert "subpages" not in p
    assert "outputSchema" not in p
    assert "objective" not in p

    # lite rejects outputSchema and objective so it NEVER triggers 400
    with pytest.raises(ExaValidationError):
        build_search_payload("q", mode="lite", schema={"type": "object"})
    with pytest.raises(ExaValidationError):
        build_search_payload("q", mode="lite", objective="find docs")


def test_search_payload_auto_deep_and_banned_params() -> None:
    p_deep = build_search_payload(
        "compare sqlite wal vs duckdb",
        mode="deep",
        objective="Compare durability and latency",
        schema={"type": "object", "properties": {"winner": {"type": "string"}}},
    )
    assert p_deep["type"] == "deep"
    assert "outputSchema" in p_deep
    assert p_deep["objective"] == "Compare durability and latency"

    # Banned deprecated params rejected explicitly
    for bad_cat in ("tweet", "github", "pdf"):
        with pytest.raises(ExaValidationError):
            build_search_payload("q", mode="auto", category=bad_cat)

    with pytest.raises(ExaValidationError):
        validate_no_deprecated_params("/search", {"query": "q", "livecrawl": "always"})
    with pytest.raises(ExaValidationError):
        validate_no_deprecated_params("/search", {"query": "q", "subpages": 5})
    with pytest.raises(ExaValidationError):
        validate_no_deprecated_params("/search", {"query": "q", "contents": {"extras": {"codeBlocks": True}}})
    with pytest.raises(ExaValidationError):
        validate_no_deprecated_params("/search", {"query": "q", "contents": {"highlights": True, "text": True}})
    with pytest.raises(ExaValidationError):
        validate_no_deprecated_params("/research/tasks", {"query": "q"})
    with pytest.raises(ExaValidationError):
        validate_no_deprecated_params("/findSimilar", {"url": "https://example.com"})


def test_contents_payload_single_view_and_subpages() -> None:
    p1 = build_contents_payload(
        ["https://docs.exa.ai"],
        subpages=8,
        subpage_target=["docs", "api", "changelog", "pricing"],
        highlights_query="pricing",
        max_age_hours=24,
    )
    assert p1["subpages"] == 8
    assert p1["subpageTarget"] == ["docs", "api", "changelog", "pricing"]
    assert p1["maxAgeHours"] == 24
    assert "highlights" in p1 and "text" not in p1 and "summary" not in p1
    assert "livecrawl" not in p1

    # Schema switches single view to summary (no double-billing!)
    p2 = build_contents_payload(
        ["https://docs.exa.ai"],
        schema={"type": "object", "properties": {"price": {"type": "string"}}},
    )
    assert "summary" in p2 and "highlights" not in p2 and "text" not in p2


def test_run_exa_search_reconciles_cost_caches_and_handles_timeout(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    key_file = tmp_path / "exa_key"
    key_file.write_text("exa_test_key_never_print\n", encoding="utf-8")
    key_file.chmod(0o600)
    monkeypatch.setenv("SCOUT_EXA_KEY_FILE", str(key_file))

    cfg = ScoutConfig(monthly_cap_usd=10.0)
    cache = CacheStore(tmp_path / "cache.sqlite")
    ledger = BudgetLedger(tmp_path / "ledger.sqlite", config=cfg)
    metrics = MetricsStore(tmp_path / "metrics.sqlite")
    ctx = WorkContext(profile="default")

    fake_resp = httpx.Response(
        200,
        json={
            "requestId": "req_123",
            "costDollars": {"total": 0.004},
            "results": [
                {
                    "title": "Exa Highlights Docs",
                    "url": "https://docs.exa.ai/highlights",
                    "publishedDate": "2026-12-01",
                    "highlights": ["Dynamic highlights cut tokens by 5x-16x."],
                }
            ],
        },
    )
    route = EgressRoute(mode="global_proxy", proxy_url="http://127.0.0.1:10090")

    with patch("web_scout.exa.request_with_fallback", return_value=(fake_resp, route)) as m_req:
        r1 = run_exa_search(
            "Exa highlights",
            mode="lite",
            num_results=2,
            ctx=ctx,
            config=cfg,
            cache=cache,
            ledger=ledger,
            metrics=metrics,
        )
        assert r1.cache_hit is False
        assert r1.cost_usd == 0.004
        assert "Dynamic highlights" in r1.content
        assert m_req.call_count == 1
        assert ledger.status()["settled_usd"] == 0.004

        # Second identical call hits SQLite cache at $0!
        r2 = run_exa_search(
            "Exa highlights",
            mode="lite",
            num_results=2,
            ctx=ctx,
            config=cfg,
            cache=cache,
            ledger=ledger,
            metrics=metrics,
        )
        assert r2.cache_hit is True
        assert r2.cost_usd == 0.0
        assert m_req.call_count == 1

    # Timeout keeps reservation as 'uncertain' and NEVER retries blindly
    with patch("web_scout.exa.request_with_fallback", side_effect=httpx.ReadTimeout("timed out")) as m_to:
        with pytest.raises(ExaRequestError):
            run_exa_search(
                "Another query timeout",
                mode="lite",
                num_results=2,
                ctx=ctx,
                config=cfg,
                cache=cache,
                ledger=ledger,
                metrics=metrics,
            )
        assert m_to.call_count == 1
        assert ledger.status()["uncertain_usd"] == 0.005


def test_exa_contents_blocked_on_internal_url_in_work_profile(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    san_file = tmp_path / "work-sanitizer.yaml"
    san_file.write_text(
        """
auto_derive_from_work_repos: false
blocked_hosts:
  - gitlab.corp.example
  - "*.corp.example"
""",
        encoding="utf-8",
    )
    monkeypatch.setenv("SCOUT_SANITIZER_FILE", str(san_file))
    wctx = WorkContext(profile="work", repo_id="corp-frontend")
    with pytest.raises(PrivacyViolationError):
        run_exa_contents(
            ["https://gitlab.corp.example/common/frontend"],
            ctx=wctx,
            cache=CacheStore(tmp_path / "w.sqlite"),
            ledger=BudgetLedger(tmp_path / "l.sqlite"),
            metrics=MetricsStore(tmp_path / "m.sqlite"),
        )
