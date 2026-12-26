# Concept Packs & Interactive Prototypes

Applies **only** when concept exploration or redesign variants are explicitly requested — never as an automatic tax on routine fixes or straightforward implementation.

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
  - **Preserve rejected concept lessons:** Once the chosen direction ships and is recorded in `design/wiki/cases/`, fold the key ruled-out variants into the accepted case's 4-line `Rejected / Consequence` block (see `references/knowledge.md`) so disproved layouts and failure modes survive scratch cleanup.
