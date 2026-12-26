# Design Knowledge Retrieval, Refero CLI & Two-Way Cases Loop

## 1. Four-Level Knowledge Loading (`L0 → L3`)

Load only the minimum level needed for the task. Never bulk-read the wiki or archive, and **never block routine fixes on network/Refero/RAG availability**.

| Level | Sources | When to Use |
|---|---|---|
| **L0 — Live Target** | Target repo code, live screens/CSS, product contract (`p2p-code.md`, live `~/.config/tern/settings.json`), `SKILL.md` | Always first. Sufficient alone for bounded fixes and clear DS-Strict tweaks. |
| **L1 — Local Discovery (RAG + Indexes)** | `ai ask "<query>" --store design --json --nocg --top 5 --budget 1800` (inspect `chosen: true` chunks). **Offline/RAG-unavailable fallback:** read or ripgrep `~/storage/projects/design/wiki/INDEX.md` and `~/storage/projects/design/web/INDEX.md` directly. | Any non-trivial UI/motion/redesign task, or when looking up prior patterns, product passports, 167 `recent.design` entries, or 529 SL UI component dossiers. |
| **L2 — Targeted Evidence** | Open **only 2–3** relevant cards from `~/storage/projects/design/wiki/{primitives,products,contexts,cases,references}/` or linked `~/storage/projects/design/web/<id>/analysis.md` and `web/components/<slug>/{dossier,animation}.md`. | After L1 locates exact candidates. Remember: SL UI dossiers are **static source analysis** (runtime unverified); `recent.design` tmp media paths are volatile. |
| **L3 — External On-Demand** | Bundled `refero-query.py`, `recent.design` (respect `robots.txt` reference-only signal), `60fps.design` / `60fps.design/mcp` (on-demand only — never auto-connect globally), or curated references in `wiki/references/awarded-galleries-and-kits.md`. | Only when L0–L2 do not cover the pattern and external product/flow inspiration is genuinely needed. |

## 2. Reference Extraction Rubric

Reading a reference does **not** prove its mechanism was applied. Before coding from any reference (local or external), distill five short lines:

```text
borrow: <exact structural, spacing, state, or motion mechanism>
why:    <how it directly serves this brief's job>
reject: <elements dropped due to DS, domain, a11y, or brand mismatch>
adapt:  <exact mapping into target product tokens, components, and platform primitives>
verify: <observable runtime/visual check proving the adapted mechanism works>
```

## 3. On-Demand Refero CLI (`scripts/refero-query.py`)

Zero-dependency wrapper around the local Refero proxy (AST version-selected `2.2.1` over `2.2.0`; `REFERO_OFFLINE=1` fails closed on `2.2.0`). Never edit cached snapshots under `~/.local/share/omp/mcp-servers/refero/`.

```bash
REFERO="python3 $HOME/.agents/skills/ui-craft/scripts/refero-query.py"

# Zero-network local diagnostics (server version, offline support, mirror status)
$REFERO doctor --format json

# Real product screens & visually similar screens (UUID-first!)
$REFERO search-screens "checkout" --platform web --per-page 8
$REFERO get-screen <SCREEN_UUID> --content
$REFERO similar-screens <SCREEN_UUID> --platform web --limit 5

# Multi-step user flows
$REFERO search-flows "onboarding" --platform ios
$REFERO get-flow 8717

# Sites, apps, static catalogs & discovered styles.refero.design featured catalog
$REFERO search-site "linear" --page 1 --per-page 10
$REFERO search-app "wallet" --page 1 --per-page 10
$REFERO catalog --type sites --search "linear" --limit 15
$REFERO search-styles --limit 20
$REFERO search-styles Raycast
$REFERO get-style Raycast --format md

# Download full-res JPG (explicit --output-dir is REQUIRED; never writes to cwd)
# AGY: use <appDataDir>/brain/<conversation-id>/scratch/refero/
# OMP: use <worktree>/.superpowers/assets/refero/
$REFERO download-screen <SCREEN_UUID> --output-dir /abs/scratch/path
```

- **Honesty notes:**
  - `search-styles` filters the discovered featured catalog by brand/site name and URL — it is **not** a keyword aesthetic search (use `ai ask --store design` for aesthetic/component lookup).
  - Always pass **UUIDs** to `get-screen`, `similar-screens`, and `download-screen` (legacy numeric IDs rely on an in-memory cache absent in one-shot CLI runs).
  - Under `REFERO_OFFLINE=1`, `similar-screens` local fallback returns same-domain/local records — never cite it as proven visual similarity.
  - Exit codes: `0` success (including empty search), `1` runtime/partial failure, `2` bad arguments or missing/incompatible proxy.

## 4. Regenerating `design/web/INDEX.md`

Use the deterministic generator (`scripts/build-design-index.py`, read-only stdout by default):

```bash
IDX="python3 $HOME/.agents/skills/ui-craft/scripts/build-design-index.py"
$IDX --check     # read-only freshness check
$IDX --write     # atomic replacement (checks ownership marker; refuses empty/duplicate inputs)
```

## 5. Verified Two-Way Cases Loop

Canonical card schema and write policy live in `~/storage/projects/design/wiki/cases/README.md` (single source of truth).

**Hard Gate:** Record **only** `approved-shipped` non-trivial solutions. Never record drafts, speculative mockups, WIP, or chosen-but-unshipped concepts.

```text
approved + shipped + non-trivial
  → permission gate (personal: proceed; work: ask explicit permission first)
  → sanitize (work: strip client names, internal URLs, real financial/domain data & real-data screenshots)
  → deduplicate (check existing cases & supersede if replacing an older pattern)
  → capture card in ~/storage/projects/design/wiki/cases/<slug>.md
  → update ~/storage/projects/design/wiki/INDEX.md
  → rebuild design store:
      ~/.config/worktrunk/projects/guarded-run --need 1G --wait 60 -- \
        python3 ~/storage/ai/bin/index.py rebuild design
  → retrieval read-back via `ai ask "<key terms>" --store design --json --nocg --top 5`
```

- Keep `approval_status`, `delivery_status`, and `verification_scope` distinct in case metadata.
- **4-line `Rejected / Consequence` block (mandatory in accepted cases):** Preserve ruled-out concept directions and failed iterations inside the accepted case card (instead of letting rejected concepts vanish or polluting the store with unshipped WIP cards):
  ```text
  Rejected:    <variant, layout, or visual mechanism ruled out during exploration/recovery>
  Why failed:  <concrete defect, metric, contrast/layout violation, or operator friction observed>
  Consequence: <what breaks if a future iteration re-introduces this pattern>
  Guardrail:   <invariant or deterministic check (e.g. ui-check.mjs rule) preventing regression>
  ```
- **Anti-patterns cross-check:** Pair case `Rejected / Consequence` blocks with `~/storage/projects/design/wiki/anti-patterns/` (see `anti-patterns/README.md`) and `references/foundations.md` Anti-Slop rules. During L1 discovery, check recorded rejections and anti-patterns before proposing a direction so previously disproved concepts are never resurrected.
- If the `design` store rebuild fails, keep the saved case file and mark its status as **`captured / retrieval-unverified`** — never claim the knowledge is indexed until read-back confirms `chosen: true`.
