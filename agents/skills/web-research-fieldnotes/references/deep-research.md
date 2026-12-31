# Cached Deep Research Protocol (Neon ↔ Astra & `/swarm`)

Eliminates redundant web searches and duplicate URL fetches across multi-turn investigations, `/swarm` workers, and `peer ask` Astra↔Neon sessions.

## 7-Step Protocol

1. **Brief & Bundle Slug**
   - Lock the concrete questions, date cutoff, profile (`default` vs `work`), and a descriptive `--bundle <id>` slug (e.g., `2026-12-31-exa-pricing`).
   - Check existing local coverage first (`scout bundle list --json`) before issuing fresh paid queries.

2. **Multi-Angle `scout search` + Native Triangulation**
   - Run 2–4 targeted discovery angles with `--bundle <id>`:
     - Primary docs/specs: `scout search "<topic> docs spec" --mode lite --num 6 --bundle <id> --json`
     - Fresh state/releases: `scout search "<topic>" --mode auto --after <YYYY-MM-DD> --exclude medium.com,dev.to --bundle <id> --json`
     - Independent critique: `scout search "<topic> issues limitations postmortem" --mode lite --exclude <vendor-domain> --bundle <id> --json`
   - Pair with `$0` native `search_web` (AGY) / `web_search` (OMP) for broad Google recall and Cyrillic/RuNet discovery (strictly sanitized in work repos).

3. **Shared SQLite WAL Dedup**
   - Every `scout` call writes through `~/.cache/scout/cache.sqlite` (personal, `0600`) or `~/.cache/scout/work/<repo-id>.sqlite` (work, isolated, `0600`) with single-flight locking.
   - Repeated URLs or identical queries across Neon, Astra, and swarm workers resolve from SQLite at `0ms` and `$0`.

4. **Parallel Primary-Source Fetch**
   - Fetch top primary URLs in parallel, tagging every call with `--bundle <id>`:
     - `scout fetch <url> --bundle <id> --json` (articles, X threads, PDFs, docs)
     - `scout repo <owner/repo> --bundle <id> --json` (`$0` GitHub skeleton)
     - `scout cve <id> --json` (`$0` OSV + GHSA)
     - `scout contents <docs-url> --subpages 8 --subpage-target docs,api,changelog,pricing --bundle <id> --json`
   - For long documents (`truncated: true`), page locally via `scout fetch <url> --cursor <next_cursor> --json` (`0ms`, `$0`) instead of re-fetching.

5. **Evidence Bundles & Tool-Result Clearing**
   - `scout` appends structured records to `~/.cache/scout/bundles/<id>.jsonl` (or `work/bundles/<id>.jsonl`, mode `0600`):
     `{url, canonical_url, fetched_at, sha256, source, completeness, excerpt, cache_key, cost_usd}`.
   - Distill verified facts and citations into your working synthesis, then clear bulky raw tool outputs from active context — reload any record deterministically via `scout bundle show <id> --json`.

6. **Contradiction & Adversarial Check**
   - Cross-check vendor claims against primary code/changelogs and independent sources (GitHub issues, benchmarks, postmortems).
   - Tag every conclusion with its confidence tier (`primary` / `strong secondary` / `allegation`); surface conflicts explicitly rather than averaging them away.

7. **Canonical URL Liveness & Coverage Audit**
   - Verify every cited link is a canonical URL (never an opaque Vertex or tracking redirect), carries its fetch date, and maps to bundle evidence.
   - Name every `status: "gated"` or `completeness: "unavailable"` URL as an explicit coverage hole.

## `/swarm` & `peer ask` Handoff Contract (Neon ↔ Astra)

- **Pass ONLY the bundle ID** (`bundle: <id>`) plus your concise findings and unanswered delta — **never paste raw scraped pages or ask a peer to re-search/re-fetch URLs already in the bundle**.
- Receiving worker/peer loads cached evidence first and only fetches missing angles:
  ```bash
  scout bundle show <id> --json
  # append new findings to the same bundle ID:
  scout fetch <missing-url> --bundle <id> --json
  ```
- Example handoff line in a `/swarm` brief or `peer ask` prompt:
  `Evidence bundle: <id> (run scout bundle show <id> --json first; do NOT re-fetch already cached URLs; cover only <delta>).`
- For structured multi-hop synthesis over a topic, run:
  ```bash
  scout research "<topic>" --mode auto|deep --bundle <id> --json
  ```
- **Strict isolation:** never pass a `work` bundle ID into a personal session or cite work-profile evidence inside public/personal repos.
