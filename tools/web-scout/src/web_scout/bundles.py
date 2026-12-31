"""Evidence bundles (~/.cache/scout/bundles/<id>.jsonl & work/bundles/<id>.jsonl, mode 0600)."""

from __future__ import annotations

import json
import os
import re
from pathlib import Path
from typing import Any

from web_scout.config import bundles_dir, ensure_private_file
from web_scout.models import ScoutResult, sha256_text, utc_now_iso

BUNDLE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")


def validate_bundle_id(bundle_id: str) -> str:
    cleaned = (bundle_id or "").strip()
    if not BUNDLE_ID_RE.match(cleaned) or ".." in cleaned:
        raise ValueError(
            f"Invalid bundle ID {bundle_id!r}: use 1-64 chars of [A-Za-z0-9._-] starting with alphanumeric."
        )
    return cleaned


def bundle_path(bundle_id: str, *, is_work: bool = False) -> Path:
    bid = validate_bundle_id(bundle_id)
    return bundles_dir(work=is_work) / f"{bid}.jsonl"


def append_bundle_record(
    bundle_id: str,
    result: ScoutResult,
    *,
    url: str | None = None,
    cache_key: str = "",
    is_work: bool = False,
    excerpt_chars: int = 800,
) -> dict[str, Any]:
    """Append a normalized evidence record to the bundle JSONL file (mode 0600)."""
    path = bundle_path(bundle_id, is_work=is_work)
    content = result.content or ""
    excerpt = content[:excerpt_chars] + ("..." if len(content) > excerpt_chars else "")
    record = {
        "url": url or result.canonical_url,
        "canonical_url": result.canonical_url,
        "fetched_at": result.fetched_at or utc_now_iso(),
        "sha256": sha256_text(content),
        "source": result.source,
        "completeness": result.completeness,
        "excerpt": excerpt,
        "cache_key": cache_key,
        "cost_usd": round(float(result.cost_usd), 6),
    }
    line = json.dumps(record, ensure_ascii=False) + "\n"
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        os.write(fd, line.encode("utf-8"))
    finally:
        os.close(fd)
    ensure_private_file(path)
    return record


def read_bundle(bundle_id: str, *, is_work: bool = False) -> dict[str, Any]:
    path = bundle_path(bundle_id, is_work=is_work)
    if not path.exists():
        raise FileNotFoundError(f"Bundle '{bundle_id}' not found at {path}")
    entries: list[dict[str, Any]] = []
    for raw in path.read_text(encoding="utf-8").splitlines():
        raw = raw.strip()
        if not raw:
            continue
        entries.append(json.loads(raw))
    return {
        "bundle_id": bundle_id,
        "scope": "work" if is_work else "personal",
        "path": str(path),
        "count": len(entries),
        "total_cost_usd": round(sum(float(e.get("cost_usd", 0.0)) for e in entries), 6),
        "entries": entries,
    }


def list_bundles(*, is_work: bool = False) -> list[dict[str, Any]]:
    bdir = bundles_dir(work=is_work)
    items: list[dict[str, Any]] = []
    for p in sorted(bdir.glob("*.jsonl"), key=lambda x: x.stat().st_mtime, reverse=True):
        lines = [ln for ln in p.read_text(encoding="utf-8").splitlines() if ln.strip()]
        items.append(
            {
                "bundle_id": p.stem,
                "scope": "work" if is_work else "personal",
                "path": str(p),
                "entries": len(lines),
                "size_bytes": p.stat().st_size,
            }
        )
    return items
