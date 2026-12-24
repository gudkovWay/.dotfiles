---
name: ui-craft
description: Use for UI/UX architecture, visual redesigns, interactive concept packs, motion & micro-interactions across Web, Desktop (Tern/stencil_ui/WGSL) and Android APK, or when the owner escalates visual quality ("выглядит хуёво", "переделай красиво", "глянь рефы и прошлые проекты"). Enforces DS-Strict defaults in work repos, Design & Motion Wiki + on-demand Refero CLI, and the approved-cases loop.
---

# UI Craft · Design & Motion System

Cross-platform UI and motion craft skill for **Web**, **Desktop (`Tern` / `stencil_ui` / WGSL)**, and **Android APK (`Canvas` / `WindowManager`)**. Complements `design-taste-frontend` and `omp/rules/frontend-design-flow.md` on Web (does not duplicate their direction sheets, Anti-Slop pass, or before/after redesign matrix) and adds the **Design & Motion Wiki**, **on-demand Refero CLI**, **non-web platform recipes**, and **Gate 0 repo safety**.

---

## Gate 0 · Resolve Operating Mode Before Editing

Inspect the current repository path and `~/.config/agents/work-repos.yaml` first:

| Repo Class | Default Mode | Behavior |
|---|---|---|
| **Work repos** (listed in `~/.config/agents/work-repos.yaml` or under `~/dev/work/*`) | **DS-Strict (Lego first)** | Reuse existing design-system components, semantic tokens, spacing scale, and established app patterns first. Do **not** alter brand identity, invent bespoke widgets, or add unsolicited shaders/motion. |
| **Personal products** (`Tern` Desktop/APK, personal desktop apps/plugins, `~/dev/qol/*`, `~/dev/ai/*` outside work registry) | **Evolve (Native Craft)** | Inspect live screenshot/surface and `~/storage/projects/design/wiki/products/<product>.md` first. Adapt wiki primitives into native product tokens, materials, and GPU/Canvas pipelines. Pair with `local-linux-keyboard-ui` for Linux keyboard/focus/chord UX. |
| **Greenfield / Concept / Personal Web** | **Art Direction** | Full visual + motion synthesis from the Design & Motion Wiki + `recent.design` + `refero-query.py` (+ `design-taste-frontend` / `frontend-design-flow.md` on Web). |

### Owner Aesthetic Escalation (Overrides Gate 0 in ANY Repo)

When the owner explicitly escalates visual quality — e.g. *"выглядит хуёво / плоско / скучно"*, *"переделай красиво"*, *"сделай дорого"*, *"глянь рефы и прошлые проекты"* — **in any repo including work repos**:

1. **Read the wiki index first:** open `~/storage/projects/design/wiki/INDEX.md` (flat tag table; **never** bulk-read the whole wiki).
2. **Load only 2–3 targeted cards** from `primitives/`, `cases/`, and `products/` matching the surface and platform.
3. **Optionally pull fresh external references:** check `recent.design` or run the on-demand Refero CLI below (no global always-on MCP server).
4. **Translate, never transplant:** port the winning *composition, surface hierarchy, spacing rhythm, and motion physics* strictly into the **current project's design tokens and component library**. In work repos, keep brand colors, domain fields, and accessibility intact.

---

## Craft Execution Checklist

For any non-trivial UI or motion change:

1. **Anatomy & Surface Hierarchy:** Define canvas vs elevated surface vs interactive pill, concentric radii (`inner_r = outer_r - padding`), optical hairlines, and `tabular-nums` for all live metrics/timers/currency.
2. **State Machine & Interruptibility:** List explicit states (idle, hover/focus, active/charging, in-flight, settled, error) and confirm mid-transition clicks/drags reverse smoothly without snapping or dead-locking. Collapse/close animations must mirror open animations cleanly (never snap or vanish) and must not remount or flicker sibling media/canvas/PDF viewers on container resize.
3. **Reduced Motion & Accessibility:** Always provide a clean `prefers-reduced-motion` (or Android `ANIMATOR_DURATION_SCALE == 0`) fallback and preserve keyboard/focus navigation and WCAG contrast.
4. **Platform-Native Implementation:**
   - **Web:** compositor-only CSS/WAAPI (`transform`, `opacity`, `clip-path`, View Transitions); follow `frontend-design-flow.md` when in OMP.
   - **Tern Desktop (`stencil_ui`):** prefer existing `lib/effects` GPU shaders (`perimeter-gradient()`, `flux()`, `color-field()`, `omp-intro()`, `-stencil-text-effect`, `-stencil-follow`, `-stencil-island`) over ad-hoc hacks.
   - **Android APK:** respect API 31+ blur with fail-closed opaque fallback, `ACTION_SCREEN_OFF`/biometric teardown invariants, and battery-safe animator lifecycles.
5. **Visual Proof:** Verify actual rendered states (desktop + narrow/mobile widths, dark theme by default — light only if explicitly requested), confirm uniform sibling surface tokens and border-radius scale in DS-Strict repos, visually inspect every captured PNG (and key frames for GIFs) via `read_file` before sharing, and deliver captures as clickable `[name.png](file:///abs/path)` markdown links for Tern's lightbox (never auto-open via `tern open`).

### Dense App Layout Principles

- **Preserve signature product anchors:** Inspect live production CSS and existing components before cleanup; preserve or tastefully adapt beloved brand/anchor visuals instead of flattening everything into generic minimalism.
- **Proportional split layouts & uniform sibling surfaces:** Keep secondary inspectors proportional to primary content, align paired peer cards to equal grid columns (`minmax(0, 1fr)`), and keep sibling cards inside a view consistent in surface tokens and border-radius scale.
- **Explicit 1-click compact controls & non-occluding drawers:** Never hide core secondary actions behind double-click in collapsed rails/sidebars; give each action an explicit 1-click hit target and verify expanded drawers never occlude active media or toolbar controls.

---

## Concept Pack Contract (Web / Dense App-Screen Redesign Concepts)

Applies when explicitly asked for redesign concepts of a **Web or dense application screen** (not native WGSL shaders or Android Canvas):

1. **Interactive HTML prototypes with real tokens & dark-theme default:** Build real interactive HTML prototypes using the product's actual typography, design tokens, and dark theme by default (light only if explicitly requested) — never AI image-gen renders for dense text/data UI. Store concept artifacts in scratch paths (`<appDataDir>/brain/<conversation-id>/scratch/concepts/` in AGY, `.superpowers/assets/` in OMP — never tracked repo paths).
2. **2-tier state & motion coverage:**
   - **Exploration round (`N >= 3` directions):** Make every variant architecturally distinct (different layout/IA structure, never cosmetic reskins). Capture an N-up comparison strip + primary desktop viewport + the 2–3 states that actually differentiate the layouts (e.g., default, expanded/collapsed, empty vs anomaly/edge case).
   - **Full concept pack (`1–3` shortlisted directions or explicit full-concept request):** Capture all relevant states (default, open/closed, empty vs edge/long-string stress, tabs/modals/drawers, and relevant responsive breakpoints) plus a short animated GIF/MP4 demonstrating real transitions/micro-interactions (visible cursor/ripple optional).
3. **Explicit viewport, visual self-QA & lightbox delivery:** State exact CSS viewport dimensions on every capture. Visually inspect every rendered PNG (and start/mid/end keyframes for GIFs/MP4s) via `read_file` before presenting to catch header collisions, drawer occlusion, text clipping, or unintended scrollbars. Present all captures as clickable `[label.png](file:///abs/path)` markdown links for Tern's lightbox (never `tern open`).
4. **Concept-to-Code Fidelity & DS-Strict Translation:** Render real API fields only — no unapproved controls or hardcoded business alerts. Implement only approved controls from the selected concept (no invented extra buttons or badges), and map every prototype color, surface, and border-radius to the repo's semantic tokens instead of copying standalone HTML hex/CSS into production.
5. **Break visual loops early:** If a redesign direction misses twice, stop shuffling boxes — run a brief 3-angle critique (operator task flow, visual craft, IA challenger) via self-critique or 1 reviewer subagent against real production code/screenshots before drawing the next round (never spin up an unprompted `/swarm`).

---

## On-Demand Refero CLI (Zero Global MCP Bloat)

Use the bundled zero-dependency Python helper only when real-product screen/style/flow references are needed:

```bash
REFERO="python3 $HOME/.agents/skills/ui-craft/scripts/refero-query.py"

# Curated design systems (styles.refero.design)
$REFERO search-styles "minimal" --limit 8
$REFERO get-style <style-id-or-name> --format md

# Real product screens (web or ios)
$REFERO search-screens "checkout dark" --platform web --per-page 8
$REFERO get-screen <screen-id-or-uuid>
$REFERO download-screen <screen-id> --output-dir /tmp/refero-refs

# Multi-step user flows & static catalogs (zero auth)
$REFERO search-flows "onboarding" --platform ios
$REFERO catalog --type sites --search "linear" --limit 15
```

- Pass `--format json` for raw structured payloads (`md` compact summary is the default).
- Set `REFERO_TOKEN` if an endpoint requires authenticated access; set `REFERO_OFFLINE=1` to query only the local mirror if populated.

---

## Two-Way `cases/` Knowledge Loop

**Hard rule: NEVER record drafts, speculative mockups, or unapproved WIP.**

Only after the owner **explicitly approves** a shipped non-trivial UI/motion solution:

- **Personal repos:** immediately write `~/storage/projects/design/wiki/cases/<project>-<slug>.md` using the template in `~/storage/projects/design/wiki/cases/README.md` and add one row to `~/storage/projects/design/wiki/INDEX.md`.
- **Work repos:** ask one short line first (*"Записать этот паттерн в `design/wiki/cases/` (обезличенно)?"*). If approved, **sanitize strictly** — strip all client/company names, internal URLs, domain data, screenshots with real data, and secrets; record only the generalized pattern and anonymized tokens, then update `INDEX.md`.
