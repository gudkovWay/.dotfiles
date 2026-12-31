"""SQLite WAL Cache, Local Cursor Store, Single-Flight Lock, Budget Ledger, and 30d Metrics."""

from __future__ import annotations

import json
import os
import secrets
import sqlite3
import time
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator

from web_scout.config import (
    DEFAULT_METRICS_RETENTION_DAYS,
    ScoutConfig,
    ensure_private_dir,
    ensure_private_file,
    ledger_db_path,
    load_config,
    metrics_db_path,
    personal_cache_db,
    work_cache_db,
)
from web_scout.models import ScoutResult, sha256_text, utc_now_iso

MICRO_USD = 1_000_000


class BudgetError(RuntimeError):
    """Fail-closed budget or ledger integrity error."""


class BudgetExceededError(BudgetError):
    """Raised when a paid request would exceed the configured monthly cap."""


class LedgerCorruptedError(BudgetError):
    """Raised fail-closed when the SQLite ledger is corrupted or unreadable."""


def usd_to_micro(usd: float) -> int:
    return max(0, int(round(float(usd) * MICRO_USD)))


def micro_to_usd(micro: int) -> float:
    return round(int(micro) / MICRO_USD, 6)


def current_month_key() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m")


def _connect_sqlite(path: Path, *, timeout: float = 10.0) -> sqlite3.Connection:
    ensure_private_dir(path.parent)
    conn = sqlite3.connect(str(path), timeout=timeout, isolation_level=None)
    conn.row_factory = sqlite3.Row
    ensure_private_file(path)
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA synchronous=NORMAL;")
    conn.execute("PRAGMA busy_timeout=10000;")
    return conn


class CacheStore:
    """SQLite WAL cache + local next_cursor store + cross-process single-flight lock."""

    def __init__(self, db_path: Path) -> None:
        self.db_path = db_path
        self._init_schema()

    @classmethod
    def for_profile(cls, *, is_work: bool, repo_id: str | None = None) -> "CacheStore":
        path = work_cache_db(repo_id or "work") if is_work else personal_cache_db()
        return cls(path)

    def _connect(self) -> sqlite3.Connection:
        return _connect_sqlite(self.db_path)

    def _init_schema(self) -> None:
        with self._connect() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS cache_entries (
                    cache_key TEXT PRIMARY KEY,
                    canonical_url TEXT NOT NULL,
                    source TEXT NOT NULL,
                    fetched_at TEXT NOT NULL,
                    expires_at REAL NOT NULL,
                    content TEXT NOT NULL,
                    citations_json TEXT NOT NULL,
                    completeness TEXT NOT NULL,
                    status TEXT,
                    meta_json TEXT NOT NULL,
                    structured_json TEXT,
                    sha256 TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_cache_expires ON cache_entries(expires_at);

                CREATE TABLE IF NOT EXISTS cursors (
                    cursor_id TEXT PRIMARY KEY,
                    cache_key TEXT NOT NULL,
                    offset INTEGER NOT NULL,
                    max_chars INTEGER NOT NULL,
                    created_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_cursors_created ON cursors(created_at);

                CREATE TABLE IF NOT EXISTS inflight (
                    cache_key TEXT PRIMARY KEY,
                    owner_pid INTEGER NOT NULL,
                    started_at REAL NOT NULL,
                    expires_at REAL NOT NULL
                );
                """
            )

    @staticmethod
    def make_key(namespace: str, payload: Any) -> str:
        raw = json.dumps({"ns": namespace, "p": payload}, sort_keys=True, ensure_ascii=False)
        return sha256_text(raw)

    def get(self, cache_key: str) -> dict[str, Any] | None:
        now = time.time()
        with self._connect() as conn:
            row = conn.execute(
                "SELECT * FROM cache_entries WHERE cache_key = ? AND expires_at > ?",
                (cache_key, now),
            ).fetchone()
        if row is None:
            return None
        return {
            "cache_key": row["cache_key"],
            "canonical_url": row["canonical_url"],
            "source": row["source"],
            "fetched_at": row["fetched_at"],
            "content": row["content"],
            "citations": json.loads(row["citations_json"]),
            "completeness": row["completeness"],
            "status": row["status"],
            "meta": json.loads(row["meta_json"]),
            "structured": json.loads(row["structured_json"]) if row["structured_json"] else None,
            "sha256": row["sha256"],
        }

    def put(
        self,
        cache_key: str,
        *,
        canonical_url: str,
        source: str,
        content: str,
        citations: list[dict[str, Any]] | None = None,
        completeness: str = "complete",
        status: str | None = None,
        meta: dict[str, Any] | None = None,
        structured: Any = None,
        ttl_seconds: int = 86400,
        fetched_at: str | None = None,
    ) -> str:
        ts = fetched_at or utc_now_iso()
        exp = time.time() + max(1, int(ttl_seconds))
        digest = sha256_text(content)
        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE;")
            try:
                conn.execute(
                    """
                    INSERT OR REPLACE INTO cache_entries
                    (cache_key, canonical_url, source, fetched_at, expires_at, content,
                     citations_json, completeness, status, meta_json, structured_json, sha256)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        cache_key,
                        canonical_url,
                        source,
                        ts,
                        exp,
                        content,
                        json.dumps(citations or [], ensure_ascii=False),
                        completeness,
                        status,
                        json.dumps(meta or {}, ensure_ascii=False),
                        json.dumps(structured, ensure_ascii=False) if structured is not None else None,
                        digest,
                    ),
                )
                conn.execute("COMMIT;")
            except Exception:
                conn.execute("ROLLBACK;")
                raise
        return digest

    def create_cursor(self, cache_key: str, offset: int, max_chars: int) -> str:
        cursor_id = "cur_" + secrets.token_hex(6)
        now = time.time()
        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE;")
            try:
                conn.execute(
                    "INSERT INTO cursors (cursor_id, cache_key, offset, max_chars, created_at) VALUES (?, ?, ?, ?, ?)",
                    (cursor_id, cache_key, int(offset), int(max_chars), now),
                )
                # Opportunistically prune cursors older than 7 days
                conn.execute("DELETE FROM cursors WHERE created_at < ?", (now - 7 * 86400,))
                conn.execute("COMMIT;")
            except Exception:
                conn.execute("ROLLBACK;")
                raise
        return cursor_id

    def read_cursor(
        self,
        cursor_id: str,
        *,
        max_chars: int | None = None,
        profile: str = "default",
    ) -> ScoutResult:
        with self._connect() as conn:
            cur = conn.execute(
                "SELECT * FROM cursors WHERE cursor_id = ?",
                (cursor_id,),
            ).fetchone()
            if cur is None:
                raise KeyError(f"Unknown or expired cursor: {cursor_id}")
            entry = conn.execute(
                "SELECT * FROM cache_entries WHERE cache_key = ?",
                (cur["cache_key"],),
            ).fetchone()
            if entry is None:
                raise KeyError(f"Cached content for cursor {cursor_id} is no longer available")

        full_text = entry["content"]
        offset = int(cur["offset"])
        chunk_size = int(max_chars or cur["max_chars"] or 12000)
        chunk = full_text[offset : offset + chunk_size]
        next_offset = offset + len(chunk)
        truncated = next_offset < len(full_text)
        next_cur = (
            self.create_cursor(cur["cache_key"], next_offset, chunk_size) if truncated else None
        )
        meta = json.loads(entry["meta_json"])
        meta.update(
            {
                "chunk_offset": offset,
                "chunk_end": next_offset,
                "total_chars": len(full_text),
            }
        )
        return ScoutResult(
            source=entry["source"],
            canonical_url=entry["canonical_url"],
            fetched_at=entry["fetched_at"],
            content=chunk,
            citations=json.loads(entry["citations_json"]),
            completeness=entry["completeness"],
            truncated=truncated,
            next_cursor=next_cur,
            cache_hit=True,
            cost_usd=0.0,
            status=entry["status"],
            profile=profile,
            meta=meta,
            structured=json.loads(entry["structured_json"]) if entry["structured_json"] else None,
        )

    def paginate_and_cache(
        self,
        cache_key: str,
        result: ScoutResult,
        *,
        max_chars: int = 12000,
        ttl_seconds: int = 86400,
        store_in_cache: bool = True,
    ) -> ScoutResult:
        """Persist full content in SQLite and return first max_chars slice + local next_cursor."""
        full_content = result.content or ""
        if store_in_cache:
            self.put(
                cache_key,
                canonical_url=result.canonical_url,
                source=result.source,
                content=full_content,
                citations=result.citations,
                completeness=result.completeness,
                status=result.status,
                meta=result.meta,
                structured=result.structured,
                ttl_seconds=ttl_seconds,
                fetched_at=result.fetched_at,
            )
        if max_chars > 0 and len(full_content) > max_chars:
            chunk = full_content[:max_chars]
            next_cursor = self.create_cursor(cache_key, max_chars, max_chars)
            meta = dict(result.meta)
            meta.update(
                {
                    "chunk_offset": 0,
                    "chunk_end": max_chars,
                    "total_chars": len(full_content),
                }
            )
            return ScoutResult(
                source=result.source,
                canonical_url=result.canonical_url,
                fetched_at=result.fetched_at,
                content=chunk,
                citations=result.citations,
                completeness=result.completeness,
                truncated=True,
                next_cursor=next_cursor,
                cache_hit=result.cache_hit,
                cost_usd=result.cost_usd,
                status=result.status,
                profile=result.profile,
                egress=result.egress,
                bundle_id=result.bundle_id,
                warnings=list(result.warnings),
                meta=meta,
                structured=result.structured,
            )
        return result

    @contextmanager
    def single_flight(
        self,
        cache_key: str,
        *,
        lock_ttl: float = 45.0,
        wait_timeout: float = 15.0,
        poll_interval: float = 0.15,
    ) -> Iterator[bool]:
        """Cross-process single-flight coordinator.

        Yields True if this caller acquired the flight lock (should execute network call),
        or False if another process completed and populated cache while we waited.
        """
        pid = os.getpid()
        deadline = time.monotonic() + wait_timeout
        acquired = False
        try:
            while True:
                now = time.time()
                with self._connect() as conn:
                    conn.execute("BEGIN IMMEDIATE;")
                    try:
                        conn.execute("DELETE FROM inflight WHERE expires_at <= ?", (now,))
                        existing = conn.execute(
                            "SELECT owner_pid, expires_at FROM inflight WHERE cache_key = ?",
                            (cache_key,),
                        ).fetchone()
                        if existing is None:
                            conn.execute(
                                "INSERT INTO inflight (cache_key, owner_pid, started_at, expires_at) VALUES (?, ?, ?, ?)",
                                (cache_key, pid, now, now + lock_ttl),
                            )
                            conn.execute("COMMIT;")
                            acquired = True
                            break
                        conn.execute("COMMIT;")
                    except Exception:
                        conn.execute("ROLLBACK;")
                        raise

                # Another process holds the flight lock — wait for cache population
                if self.get(cache_key) is not None:
                    yield False
                    return
                if time.monotonic() >= deadline:
                    # Timed out waiting for peer; fall through and run independently
                    break
                time.sleep(poll_interval)
                if self.get(cache_key) is not None:
                    yield False
                    return

            yield True
        finally:
            if acquired:
                try:
                    with self._connect() as conn:
                        conn.execute("BEGIN IMMEDIATE;")
                        conn.execute(
                            "DELETE FROM inflight WHERE cache_key = ? AND owner_pid = ?",
                            (cache_key, pid),
                        )
                        conn.execute("COMMIT;")
                except sqlite3.Error:
                    pass


@dataclass(frozen=True)
class BudgetReservation:
    reservation_id: str
    month: str
    reserved_micro_usd: int
    cap_micro_usd: int
    projected_used_micro_usd: int
    warning: str | None = None


class BudgetLedger:
    """Atomic BEGIN IMMEDIATE micro-USD monthly Exa budget ledger (fail-closed)."""

    def __init__(self, db_path: Path | None = None, config: ScoutConfig | None = None) -> None:
        self.db_path = db_path or ledger_db_path()
        self.config = config or load_config()
        self._init_and_verify()

    def _connect(self) -> sqlite3.Connection:
        try:
            return _connect_sqlite(self.db_path)
        except sqlite3.DatabaseError as exc:
            raise LedgerCorruptedError(
                f"Budget ledger at {self.db_path} is corrupted; refusing paid Exa request (fail-closed)."
            ) from exc

    def _init_and_verify(self) -> None:
        try:
            with self._connect() as conn:
                chk = conn.execute("PRAGMA quick_check;").fetchone()
                if not chk or str(chk[0]).lower() != "ok":
                    raise LedgerCorruptedError(
                        f"Budget ledger failed integrity check ({chk[0] if chk else 'empty'}); failing closed."
                    )
                conn.executescript(
                    """
                    CREATE TABLE IF NOT EXISTS ledger_entries (
                        reservation_id TEXT PRIMARY KEY,
                        month TEXT NOT NULL,
                        engine TEXT NOT NULL,
                        status TEXT NOT NULL, -- reserved | settled | uncertain | released
                        reserved_micro_usd INTEGER NOT NULL,
                        actual_micro_usd INTEGER NOT NULL DEFAULT 0,
                        created_at TEXT NOT NULL,
                        settled_at TEXT
                    );
                    CREATE INDEX IF NOT EXISTS idx_ledger_month_status ON ledger_entries(month, status);
                    """
                )
        except LedgerCorruptedError:
            raise
        except sqlite3.DatabaseError as exc:
            raise LedgerCorruptedError(
                f"Budget ledger at {self.db_path} is unreadable/corrupted; refusing paid Exa request."
            ) from exc

    def _month_usage_micro(self, conn: sqlite3.Connection, month: str) -> tuple[int, int, int]:
        """Return (settled_micro, reserved_or_uncertain_micro, uncertain_micro)."""
        row = conn.execute(
            """
            SELECT
                COALESCE(SUM(CASE WHEN status = 'settled' THEN actual_micro_usd ELSE 0 END), 0) AS settled,
                COALESCE(SUM(CASE WHEN status IN ('reserved', 'uncertain') THEN reserved_micro_usd ELSE 0 END), 0) AS held,
                COALESCE(SUM(CASE WHEN status = 'uncertain' THEN reserved_micro_usd ELSE 0 END), 0) AS uncertain
            FROM ledger_entries
            WHERE month = ?
            """,
            (month,),
        ).fetchone()
        return int(row["settled"]), int(row["held"]), int(row["uncertain"])

    def status(self, month: str | None = None) -> dict[str, Any]:
        m = month or current_month_key()
        cap_micro = usd_to_micro(self.config.monthly_cap_usd)
        try:
            with self._connect() as conn:
                settled, held, uncertain = self._month_usage_micro(conn, m)
                counts = conn.execute(
                    "SELECT status, COUNT(*) as n FROM ledger_entries WHERE month = ? GROUP BY status",
                    (m,),
                ).fetchall()
        except sqlite3.DatabaseError as exc:
            raise LedgerCorruptedError(f"Budget ledger corrupted: {exc}") from exc

        total_used = settled + held
        remaining = max(0, cap_micro - total_used)
        ratio = (total_used / cap_micro) if cap_micro > 0 else 1.0
        warning = None
        if ratio >= 1.0:
            warning = f"Monthly Exa budget cap reached (${micro_to_usd(total_used):.4f} / ${self.config.monthly_cap_usd:.2f})"
        elif ratio >= self.config.warn_ratio:
            warning = (
                f"Exa budget at {ratio * 100:.1f}% of monthly cap "
                f"(${micro_to_usd(total_used):.4f} / ${self.config.monthly_cap_usd:.2f})"
            )
        return {
            "month": m,
            "cap_usd": round(self.config.monthly_cap_usd, 6),
            "cap_source": self.config.cap_source,
            "config_path": str(self.config.config_path),
            "ledger_path": str(self.db_path),
            "settled_usd": micro_to_usd(settled),
            "reserved_usd": micro_to_usd(held),
            "uncertain_usd": micro_to_usd(uncertain),
            "total_committed_usd": micro_to_usd(total_used),
            "remaining_usd": micro_to_usd(remaining),
            "utilization_pct": round(ratio * 100, 2),
            "warn_threshold_pct": round(self.config.warn_ratio * 100, 1),
            "warning": warning,
            "counts": {row["status"]: int(row["n"]) for row in counts},
        }

    def reserve(
        self,
        estimate_usd: float,
        *,
        engine: str = "exa",
        month: str | None = None,
    ) -> BudgetReservation:
        """Atomically pre-reserve micro-USD using BEGIN IMMEDIATE before any paid HTTP call."""
        m = month or current_month_key()
        est_micro = max(1, usd_to_micro(estimate_usd))
        cap_micro = usd_to_micro(self.config.monthly_cap_usd)
        res_id = "res_" + secrets.token_hex(8)
        now_iso = utc_now_iso()

        try:
            with self._connect() as conn:
                conn.execute("BEGIN IMMEDIATE;")
                try:
                    settled, held, _ = self._month_usage_micro(conn, m)
                    current_used = settled + held
                    projected = current_used + est_micro
                    if projected > cap_micro:
                        conn.execute("ROLLBACK;")
                        raise BudgetExceededError(
                            f"Monthly Exa budget cap exceeded: committed ${micro_to_usd(current_used):.4f} + "
                            f"estimate ${micro_to_usd(est_micro):.4f} > cap ${self.config.monthly_cap_usd:.2f}. "
                            f"Adjust with `scout budget --set-cap <usd>` or use $0 routes."
                        )
                    conn.execute(
                        """
                        INSERT INTO ledger_entries
                        (reservation_id, month, engine, status, reserved_micro_usd, actual_micro_usd, created_at)
                        VALUES (?, ?, ?, 'reserved', ?, 0, ?)
                        """,
                        (res_id, m, engine, est_micro, now_iso),
                    )
                    conn.execute("COMMIT;")
                except BudgetError:
                    raise
                except Exception:
                    conn.execute("ROLLBACK;")
                    raise
        except BudgetError:
            raise
        except sqlite3.DatabaseError as exc:
            raise LedgerCorruptedError(
                f"Budget ledger error during pre-reservation; refusing paid Exa request: {exc}"
            ) from exc

        warning = None
        if cap_micro > 0 and (projected / cap_micro) >= self.config.warn_ratio:
            warning = (
                f"Exa budget warning: {(projected / cap_micro) * 100:.1f}% of monthly cap "
                f"(${micro_to_usd(projected):.4f} / ${self.config.monthly_cap_usd:.2f})"
            )
        return BudgetReservation(
            reservation_id=res_id,
            month=m,
            reserved_micro_usd=est_micro,
            cap_micro_usd=cap_micro,
            projected_used_micro_usd=projected,
            warning=warning,
        )

    def settle(self, reservation_id: str, actual_usd: float) -> float:
        """Reconcile a reservation with actual costDollars.total."""
        actual_micro = usd_to_micro(actual_usd)
        now_iso = utc_now_iso()
        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE;")
            try:
                conn.execute(
                    """
                    UPDATE ledger_entries
                    SET status = 'settled', actual_micro_usd = ?, settled_at = ?
                    WHERE reservation_id = ?
                    """,
                    (actual_micro, now_iso, reservation_id),
                )
                conn.execute("COMMIT;")
            except Exception:
                conn.execute("ROLLBACK;")
                raise
        return micro_to_usd(actual_micro)

    def release(self, reservation_id: str) -> None:
        """Release a reservation when a request failed cleanly before billing (e.g., 400/401/connect refused)."""
        now_iso = utc_now_iso()
        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE;")
            try:
                conn.execute(
                    """
                    UPDATE ledger_entries
                    SET status = 'released', actual_micro_usd = 0, settled_at = ?
                    WHERE reservation_id = ?
                    """,
                    (now_iso, reservation_id),
                )
                conn.execute("COMMIT;")
            except Exception:
                conn.execute("ROLLBACK;")
                raise

    def mark_uncertain(self, reservation_id: str) -> None:
        """Keep reservation counted against cap after an uncertain timeout/read error (no blind retries!)."""
        now_iso = utc_now_iso()
        with self._connect() as conn:
            conn.execute("BEGIN IMMEDIATE;")
            try:
                conn.execute(
                    """
                    UPDATE ledger_entries
                    SET status = 'uncertain', settled_at = ?
                    WHERE reservation_id = ?
                    """,
                    (now_iso, reservation_id),
                )
                conn.execute("COMMIT;")
            except Exception:
                conn.execute("ROLLBACK;")
                raise


class MetricsStore:
    """30-day Phase-C telemetry store. Strictly NO query strings or URLs!"""

    def __init__(self, db_path: Path | None = None) -> None:
        self.db_path = db_path or metrics_db_path()
        self._init_schema()

    def _connect(self) -> sqlite3.Connection:
        return _connect_sqlite(self.db_path)

    def _init_schema(self) -> None:
        with self._connect() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS metrics (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    ts REAL NOT NULL,
                    command TEXT NOT NULL,
                    engine TEXT NOT NULL,
                    profile TEXT NOT NULL,
                    cache_hit INTEGER NOT NULL,
                    status TEXT NOT NULL,
                    cost_micro_usd INTEGER NOT NULL,
                    latency_ms INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_metrics_ts ON metrics(ts);
                """
            )

    def record(
        self,
        *,
        command: str,
        engine: str,
        profile: str,
        cache_hit: bool,
        status: str,
        cost_usd: float,
        latency_ms: int,
    ) -> None:
        now = time.time()
        cutoff = now - DEFAULT_METRICS_RETENTION_DAYS * 86400
        try:
            with self._connect() as conn:
                conn.execute("BEGIN IMMEDIATE;")
                conn.execute(
                    """
                    INSERT INTO metrics (ts, command, engine, profile, cache_hit, status, cost_micro_usd, latency_ms)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        now,
                        command,
                        engine,
                        profile,
                        1 if cache_hit else 0,
                        status,
                        usd_to_micro(cost_usd),
                        max(0, int(latency_ms)),
                    ),
                )
                conn.execute("DELETE FROM metrics WHERE ts < ?", (cutoff,))
                conn.execute("COMMIT;")
        except sqlite3.Error:
            pass

    def summary(self, days: int = 30) -> dict[str, Any]:
        cutoff = time.time() - max(1, days) * 86400
        with self._connect() as conn:
            row = conn.execute(
                """
                SELECT
                    COUNT(*) AS total_calls,
                    COALESCE(SUM(cache_hit), 0) AS cache_hits,
                    COALESCE(SUM(cost_micro_usd), 0) AS cost_micro_usd,
                    COALESCE(AVG(latency_ms), 0) AS avg_latency_ms
                FROM metrics
                WHERE ts >= ?
                """,
                (cutoff,),
            ).fetchone()
            by_engine = conn.execute(
                """
                SELECT engine, COUNT(*) AS calls, COALESCE(SUM(cost_micro_usd), 0) AS cost_micro
                FROM metrics
                WHERE ts >= ?
                GROUP BY engine
                ORDER BY calls DESC
                """,
                (cutoff,),
            ).fetchall()
        total = int(row["total_calls"])
        hits = int(row["cache_hits"])
        return {
            "window_days": days,
            "total_calls": total,
            "cache_hits": hits,
            "cache_hit_rate_pct": round((hits / total) * 100, 1) if total else 0.0,
            "total_cost_usd": micro_to_usd(int(row["cost_micro_usd"])),
            "avg_latency_ms": round(float(row["avg_latency_ms"]), 1),
            "by_engine": [
                {
                    "engine": r["engine"],
                    "calls": int(r["calls"]),
                    "cost_usd": micro_to_usd(int(r["cost_micro"])),
                }
                for r in by_engine
            ],
        }
