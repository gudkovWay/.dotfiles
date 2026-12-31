---
name: ru-market-scout
description: Use when the owner asks to find, compare, or verify prices, sellers, stock, or official MSRP of a product across Russian marketplaces (Avito, Ozon, Wildberries, Yandex Market, DNS, M.Video, independent RU stores) and global official sites. Produces a plain-URL tri-currency (BYN / RUB / USD) buyer brief via `ru-market`.
---

# RU Market Scout Pipeline (`ru-market` v1.0)

Follow this exact evidence-backed pipeline whenever comparing a product on the Russian market. Never invent prices, URLs, seller names, or currency conversions.

## 1. Check Dual Egress & Live FX
1. Run `ru-market doctor` (checks both `ru_direct` for `.ru` marketplaces and `global` for manufacturer sites) and `ru-market fx` (caches live CBR `USD / BYN / EUR` rates).
2. Configure clean Russian exit via host split-tunneling (`*.ru` direct) or `~/.config/ru-market/config.json` (`ru_proxy` / `global_proxy` / `city`). Never bypass CAPTCHAs or anti-bot challenges; when a platform returns `gated`, surface its canonical URL and combine with `web_search`.

## 2. Official MSRP & Russia Shipping (`global` egress)
1. Identify the exact **brand, model, generation, and variants** (e.g. `Even Realities G2A / G2B`).
2. Run `ru-market msrp <official_url> --variant <variant>` (or verify via `web_search` + `read`) to record official MSRP (USD/EUR), real hardware specs, authorized resellers, and whether direct shipping to Russia is confirmed.

## 3. Search, Filter & Verify Live Listings (`ru_direct` egress)
1. Run `ru-market search "<query>" --city moskva --max-rub <budget> --verify 8 --official-url <url> --json`.
   - Automatically filters accessories/cases/cables/placeholders (`normalize.py`), deduplicates by canonical `item_id` while preserving multiple listings per seller, and records price history snapshots in SQLite (`~/.local/share/ru-market/market.db`).
   - Any platform that gates automated HTTP returns `status: "gated"` + targeted `web_search_hints` so you can supplement with `web_search`.
2. Verify every candidate listing URL (`ru-market verify <url1> <url2> ...` or `read`) before presenting it:
   - Drop `closed` / `404` / removed ads.
   - Move `reserved` ads («Товар зарезервирован») into `status: "reserved"` with an explicit anti-prepayment warning.
   - Separate promo/card price from regular price (`по акции; обычно X ₽`).
   - Place standalone `.ru` webshops in `channel: "independent_store"`, cross-check against official resellers and Avito/marketplace sellers (e.g. `evenrealities.com.ru` ↔ `CAPSLOCKS`), and advise marketplace escrow / payment on receipt when reseller status is unverified.

## 4. Render Deterministically & Optional Watch / Artifact
- Render the final buyer brief strictly via `ru-market brief - --max-rub <budget> --enrich` (or MCP `ru_market_format_brief`):
  - **Zero hidden Markdown links** (`[text](url)`): every direct URL appears on its own line.
  - **Tri-currency on every offer:** `BYN / RUB / USD` computed from live CBR rates.
  - **Separate listings per seller** (`<Seller> — все N объявлений отдельно`).
  - **Buckets:** Available within budget → Multi-listing sellers → Independent RU stores → Over budget → Reserved → Official MSRP.
- Optional price-drop watch: `ru-market watch add "<query>" --max-rub <target>` emits a ready-to-run `tern.carly.schedule` Luau snippet.
- Optional Tern Living Artifact: pass `--publish-artifact` (or MCP `ru_market_publish_artifact`) to upsert a `living-artifact@1` comparison view into `tern-obj`.
