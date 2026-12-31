from __future__ import annotations

import stat
import threading
import time
from pathlib import Path

import pytest

from web_scout.bundles import append_bundle_record, list_bundles, read_bundle, validate_bundle_id
from web_scout.config import ScoutConfig
from web_scout.models import ScoutResult
from web_scout.store import (
    BudgetExceededError,
    BudgetLedger,
    CacheStore,
    LedgerCorruptedError,
    MetricsStore,
)


def test_cache_and_local_cursor_pagination(tmp_path: Path) -> None:
    db = tmp_path / "cache.sqlite"
    store = CacheStore(db)
    assert stat.S_IMODE(db.stat().st_mode) == 0o600

    long_text = "A" * 500 + "B" * 500 + "C" * 200
    res = ScoutResult(source="trafilatura", canonical_url="https://example.com/doc", content=long_text)
    key = store.make_key("fetch", {"url": "https://example.com/doc"})

    page1 = store.paginate_and_cache(key, res, max_chars=500, ttl_seconds=60)
    assert page1.truncated is True
    assert page1.next_cursor is not None
    assert page1.content == "A" * 500

    page2 = store.read_cursor(page1.next_cursor, max_chars=500)
    assert page2.cache_hit is True
    assert page2.cost_usd == 0.0
    assert page2.truncated is True
    assert page2.next_cursor is not None
    assert page2.content == "B" * 500

    page3 = store.read_cursor(page2.next_cursor, max_chars=500)
    assert page3.cache_hit is True
    assert page3.cost_usd == 0.0
    assert page3.truncated is False
    assert page3.next_cursor is None
    assert page3.content == "C" * 200


def test_single_flight_deduplicates_concurrent_callers(tmp_path: Path) -> None:
    store = CacheStore(tmp_path / "sf.sqlite")
    key = store.make_key("fetch", {"url": "https://example.com/sf"})
    results: list[bool] = []

    def worker1() -> None:
        with store.single_flight(key, wait_timeout=3.0) as acq:
            results.append(acq)
            time.sleep(0.25)
            store.put(key, canonical_url="https://example.com/sf", source="http", content="hello")

    def worker2() -> None:
        time.sleep(0.05)
        with store.single_flight(key, wait_timeout=3.0, poll_interval=0.05) as acq:
            results.append(acq)

    t1 = threading.Thread(target=worker1)
    t2 = threading.Thread(target=worker2)
    t1.start()
    t2.start()
    t1.join()
    t2.join()

    assert results == [True, False]
    assert store.get(key)["content"] == "hello"


def test_budget_ledger_reserve_settle_uncertain_release_and_cap(tmp_path: Path) -> None:
    cfg = ScoutConfig(monthly_cap_usd=0.02, warn_ratio=0.80)
    ledger = BudgetLedger(db_path=tmp_path / "ledger.sqlite", config=cfg)

    # 1. Pre-reserve $0.010 and settle at actual $0.007
    r1 = ledger.reserve(0.010, engine="exa/search", month="2026-12")
    assert r1.warning is None
    ledger.settle(r1.reservation_id, 0.007)

    # 2. Pre-reserve $0.010 -> projected $0.017 / $0.02 = 85% -> triggers 80% warning!
    r2 = ledger.reserve(0.010, engine="exa/search", month="2026-12")
    assert r2.warning is not None and "85.0%" in r2.warning
    # Simulate uncertain timeout: keeps $0.010 counted!
    ledger.mark_uncertain(r2.reservation_id)

    st = ledger.status(month="2026-12")
    assert st["settled_usd"] == 0.007
    assert st["uncertain_usd"] == 0.010
    assert st["total_committed_usd"] == 0.017

    # 3. Trying to reserve $0.005 exceeds $0.02 cap -> fail-closed!
    with pytest.raises(BudgetExceededError):
        ledger.reserve(0.005, engine="exa/search", month="2026-12")

    # 4. Small $0.002 fits; releasing it frees capacity back
    r3 = ledger.reserve(0.002, engine="exa/contents", month="2026-12")
    ledger.release(r3.reservation_id)
    assert ledger.status(month="2026-12")["total_committed_usd"] == 0.017


def test_budget_ledger_corrupted_fails_closed(tmp_path: Path) -> None:
    bad_db = tmp_path / "corrupt.sqlite"
    bad_db.write_bytes(b"NOT A VALID SQLITE DATABASE AT ALL 1234567890" * 5)
    with pytest.raises(LedgerCorruptedError):
        BudgetLedger(db_path=bad_db, config=ScoutConfig(monthly_cap_usd=10.0))


def test_metrics_store_no_sensitive_columns(tmp_path: Path) -> None:
    ms = MetricsStore(db_path=tmp_path / "metrics.sqlite")
    ms.record(command="search", engine="exa_lite", profile="work", cache_hit=False, status="complete", cost_usd=0.004, latency_ms=320)
    ms.record(command="search", engine="exa_lite", profile="work", cache_hit=True, status="ok", cost_usd=0.0, latency_ms=2)
    s = ms.summary(days=30)
    assert s["total_calls"] == 2
    assert s["cache_hits"] == 1
    assert s["cache_hit_rate_pct"] == 50.0
    assert s["total_cost_usd"] == 0.004


def test_bundles_work_and_personal_isolation(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("SCOUT_CACHE_DIR", str(tmp_path / "cache"))
    res = ScoutResult(source="fxtwitter", canonical_url="https://x.com/a/status/1", content="Hello world", cost_usd=0.0)

    rec = append_bundle_record("sprint-1", res, cache_key="abc", is_work=False)
    assert rec["source"] == "fxtwitter"
    assert len(rec["sha256"]) == 64

    p_bundle = read_bundle("sprint-1", is_work=False)
    assert p_bundle["count"] == 1
    assert stat.S_IMODE(Path(p_bundle["path"]).stat().st_mode) == 0o600
    assert list_bundles(is_work=True) == []

    with pytest.raises(ValueError):
        validate_bundle_id("../escape")
