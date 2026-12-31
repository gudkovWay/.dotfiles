"""Uniform result contract and helpers for web-scout."""

from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit


TRACKING_QUERY_PARAMS = {
    "utm_source",
    "utm_medium",
    "utm_campaign",
    "utm_term",
    "utm_content",
    "utm_id",
    "fbclid",
    "gclid",
    "yclid",
    "mc_cid",
    "mc_eid",
    "s",  # twitter share param
    "t",  # twitter share token (only stripped on x.com/twitter.com)
}


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8", errors="replace")).hexdigest()


def canonicalize_url(url: str) -> str:
    raw = (url or "").strip()
    if not raw:
        return ""
    if "://" not in raw and not raw.startswith("scout://"):
        raw = "https://" + raw
    parts = urlsplit(raw)
    scheme = parts.scheme.lower() or "https"
    netloc = parts.netloc.lower()
    if netloc.endswith(":80") and scheme == "http":
        netloc = netloc[:-3]
    elif netloc.endswith(":443") and scheme == "https":
        netloc = netloc[:-4]
    is_twitter = netloc in {"x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"}
    query_pairs = []
    for k, v in parse_qsl(parts.query, keep_blank_values=True):
        kl = k.lower()
        if kl.startswith("utm_") or kl in {"fbclid", "gclid", "yclid", "mc_cid", "mc_eid"}:
            continue
        if is_twitter and kl in {"s", "t"}:
            continue
        query_pairs.append((k, v))
    query = urlencode(query_pairs, doseq=True)
    path = parts.path or "/"
    if path != "/" and path.endswith("/"):
        path = path.rstrip("/")
    return urlunsplit((scheme, netloc, path, query, ""))


@dataclass
class ScoutResult:
    source: str
    canonical_url: str
    content: str = ""
    citations: list[dict[str, Any]] = field(default_factory=list)
    completeness: str = "complete"  # complete | partial | unavailable | gated | delegated | error
    truncated: bool = False
    next_cursor: str | None = None
    cache_hit: bool = False
    cost_usd: float = 0.0
    fetched_at: str = field(default_factory=utc_now_iso)
    status: str | None = None
    profile: str = "default"
    egress: str | None = None
    bundle_id: str | None = None
    warnings: list[str] = field(default_factory=list)
    meta: dict[str, Any] = field(default_factory=dict)
    structured: Any = None

    def to_dict(self) -> dict[str, Any]:
        data: dict[str, Any] = {
            "source": self.source,
            "canonical_url": self.canonical_url,
            "fetched_at": self.fetched_at,
            "content": self.content,
            "citations": self.citations,
            "completeness": self.completeness,
            "truncated": self.truncated,
            "next_cursor": self.next_cursor,
            "cache_hit": self.cache_hit,
            "cost_usd": round(float(self.cost_usd), 6),
        }
        if self.status is not None:
            data["status"] = self.status
        elif self.completeness == "gated":
            data["status"] = "gated"
        if self.profile:
            data["profile"] = self.profile
        if self.egress:
            data["egress"] = self.egress
        if self.bundle_id:
            data["bundle_id"] = self.bundle_id
        if self.warnings:
            data["warnings"] = self.warnings
        if self.meta:
            data["meta"] = self.meta
        if self.structured is not None:
            data["structured"] = self.structured
        return data

    def to_json(self, indent: int = 2) -> str:
        return json.dumps(self.to_dict(), ensure_ascii=False, indent=indent)

    def to_human_text(self) -> str:
        lines = [
            f"source: {self.source} | completeness: {self.completeness} | cache_hit: {self.cache_hit} | cost_usd: ${self.cost_usd:.6f}",
            f"url: {self.canonical_url}",
        ]
        if self.status:
            lines.append(f"status: {self.status}")
        if self.bundle_id:
            lines.append(f"bundle: {self.bundle_id}")
        if self.warnings:
            for w in self.warnings:
                lines.append(f"warning: {w}")
        if self.content:
            lines.append("")
            lines.append(self.content)
        if self.structured is not None:
            lines.append("")
            lines.append("structured:")
            lines.append(json.dumps(self.structured, ensure_ascii=False, indent=2))
        if self.citations:
            lines.append("")
            lines.append("citations:")
            for c in self.citations[:20]:
                title = c.get("title") or ""
                url = c.get("url") or ""
                lines.append(f"  - {title + ' — ' if title else ''}{url}")
        if self.truncated and self.next_cursor:
            lines.append("")
            lines.append(f"[truncated — continue with: scout fetch --cursor {self.next_cursor}]")
        return "\n".join(lines)
