# Concept Packs & Interactive Prototypes

Applies **only** when concept exploration or redesign variants are explicitly requested — never as an automatic tax on routine fixes or straightforward implementation.

- **Personal native C1/C2 exploration & refinement** (Tern, Quickshell/Noctalia, Hyprland, Qt, Android, TUI): also load `references/native-concepts.md` for content/proportion-first framing, exploration vs refinement, lean medium selection, and defect-first blind review.

## 1. Three-Tier Concept Contract

| Tier | When to Use | Mandatory Deliverables |
|---|---|---|
| **C1 — Direction** | Choosing visual language / aesthetic thesis | Distinct composition, materials/surfaces, typography hierarchy, and primary visual motif. |
| **C2 — Exploration** | Choosing interface architecture / IA | Interactive prototypes sharing one reconciled fixture, **structurally distinct IA/layouts** (never cosmetic reskins), and the 2–3 states that actually differentiate the layouts. |
| **C3 — Fidelity** | Stress-testing a shortlisted/selected direction before code | Target-medium prototype covering all key states (`default`, `open/closed`, `empty`, `edge/long-string`, `error`, tabs/drawers/modals), responsive breakpoints, and explicit token/component mapping into production. |

## 2. Four-Line Variant Decision Card

Attach this compact card to **every** proposed variant so the owner can compare trade-offs without reading prose essays:

```text
Hypothesis:            <why this architecture solves the user job>
Structural difference: <concrete IA/layout/interaction difference from siblings>
Trade-off:             <what this option sacrifices or complicates>
Decision criterion:    <what observation/priority makes this option win>
```

## 3. Rules & Honesty Boundaries

- **Variant count:** Follow the owner's requested count; for open exploration, **`3` distinct directions** is a sensible default.
- **Comparison visuals:** Render an **N-up comparison strip** when comparing multiple directions side by side. Include a short **GIF/MP4** whenever comparing motion/micro-interactions or when explicitly requested.
- **C3 interaction proof:** At the actual target size, show one short run in the chosen prototype: action → useful visible change → return. Use product fields with safe fixtures (e.g. select a track → queue updates → close and reopen with the same selection). Inspect the whole transition for flicker or unintended resets in adjacent media and confirm the restored state. C1/C2 need only the distinguishing states; routine fixes need evidence for the affected behavior, not a mandatory GIF.
- **Real layout for dense UI:** For text- and data-heavy interfaces, build real interactive HTML/CSS prototypes using the product's actual typography and token mapping — **never** AI image-gen renders with pseudo-text.
- **Reconciled, visibly labeled fixtures:** Keep totals, sums, units, dates, IDs, and status counts mathematically consistent across every view. Mark sample/demo data visibly (e.g., `[DEMO DATA]`); never disguise fabricated values as real production facts.
- **Zero real side effects:** Prototypes must never trigger real payments, API mutations, publishes, or deployments.
- **Medium fidelity honesty:** An HTML preview of a native UI (Tern WGSL, Quickshell QML, Android Canvas, TUI) illustrates IA/composition only — it **never** proves native rendering, shader performance, touch feel, or compositor behavior.
- **Wallpaper-overlay concepts:** When exploring Noctalia / Quickshell / wallpaper-driven UI, preserve original wallpaper pixels untouched and compose chrome strictly over/around them.
- **Theme policy:** Follow the product's actual theme identity (light, dark, dual, or wallpaper-adaptive). Do not force global dark-first onto light-mode products or documentation; keep harness screenshot defaults separate from product design policy.

## 4. Scratch Paths, Self-QA & Promotion Gate

- **Scratch storage (never tracked repo paths):**
  - **AGY:** `<appDataDir>/brain/<conversation-id>/scratch/concepts/`
  - **OMP:** `<worktree>/.superpowers/assets/` (locally ignored)
  - Never archive WIP concepts into `~/storage/projects/design/wiki/cases/`. Separate concept archival happens only under explicit owner authority.
- **Visual self-QA before presenting:**
  - Run deterministic checks first on HTML prototypes (`node $HOME/.agents/skills/ui-craft/scripts/ui-check.mjs <file.html> --check-hex --json`) so contrast, horizontal overflow, clipped/zero-rect interactive elements, and raw hex drift are caught before screenshots.
  - State explicit surface geometry on every capture (`CSS viewport px` for Web, logical/physical pixels for desktop GPU, `dp` for Android, `cols × rows` cells for TUI).
  - Visually inspect every rendered PNG (and start/mid/end keyframes of GIFs/MP4s) using the available image reader / visual inspection tool to catch clipped labels, header collisions, drawer occlusion, or stray scrollbars.
  - Deliver captures as clickable `[label.png](file:///abs/path)` markdown links for Tern's lightbox gallery (never auto-open via `tern open`).
- **Approval & translation gate:**
  - **Choosing a concept ≠ authorization to implement, publish, or ship**, and a chosen concept is **not** a shipped production case.
  - When implementation is authorized, render only real API fields and approved controls (zero invented buttons/badges) and map every prototype surface, color, and radius into the target repo's semantic tokens.
  - **C3 Concept-to-Runtime Parity:** Never silently downgrade an approved concept's silhouette, material kinship, or edge/bar joinery into a flat stock widget during implementation; if a native constraint blocks a visual mechanic, stop and report the exact delta before simplifying.
  - **Preserve rejected concept lessons:** Once the chosen direction ships and is recorded in `design/wiki/cases/`, fold the key ruled-out variants into the accepted case's 4-line `Rejected / Consequence` block (see `references/knowledge.md`) so disproved layouts and failure modes survive scratch cleanup.

## 5. Optional Two-Stage Visual Art-Direction Recipe (C1 Image-Heavy Only)

Use this native recipe when a `C1` concept genuinely needs bespoke cohesive visuals instead of ad-hoc sequential image prompts or external monolithic HTML generators.

- **Hard Opt-In & Non-Trigger Gate:** Trigger **only** on explicit `C1` Art Direction for image-heavy public, greenfield, editorial, or promo pages (or sanitized, owner-authorized `Work Brand-Bounded` layout spikes inside the brand contract — never sending confidential briefs to non-ZDR third-party SaaS). **NEVER trigger** on `Work DS-Strict` (`p2p-frontend`, `ecom-frontend`), `Documentation` (`p2p-docs`), `Bounded Fixes`, `Native` surfaces (`Tern`/WGSL, `Quickshell`/Noctalia, Qt, Android, TUI), typographic-only landings, or dense operational/data UIs (§3 "Real layout for dense UI" stays mandatory).
- **Four-Stage Sequence:**
  1. **Art-Direction Manifest (before generation):** Lock one shared manifest covering visual thesis, exact OKLCH/hex surface background tokens, typography hierarchy, key/rim lighting direction & Kelvin temperature, materials, **form-factor invariants** (consistent chassis silhouette, control shapes, and display geometry across Hero and detail shots), camera/optics, and negative constraints (mandatory: zero text, letters, logos, watermarks, or pseudo-UI in generated imagery).
  2. **Slot Contract (per visual slot):** Specify role, aspect ratio, focal point, text-safe negative space, and edge/surface blend into adjacent CSS background tokens before invoking any generator.
  3. **Parallel Generation (bounded concurrency):** Invoke `image-generator` (AGY) / `generate_image` (OMP) with **bounded concurrency (2–3 in-flight calls max; stagger retries on HTTP 503)**, passing the shared manifest plus each slot's contract — never uncoordinated ad-hoc prompts. Save assets locally in scratch `./assets/`.
  4. **Coherence Pass (max 1 pass):** Inspect all generated assets side by side via the image reader before/after assembly for lighting/palette match, material continuity, safe-zone compliance, and zero pseudo-text. Regenerate **only** clear outlier slots (max 1 pass; log rationale or confirm `0 outliers`), then verify assembled HTML with `ui-check.mjs --check-hex --json`.
- **Value-Type Token Transfer Boundary (winning `C1` or external reference spikes):** Allowlist promotion into production strictly by **audited value type** — verified colors mapped to repo semantic tokens, lengths/radii, typographic ratios, permitted font stacks, and locally mirrored, license-audited assets. **NEVER** copy raw DOM/monolithic HTML, inline `<script>`, external hotlinks, or unverified CSS custom property strings (`--*` values can still smuggle `url()` or arbitrary tokens).
