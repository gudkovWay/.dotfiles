"""`scout research`: multi-angle cached research orchestrator (auto | deep + evidence bundle)."""

from __future__ import annotations

import time
from typing import Any

from web_scout.bundles import append_bundle_record
from web_scout.config import ScoutConfig, load_config
from web_scout.exa import run_exa_search
from web_scout.models import ScoutResult, utc_now_iso
from web_scout.privacy import WorkContext, enforce_query
from web_scout.store import BudgetLedger, CacheStore, MetricsStore


def run_research(
    topic: str,
    *,
    mode: str = "auto",
    include_domains: list[str] | None = None,
    exclude_domains: list[str] | None = None,
    after: str | None = None,
    schema: dict[str, Any] | None = None,
    max_chars: int = 12000,
    egress: str = "auto",
    ctx: WorkContext,
    bundle_id: str | None = None,
    config: ScoutConfig | None = None,
    cache: CacheStore | None = None,
    ledger: BudgetLedger | None = None,
    metrics: MetricsStore | None = None,
) -> ScoutResult:
    if mode not in ("auto", "deep"):
        raise ValueError(f"Unsupported research mode {mode!r}; expected auto|deep.")
    t0 = time.monotonic()
    cfg = config or load_config()
    cleaned_topic, fixed_typo = enforce_query(topic, ctx)
    store = cache or CacheStore.for_profile(is_work=ctx.is_work, repo_id=ctx.repo_id)
    budget = ledger or BudgetLedger(config=cfg)
    metrics_store = metrics or MetricsStore()
    canonical = f"scout://research/{mode}?topic={cleaned_topic}"

    warnings: list[str] = []
    if fixed_typo:
        warnings.append(f"Auto-fixed site.domain typo -> {cleaned_topic!r}")

    if mode == "deep":
        deep_res = run_exa_search(
            cleaned_topic,
            mode="deep",
            include_domains=include_domains,
            exclude_domains=exclude_domains,
            after=after,
            num_results=8,
            highlights_chars=700,
            objective=f"Synthesize primary-source evidence, trade-offs, and citations for: {cleaned_topic}",
            schema=schema,
            max_chars=max_chars,
            egress=egress,
            ctx=ctx,
            bundle_id=bundle_id,
            config=cfg,
            cache=store,
            ledger=budget,
            metrics=metrics_store,
        )
        deep_res.source = "research_deep"
        deep_res.canonical_url = canonical
        deep_res.warnings = warnings + deep_res.warnings
        return deep_res

    # mode == "auto": 2-angle cached triangulation (primary specs/docs + independent critique/benchmarks)
    primary = run_exa_search(
        cleaned_topic,
        mode="auto",
        include_domains=include_domains,
        exclude_domains=exclude_domains,
        after=after,
        num_results=6,
        highlights_chars=600,
        objective=f"Find primary official documentation, specifications, and authoritative repos for: {cleaned_topic}",
        max_chars=max_chars,
        egress=egress,
        ctx=ctx,
        config=cfg,
        cache=store,
        ledger=budget,
        metrics=metrics_store,
    )
    critique = run_exa_search(
        f"{cleaned_topic} benchmark OR limitations OR comparison OR postmortem",
        mode="lite",
        include_domains=include_domains,
        exclude_domains=exclude_domains,
        after=after,
        num_results=5,
        highlights_chars=500,
        max_chars=max_chars,
        egress=egress,
        ctx=ctx,
        config=cfg,
        cache=store,
        ledger=budget,
        metrics=metrics_store,
    )

    seen_urls: set[str] = set()
    merged_citations: list[dict[str, Any]] = []
    for c in primary.citations + critique.citations:
        u = c.get("url") or ""
        if u and u not in seen_urls:
            seen_urls.add(u)
            merged_citations.append(c)

    combined_content = (
        f"# Research Brief: {cleaned_topic}\n\n"
        f"## Angle 1: Primary Sources & Specs ({primary.source}, cache_hit={primary.cache_hit})\n"
        f"{primary.content}\n\n"
        f"## Angle 2: Benchmarks, Trade-offs & Critique ({critique.source}, cache_hit={critique.cache_hit})\n"
        f"{critique.content}"
    ).strip()

    total_cost = round(primary.cost_usd + critique.cost_usd, 6)
    cache_key = store.make_key("research_auto", {"topic": cleaned_topic, "inc": include_domains, "exc": exclude_domains, "after": after})
    res = ScoutResult(
        source="research_auto",
        canonical_url=canonical,
        fetched_at=utc_now_iso(),
        content=combined_content,
        citations=merged_citations,
        completeness="complete" if combined_content else "unavailable",
        cache_hit=primary.cache_hit and critique.cache_hit,
        cost_usd=total_cost,
        profile=ctx.profile,
        egress=primary.egress or critique.egress,
        bundle_id=bundle_id,
        warnings=warnings + primary.warnings + critique.warnings,
        meta={
            "angles": 2,
            "unique_citations": len(merged_citations),
            "primary_cache_hit": primary.cache_hit,
            "critique_cache_hit": critique.cache_hit,
        },
    )
    res = store.paginate_and_cache(
        cache_key,
        res,
        max_chars=max_chars,
        ttl_seconds=cfg.search_ttl_seconds,
        store_in_cache=True,
    )
    if bundle_id:
        append_bundle_record(bundle_id, res, cache_key=cache_key, is_work=ctx.is_work)
    metrics_store.record(
        command="research",
        engine="research_auto",
        profile=ctx.profile,
        cache_hit=res.cache_hit,
        status=res.completeness,
        cost_usd=total_cost,
        latency_ms=int((time.monotonic() - t0) * 1000),
    )
    return res
