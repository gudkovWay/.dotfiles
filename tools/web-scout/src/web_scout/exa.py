"""Exact 2026 Exa REST API client (/search & /contents) with strict guardrails and budget accounting."""

from __future__ import annotations

import json
import time
from pathlib import Path
from typing import Any

import httpx

from web_scout.bundles import append_bundle_record
from web_scout.config import ScoutConfig, load_config
from web_scout.egress import classify_tls_error, request_with_fallback
from web_scout.models import ScoutResult, canonicalize_url, utc_now_iso
from web_scout.privacy import WorkContext, enforce_query, enforce_url
from web_scout.secrets import read_exa_api_key, scrub_secret
from web_scout.store import BudgetLedger, CacheStore, MetricsStore

EXA_BASE_URL = "https://api.exa.ai"

BANNED_CATEGORIES = {"tweet", "github", "pdf"}
ALLOWED_CATEGORIES = {
    "company",
    "research paper",
    "news",
    "personal site",
    "financial report",
    "people",
}
BANNED_TOP_KEYS_SEARCH = {"livecrawl", "livecrawlTimeout", "subpages", "subpageTarget"}
BANNED_TOP_KEYS_CONTENTS = {"livecrawl", "livecrawlTimeout"}
LITE_ALLOWED_TOP_KEYS = {
    "query",
    "type",
    "numResults",
    "includeDomains",
    "excludeDomains",
    "startPublishedDate",
    "endPublishedDate",
    "contents",
}
LITE_ALLOWED_CONTENTS_KEYS = {"highlights", "text"}


class ExaValidationError(ValueError):
    """Raised when a payload violates 2026 Exa API rules or billing guardrails."""


class ExaNotConfiguredError(RuntimeError):
    """Raised when ~/.secrets/exa_api_key is missing or empty."""


class ExaRequestError(RuntimeError):
    """Raised on Exa HTTP/network failures (with secrets scrubbed)."""


def parse_schema_arg(schema_arg: str | dict[str, Any] | None) -> dict[str, Any] | None:
    if schema_arg is None:
        return None
    if isinstance(schema_arg, dict):
        return schema_arg
    raw = schema_arg.strip()
    if not raw:
        return None
    if raw.startswith("{"):
        parsed = json.loads(raw)
    else:
        p = Path(raw).expanduser()
        if not p.is_file():
            raise ExaValidationError(f"Schema file not found: {p}")
        parsed = json.loads(p.read_text(encoding="utf-8"))
    if not isinstance(parsed, dict):
        raise ExaValidationError("Schema must decode to a JSON object.")
    return parsed


def validate_no_deprecated_params(endpoint: str, payload: dict[str, Any]) -> None:
    """Hard guardrail asserting zero deprecated 2026 Exa params or double-billing views."""
    if endpoint in ("/research", "/findSimilar") or endpoint.startswith("/research/"):
        raise ExaValidationError(f"Deprecated/disallowed Exa endpoint: {endpoint}")

    cat = payload.get("category")
    if isinstance(cat, str) and cat.lower() in BANNED_CATEGORIES:
        raise ExaValidationError(
            f"Deprecated Exa category {cat!r} is banned (causes 400 or legacy drift); use query + includeDomains."
        )

    if endpoint == "/search":
        for bad in BANNED_TOP_KEYS_SEARCH:
            if bad in payload:
                raise ExaValidationError(f"Deprecated/disallowed param '{bad}' on /search.")
        contents = payload.get("contents")
        if isinstance(contents, dict):
            for bad in ("livecrawl", "livecrawlTimeout", "subpages", "subpageTarget"):
                if bad in contents:
                    raise ExaValidationError(f"Deprecated/disallowed param 'contents.{bad}' on /search.")
            extras = contents.get("extras")
            if isinstance(extras, dict) and "codeBlocks" in extras:
                raise ExaValidationError("Deprecated param 'contents.extras.codeBlocks' is banned.")
            # Guard against accidental double-billing (text + highlights simultaneously)
            views = [k for k in ("highlights", "text", "summary") if k in contents and contents[k]]
            if len(views) > 1:
                raise ExaValidationError(
                    f"Double-billing guardrail: /search contents must request at most 1 view (got {views})."
                )
        if payload.get("type") == "lite":
            extra_keys = set(payload.keys()) - LITE_ALLOWED_TOP_KEYS
            if extra_keys:
                raise ExaValidationError(
                    f"Exa type='lite' rejects non-allowlisted params (would 400): {sorted(extra_keys)}"
                )
            if isinstance(contents, dict):
                bad_c = set(contents.keys()) - LITE_ALLOWED_CONTENTS_KEYS
                if bad_c:
                    raise ExaValidationError(
                        f"Exa type='lite' contents rejects params (would 400): {sorted(bad_c)}"
                    )
    elif endpoint == "/contents":
        for bad in BANNED_TOP_KEYS_CONTENTS:
            if bad in payload:
                raise ExaValidationError(f"Deprecated param '{bad}' on /contents; use maxAgeHours.")
        extras = payload.get("extras")
        if isinstance(extras, dict) and "codeBlocks" in extras:
            raise ExaValidationError("Deprecated param 'extras.codeBlocks' is banned.")
        views = [k for k in ("highlights", "text", "summary") if k in payload and payload[k]]
        if len(views) > 1:
            raise ExaValidationError(
                f"Double-billing guardrail: /contents should request strictly 1 view by default (got {views})."
            )
    else:
        raise ExaValidationError(f"Unknown Exa endpoint: {endpoint}")


def build_search_payload(
    query: str,
    *,
    mode: str = "lite",
    num_results: int = 8,
    include_domains: list[str] | None = None,
    exclude_domains: list[str] | None = None,
    after: str | None = None,
    highlights_chars: int = 600,
    objective: str | None = None,
    schema: dict[str, Any] | None = None,
    category: str | None = None,
    max_age_hours: int | None = None,
) -> dict[str, Any]:
    """Construct a verified 2026 Exa /search payload."""
    if mode not in ("lite", "auto", "deep"):
        raise ExaValidationError(f"Invalid search mode {mode!r}; expected lite|auto|deep.")
    if num_results < 1 or num_results > 50:
        raise ExaValidationError("num_results must be between 1 and 50.")

    if mode == "lite":
        if schema is not None:
            raise ExaValidationError("outputSchema (--schema) is not supported on --mode lite; use --mode deep.")
        if objective:
            raise ExaValidationError("objective (--objective) is not supported on --mode lite; use --mode auto or --mode deep.")
        if category:
            raise ExaValidationError("category is not supported on --mode lite; use --mode auto.")

    payload: dict[str, Any] = {
        "query": query.strip(),
        "type": mode,
        "numResults": int(num_results),
        "contents": {
            "highlights": {
                "maxCharacters": max(100, int(highlights_chars)),
            }
        },
    }

    if include_domains:
        cleaned = [d.strip() for d in include_domains if d.strip()]
        if cleaned:
            payload["includeDomains"] = cleaned
    if exclude_domains:
        cleaned = [d.strip() for d in exclude_domains if d.strip()]
        if cleaned:
            payload["excludeDomains"] = cleaned
    if after:
        # Normalize YYYY-MM-DD to ISO-8601 UTC timestamp expected by Exa
        date_str = after.strip()
        if len(date_str) == 10 and date_str[4] == "-" and date_str[7] == "-":
            date_str = f"{date_str}T00:00:00.000Z"
        payload["startPublishedDate"] = date_str

    if mode in ("auto", "deep"):
        if objective:
            payload["objective"] = objective.strip()
        if category:
            cat_l = category.strip().lower()
            if cat_l in BANNED_CATEGORIES or cat_l not in ALLOWED_CATEGORIES:
                raise ExaValidationError(
                    f"Unsupported Exa category {category!r}; allowed: {sorted(ALLOWED_CATEGORIES)}"
                )
            payload["category"] = cat_l
        if max_age_hours is not None:
            payload["contents"]["maxAgeHours"] = int(max_age_hours)

    if mode == "deep" and schema is not None:
        payload["outputSchema"] = schema

    validate_no_deprecated_params("/search", payload)
    return payload


def build_contents_payload(
    urls: list[str],
    *,
    subpages: int | None = None,
    subpage_target: list[str] | None = None,
    highlights_query: str | None = None,
    highlights_chars: int = 2000,
    schema: dict[str, Any] | None = None,
    max_age_hours: int | None = 24,
    text_max_chars: int | None = None,
) -> dict[str, Any]:
    """Construct a verified 2026 Exa /contents payload (top-level params, strictly 1 view)."""
    cleaned_urls = [u.strip() for u in urls if u.strip()]
    if not cleaned_urls:
        raise ExaValidationError("At least one URL is required for /contents.")
    if len(cleaned_urls) > 100:
        raise ExaValidationError("Exa /contents accepts at most 100 URLs per request.")

    payload: dict[str, Any] = {"urls": cleaned_urls}

    # Strictly 1 view to prevent $0.002/page double-billing:
    # priority: schema -> summary; text_max_chars -> text; default -> highlights
    if schema is not None:
        payload["summary"] = {"schema": schema}
    elif text_max_chars is not None:
        payload["text"] = {"maxCharacters": max(200, int(text_max_chars))}
    else:
        hl: dict[str, Any] = {"maxCharacters": max(200, int(highlights_chars))}
        if highlights_query:
            hl["query"] = highlights_query.strip()
        payload["highlights"] = hl

    if subpages is not None and subpages > 0:
        payload["subpages"] = int(subpages)
        if subpage_target:
            targets = [t.strip() for t in subpage_target if t.strip()]
            if targets:
                payload["subpageTarget"] = targets

    if max_age_hours is not None:
        payload["maxAgeHours"] = int(max_age_hours)

    validate_no_deprecated_params("/contents", payload)
    return payload


def estimate_search_cost_usd(mode: str, num_results: int) -> float:
    base = {"lite": 0.005, "auto": 0.009, "deep": 0.015}.get(mode, 0.010)
    extra = max(0, int(num_results) - 10) * 0.001
    return round(base + extra, 6)


def estimate_contents_cost_usd(num_urls: int, subpages: int = 0) -> float:
    pages = max(1, int(num_urls)) * (1 + max(0, int(subpages)))
    return round(pages * 0.001, 6)


def _extract_cost_dollars(data: dict[str, Any], fallback_estimate: float) -> float:
    cost_obj = data.get("costDollars")
    if isinstance(cost_obj, dict) and "total" in cost_obj:
        try:
            return max(0.0, float(cost_obj["total"]))
        except (TypeError, ValueError):
            pass
    return fallback_estimate


def _post_exa_json(
    endpoint: str,
    payload: dict[str, Any],
    *,
    estimate_usd: float,
    ledger: BudgetLedger,
    egress: str = "auto",
    timeout: float = 35.0,
    key_path: Path | None = None,
) -> tuple[dict[str, Any], float, list[str], str]:
    """Perform authenticated Exa POST with atomic budget pre-reserve & reconcile."""
    validate_no_deprecated_params(endpoint, payload)
    api_key, key_warnings = read_exa_api_key(key_path)
    if not api_key:
        raise ExaNotConfiguredError(
            "Exa API key is not configured (missing or empty ~/.secrets/exa_api_key)."
        )

    reservation = ledger.reserve(estimate_usd, engine=f"exa{endpoint}")
    warnings = list(key_warnings)
    if reservation.warning:
        warnings.append(reservation.warning)

    url = EXA_BASE_URL + endpoint
    headers = {
        "x-api-key": api_key,
        "Content-Type": "application/json",
        "Accept": "application/json",
    }

    try:
        resp, route = request_with_fallback(
            "POST",
            url,
            egress=egress,
            timeout=timeout,
            headers=headers,
            json_body=payload,
        )
    except (httpx.ConnectError, httpx.ProxyError) as exc:
        # Failed before request reached Exa -> safe to release reservation
        ledger.release(reservation.reservation_id)
        kind, msg = classify_tls_error(exc)
        raise ExaRequestError(f"Exa connection failed ({kind}): {scrub_secret(msg, api_key)}") from exc
    except (httpx.TimeoutException, httpx.ReadError, httpx.RemoteProtocolError, httpx.HTTPError) as exc:
        # Request may have been billed by Exa -> keep reservation as 'uncertain', NO blind retry!
        ledger.mark_uncertain(reservation.reservation_id)
        raise ExaRequestError(
            f"Exa request timed out or interrupted (reservation kept as uncertain, no blind retry): "
            f"{scrub_secret(str(exc), api_key)}"
        ) from exc

    if resp.status_code >= 400:
        # 4xx errors are rejected prior to billing; 5xx may be uncertain
        if 400 <= resp.status_code < 500:
            ledger.release(reservation.reservation_id)
        else:
            ledger.mark_uncertain(reservation.reservation_id)
        body_snippet = scrub_secret(resp.text[:400], api_key)
        raise ExaRequestError(f"Exa {endpoint} HTTP {resp.status_code}: {body_snippet}")

    try:
        data = resp.json()
    except ValueError as exc:
        ledger.mark_uncertain(reservation.reservation_id)
        raise ExaRequestError("Exa returned non-JSON response") from exc

    actual_usd = _extract_cost_dollars(data, estimate_usd)
    settled_usd = ledger.settle(reservation.reservation_id, actual_usd)
    return data, settled_usd, warnings, route.mode


def _format_search_results(data: dict[str, Any], mode: str) -> tuple[str, list[dict[str, Any]], Any]:
    lines: list[str] = []
    citations: list[dict[str, Any]] = []
    structured: Any = None

    output_obj = data.get("output")
    if isinstance(output_obj, dict):
        structured = {
            "content": output_obj.get("content"),
            "grounding": output_obj.get("grounding"),
        }
        out_content = output_obj.get("content")
        if isinstance(out_content, str):
            lines.append("## Deep Output")
            lines.append(out_content)
            lines.append("")
        elif out_content is not None:
            lines.append("## Deep Structured Output")
            lines.append(json.dumps(out_content, ensure_ascii=False, indent=2))
            lines.append("")
        grounding = output_obj.get("grounding")
        if isinstance(grounding, list):
            for g in grounding:
                if isinstance(g, dict):
                    for c in g.get("citations") or []:
                        if isinstance(c, dict) and c.get("url"):
                            citations.append(
                                {
                                    "url": c.get("url"),
                                    "title": c.get("title") or "",
                                    "field": g.get("field"),
                                    "confidence": g.get("confidence"),
                                }
                            )

    results = data.get("results") or []
    for idx, item in enumerate(results, 1):
        if not isinstance(item, dict):
            continue
        title = (item.get("title") or "(untitled)").strip()
        url = (item.get("url") or "").strip()
        pub = (item.get("publishedDate") or "")[:10]
        author = (item.get("author") or "").strip()
        citations.append(
            {
                "url": url,
                "title": title,
                "published_date": pub or None,
                "author": author or None,
            }
        )
        header = f"[{idx}] {title}"
        if pub:
            header += f" ({pub})"
        lines.append(header)
        if url:
            lines.append(f"URL: {url}")
        highlights = item.get("highlights")
        if isinstance(highlights, list) and highlights:
            for h in highlights:
                cleaned = " ".join(str(h).split())
                if cleaned:
                    lines.append(f"  > {cleaned}")
        elif isinstance(item.get("text"), str) and item["text"].strip():
            lines.append(f"  > {' '.join(item['text'].split())[:600]}")
        elif isinstance(item.get("summary"), str) and item["summary"].strip():
            lines.append(f"  > {' '.join(item['summary'].split())[:600]}")
        lines.append("")

    return "\n".join(lines).strip(), citations, structured


def _format_contents_results(data: dict[str, Any]) -> tuple[str, list[dict[str, Any]], Any]:
    lines: list[str] = []
    citations: list[dict[str, Any]] = []
    summaries: list[dict[str, Any]] = []

    def _emit_page(page: dict[str, Any], prefix: str = "") -> None:
        title = (page.get("title") or page.get("url") or "(untitled)").strip()
        url = (page.get("url") or "").strip()
        citations.append({"url": url, "title": title})
        lines.append(f"### {prefix}{title}")
        if url:
            lines.append(f"URL: {url}")
        if isinstance(page.get("highlights"), list) and page["highlights"]:
            for h in page["highlights"]:
                lines.append(str(h).strip())
        elif isinstance(page.get("text"), str) and page["text"].strip():
            lines.append(page["text"].strip())
        if page.get("summary") is not None:
            raw_sum = page["summary"]
            if isinstance(raw_sum, str):
                try:
                    parsed = json.loads(raw_sum)
                except ValueError:
                    parsed = raw_sum
            else:
                parsed = raw_sum
            summaries.append({"url": url, "summary": parsed})
            lines.append(
                json.dumps(parsed, ensure_ascii=False, indent=2)
                if not isinstance(parsed, str)
                else parsed
            )
        lines.append("")
        subpages = page.get("subpages")
        if isinstance(subpages, list):
            for sp in subpages:
                if isinstance(sp, dict):
                    _emit_page(sp, prefix="[subpage] ")

    for item in data.get("results") or []:
        if isinstance(item, dict):
            _emit_page(item)

    return "\n".join(lines).strip(), citations, (summaries or None)


def run_exa_search(
    query: str,
    *,
    mode: str = "lite",
    include_domains: list[str] | None = None,
    exclude_domains: list[str] | None = None,
    after: str | None = None,
    num_results: int = 8,
    highlights_chars: int = 600,
    objective: str | None = None,
    schema: dict[str, Any] | None = None,
    category: str | None = None,
    max_chars: int = 12000,
    egress: str = "auto",
    ctx: WorkContext,
    bundle_id: str | None = None,
    config: ScoutConfig | None = None,
    cache: CacheStore | None = None,
    ledger: BudgetLedger | None = None,
    metrics: MetricsStore | None = None,
) -> ScoutResult:
    t0 = time.monotonic()
    cfg = config or load_config()
    cleaned_query, fixed_typo = enforce_query(query, ctx)
    if objective:
        objective, _ = enforce_query(objective, ctx)

    # Validate include_domains against work privacy too
    if ctx.is_work and include_domains:
        for dom in include_domains:
            enforce_url(f"https://{dom}", ctx)

    payload = build_search_payload(
        cleaned_query,
        mode=mode,
        num_results=num_results,
        include_domains=include_domains,
        exclude_domains=exclude_domains,
        after=after,
        highlights_chars=highlights_chars,
        objective=objective,
        schema=schema,
        category=category,
    )

    store = cache or CacheStore.for_profile(is_work=ctx.is_work, repo_id=ctx.repo_id)
    metrics_store = metrics or MetricsStore()
    cache_key = store.make_key("exa_search", payload)
    canonical = f"scout://exa/search/{mode}?q={cleaned_query}"

    warnings: list[str] = []
    if fixed_typo:
        warnings.append(f"Auto-fixed site.domain typo -> {cleaned_query!r}")

    cached = store.get(cache_key)
    if cached is not None:
        res = ScoutResult(
            source=cached["source"],
            canonical_url=cached["canonical_url"],
            fetched_at=cached["fetched_at"],
            content=cached["content"],
            citations=cached["citations"],
            completeness=cached["completeness"],
            cache_hit=True,
            cost_usd=0.0,
            profile=ctx.profile,
            bundle_id=bundle_id,
            warnings=warnings,
            meta=cached["meta"],
            structured=cached["structured"],
        )
        res = store.paginate_and_cache(cache_key, res, max_chars=max_chars, store_in_cache=False)
        if bundle_id:
            append_bundle_record(bundle_id, res, cache_key=cache_key, is_work=ctx.is_work)
        metrics_store.record(
            command="search",
            engine=f"exa_{mode}",
            profile=ctx.profile,
            cache_hit=True,
            status="ok",
            cost_usd=0.0,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return res

    budget = ledger or BudgetLedger(config=cfg)
    with store.single_flight(cache_key) as acquired:
        if not acquired:
            cached = store.get(cache_key)
            if cached is not None:
                res = ScoutResult(
                    source=cached["source"],
                    canonical_url=cached["canonical_url"],
                    fetched_at=cached["fetched_at"],
                    content=cached["content"],
                    citations=cached["citations"],
                    completeness=cached["completeness"],
                    cache_hit=True,
                    cost_usd=0.0,
                    profile=ctx.profile,
                    bundle_id=bundle_id,
                    warnings=warnings,
                    meta=cached["meta"],
                    structured=cached["structured"],
                )
                res = store.paginate_and_cache(cache_key, res, max_chars=max_chars, store_in_cache=False)
                if bundle_id:
                    append_bundle_record(bundle_id, res, cache_key=cache_key, is_work=ctx.is_work)
                return res

        est = estimate_search_cost_usd(mode, num_results)
        data, actual_cost, req_warnings, egress_used = _post_exa_json(
            "/search",
            payload,
            estimate_usd=est,
            ledger=budget,
            egress=egress,
            timeout=60.0 if mode == "deep" else 30.0,
        )
        warnings.extend(req_warnings)
        content_text, citations, structured = _format_search_results(data, mode)
        completeness = "complete" if (content_text or structured) else "unavailable"
        result = ScoutResult(
            source=f"exa_search_{mode}",
            canonical_url=canonical,
            fetched_at=utc_now_iso(),
            content=content_text,
            citations=citations,
            completeness=completeness,
            cache_hit=False,
            cost_usd=actual_cost,
            profile=ctx.profile,
            egress=egress_used,
            bundle_id=bundle_id,
            warnings=warnings,
            meta={
                "mode": mode,
                "result_count": len(data.get("results") or []),
                "costDollars": data.get("costDollars"),
                "requestId": data.get("requestId"),
            },
            structured=structured,
        )
        result = store.paginate_and_cache(
            cache_key,
            result,
            max_chars=max_chars,
            ttl_seconds=cfg.search_ttl_seconds,
            store_in_cache=True,
        )
        if bundle_id:
            append_bundle_record(bundle_id, result, cache_key=cache_key, is_work=ctx.is_work)
        metrics_store.record(
            command="search",
            engine=f"exa_{mode}",
            profile=ctx.profile,
            cache_hit=False,
            status=completeness,
            cost_usd=actual_cost,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return result


def run_exa_contents(
    urls: list[str],
    *,
    subpages: int | None = None,
    subpage_target: list[str] | None = None,
    highlights_query: str | None = None,
    highlights_chars: int = 2000,
    schema: dict[str, Any] | None = None,
    max_age_hours: int | None = 24,
    text_max_chars: int | None = None,
    max_chars: int = 12000,
    egress: str = "auto",
    ctx: WorkContext,
    bundle_id: str | None = None,
    config: ScoutConfig | None = None,
    cache: CacheStore | None = None,
    ledger: BudgetLedger | None = None,
    metrics: MetricsStore | None = None,
) -> ScoutResult:
    t0 = time.monotonic()
    cfg = config or load_config()
    canon_urls = [canonicalize_url(u) for u in urls if u.strip()]
    for u in canon_urls:
        enforce_url(u, ctx)
    if highlights_query:
        highlights_query, _ = enforce_query(highlights_query, ctx)

    payload = build_contents_payload(
        canon_urls,
        subpages=subpages,
        subpage_target=subpage_target,
        highlights_query=highlights_query,
        highlights_chars=highlights_chars,
        schema=schema,
        max_age_hours=max_age_hours,
        text_max_chars=text_max_chars,
    )

    store = cache or CacheStore.for_profile(is_work=ctx.is_work, repo_id=ctx.repo_id)
    metrics_store = metrics or MetricsStore()
    cache_key = store.make_key("exa_contents", payload)
    canonical = canon_urls[0] if len(canon_urls) == 1 else f"scout://exa/contents?n={len(canon_urls)}"

    cached = store.get(cache_key)
    if cached is not None:
        res = ScoutResult(
            source=cached["source"],
            canonical_url=cached["canonical_url"],
            fetched_at=cached["fetched_at"],
            content=cached["content"],
            citations=cached["citations"],
            completeness=cached["completeness"],
            cache_hit=True,
            cost_usd=0.0,
            profile=ctx.profile,
            bundle_id=bundle_id,
            meta=cached["meta"],
            structured=cached["structured"],
        )
        res = store.paginate_and_cache(cache_key, res, max_chars=max_chars, store_in_cache=False)
        if bundle_id:
            append_bundle_record(bundle_id, res, cache_key=cache_key, is_work=ctx.is_work)
        metrics_store.record(
            command="contents",
            engine="exa_contents",
            profile=ctx.profile,
            cache_hit=True,
            status="ok",
            cost_usd=0.0,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return res

    budget = ledger or BudgetLedger(config=cfg)
    with store.single_flight(cache_key) as acquired:
        if not acquired:
            cached = store.get(cache_key)
            if cached is not None:
                res = ScoutResult(
                    source=cached["source"],
                    canonical_url=cached["canonical_url"],
                    fetched_at=cached["fetched_at"],
                    content=cached["content"],
                    citations=cached["citations"],
                    completeness=cached["completeness"],
                    cache_hit=True,
                    cost_usd=0.0,
                    profile=ctx.profile,
                    bundle_id=bundle_id,
                    meta=cached["meta"],
                    structured=cached["structured"],
                )
                res = store.paginate_and_cache(cache_key, res, max_chars=max_chars, store_in_cache=False)
                if bundle_id:
                    append_bundle_record(bundle_id, res, cache_key=cache_key, is_work=ctx.is_work)
                return res

        est = estimate_contents_cost_usd(len(canon_urls), subpages or 0)
        data, actual_cost, req_warnings, egress_used = _post_exa_json(
            "/contents",
            payload,
            estimate_usd=est,
            ledger=budget,
            egress=egress,
            timeout=45.0,
        )
        content_text, citations, structured = _format_contents_results(data)
        completeness = "complete" if content_text else "unavailable"
        result = ScoutResult(
            source="exa_contents",
            canonical_url=canonical,
            fetched_at=utc_now_iso(),
            content=content_text,
            citations=citations,
            completeness=completeness,
            cache_hit=False,
            cost_usd=actual_cost,
            profile=ctx.profile,
            egress=egress_used,
            bundle_id=bundle_id,
            warnings=req_warnings,
            meta={
                "urls_requested": len(canon_urls),
                "subpages": subpages or 0,
                "costDollars": data.get("costDollars"),
                "requestId": data.get("requestId"),
            },
            structured=structured,
        )
        result = store.paginate_and_cache(
            cache_key,
            result,
            max_chars=max_chars,
            ttl_seconds=cfg.cache_ttl_seconds,
            store_in_cache=True,
        )
        if bundle_id:
            append_bundle_record(bundle_id, result, cache_key=cache_key, is_work=ctx.is_work)
        metrics_store.record(
            command="contents",
            engine="exa_contents",
            profile=ctx.profile,
            cache_hit=False,
            status=completeness,
            cost_usd=actual_cost,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return result
