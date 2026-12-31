# Exa 2026 Playbook (via `scout` CLI)

`~/.secrets/exa_api_key` is read **only** by `scout` (`0600`). Never pass it to OMP `web/exa` or `process.env` — all paid traffic must flow through `scout`'s shared SQLite WAL cache, single-flight lock, and micro-USD budget ledger.

## Search Modes & Pricing (`scout search`)

| Mode | Cost | When to Use | Command Pattern |
| --- | --- | --- | --- |
| `--mode lite` | `$0.004` | **Default.** Index-only semantic lookup: official docs, libraries, GitHub repos, narrowing target URLs (strict param allowlist, zero 400s) | `scout search "<q>" --mode lite --num 6 --highlights-chars 600 --json` |
| `--mode auto` | `$0.007` | Hybrid index + live fallback: recent releases, breaking news, X claim verification (`scout fetch --verify`) | `scout search "<q>" --mode auto --after 2026-01-01 --exclude medium.com,dev.to --json` |
| `--mode deep` | `$0.012` | Multi-step grounded synthesis with structured JSON (`outputSchema` + `output.grounding`) | `scout search "<q>" --mode deep --schema schema.json --bundle <id> --json` |

### High-Signal Filters & Recipes

- `--highlights-chars 600` (**Dynamic Highlights**, GA): default view — 5×–16× fewer tokens and ~10× higher relevance on long specs/docs than raw full-page dumps.
- `--domains` / `--exclude`: support subpaths (`example.com/docs`) and wildcards (`*.example.com`). Cut SEO farms (`medium.com,dev.to`) or exclude a vendor's own site when auditing independent critique.
- `--after YYYY-MM-DD`: filters out stale 2021–2023 tutorials on fast-moving stacks.
- `--objective "<goal>"`: steers semantic ranking when discovering libraries by *behavior* instead of a known name.
- **Alternative/competitor discovery:**
  ```bash
  scout search "<problem statement>" --mode lite --domains github.com --after 2025-01-01 --num 8 --highlights-chars 600 --json
  ```
- **Claim verification from an X post or vendor claim:**
  ```bash
  scout fetch <x-url> --verify --bundle <id> --json
  # runs Exa auto with excludeDomains: ["x.com", "twitter.com"] to locate primary repos, papers, or benchmarks
  ```

## 2-Step Doc Harvesting (`~$0.012` vs 15–25 Manual Fetches)

1. **Discover canonical doc root (`$0.004`):**
   ```bash
   scout search "<library> API configuration changelog" --mode lite --num 5 --highlights-chars 600 --json
   ```
2. **Harvest targeted subpages (`~$0.008`):**
   ```bash
   scout contents <canonical-docs-url> \
     --subpages 8 \
     --subpage-target docs,api,changelog,pricing \
     --highlights "<specific question>" \
     --max-age-hours 24 \
     --bundle <id> --json
   ```
   - `scout contents` also parses PDFs natively up to 50 pages and accepts `--schema <json>` for structured extraction on **2–5 shortlisted URLs**.

## Strictly Banned / Deprecated Exa Parameters

Never send or construct payloads with any of these (rejected/prevented by `scout`):
- `category: "tweet"` — HTTP 400.
- `category: "github"` and `category: "pdf"` — deprecated; put intent in query + `--domains github.com` or `.pdf`.
- `/research/*` endpoints — HTTP 410 Gone (use `scout search --mode deep` / `scout research`).
- `/findSimilar` — legacy endpoint.
- `subpages` on `/search` — moved exclusively to `/contents` (`scout contents --subpages`).
- `extras.codeBlocks` — deprecated.
- `livecrawl` — replaced by `maxAgeHours` (`--max-age-hours`) on `/contents`.

## 3 Billing Guardrails & Local Budget Cap

Exa's server-side spend limit can lag up to 1 hour, so `scout` enforces a local fail-closed SQLite ledger (`BEGIN IMMEDIATE` micro-USD pre-reservation → post-response `costDollars.total` reconciliation; uncertain timeouts keep the reservation without blind retry; corrupted ledger fails closed).

1. **Request strictly 1 view on `/contents`:** Exa bills `$0.001` per URL *per view* (`text` + `highlights` on 1 URL = `$0.002`). Keep `highlights` as the single default view.
2. **Never attach `summary` to 10 `/search` results:** adds `+$0.010` (>2× `auto` cost). Reserve `--schema` / `summary` strictly for `scout contents` on 2–5 shortlisted URLs or `--mode deep`.
3. **Keep `--num <= 10` (5–8 typical):** `numResults > 10` adds `+$0.001` per extra result.

### Budget & Work-Profile Controls

- Inspect spend & cap: `scout budget --json` (warns at 80% of monthly cap; default `$10/mo`).
- Raise or adjust cap when authorized by owner: `scout budget --set-cap <usd>` (or `SCOUT_MONTHLY_CAP_USD`).
- In work repos (`--profile work`): only sanitized generic OSS/CVE/API queries are allowed; `scout contents` is hard-blocked on internal/private URLs.
- Keep `$0` routes first (`fxtwitter`, `gh api`, OSV, `pdftotext`, `trafilatura`, SQLite cache) so Exa covers only the 30–50% where semantic discovery or subpage extraction genuinely wins.
