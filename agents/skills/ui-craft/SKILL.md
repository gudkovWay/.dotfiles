---
name: ui-craft
description: Use for UI/UX architecture, visual redesigns, multi-state concept packs, motion & micro-interactions across Web, Desktop (Tern/stencil_ui/WGSL) and Android APK, or when the owner escalates visual quality ("выглядит хуёво", "переделай красиво", "глянь рефы и прошлые проекты"). Enforces DS-Strict defaults in work repos, interactive multi-state concept packs, workspace/media craft invariants, Design & Motion Wiki + on-demand Refero CLI, and the approved-cases loop.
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
2. **State Machine & Interruptibility:** List explicit states (idle, hover/focus, active/charging, in-flight, settled, error) and confirm mid-transition clicks/drags reverse smoothly without snapping or dead-locking.
3. **Reduced Motion & Accessibility:** Always provide a clean `prefers-reduced-motion` (or Android `ANIMATOR_DURATION_SCALE == 0`) fallback and preserve keyboard/focus navigation and WCAG contrast.
4. **Platform-Native Implementation:**
   - **Web:** compositor-only CSS/WAAPI (`transform`, `opacity`, `clip-path`, View Transitions); follow `frontend-design-flow.md` when in OMP.
   - **Tern Desktop (`stencil_ui`):** prefer existing `lib/effects` GPU shaders (`perimeter-gradient()`, `flux()`, `color-field()`, `omp-intro()`, `-stencil-text-effect`, `-stencil-follow`, `-stencil-island`) over ad-hoc hacks.
   - **Android APK:** respect API 31+ blur with fail-closed opaque fallback, `ACTION_SCREEN_OFF`/biometric teardown invariants, and battery-safe animator lifecycles.
5. **Visual Proof:** Verify actual rendered states (desktop + narrow/mobile widths, dark/light if applicable) and visually inspect every captured PNG/GIF before sharing rather than trusting code inspection alone.

---

## Concept Pack Contract (Redesign Concepts)

When asked for redesign concepts of an application interface:

1. **Interactive HTML prototypes, never AI image mockups for dense UI:** Build real interactive HTML prototypes using the product's actual typography, dark/light palette, and tokens — never hallucinated text-garbled image-gen renders for dense app screens.
2. **Full multi-state coverage (never one static frame):** Capture every meaningful state for each concept: default, expanded/collapsed panels, clean/empty or matched (`delta = 0`) vs anomaly/mismatch, tabs, modals/drawers, long-string overflow stress tests, and target responsive breakpoints (`1440`, `1280`, `1024`, `390`).
3. **Motion & comparison proof:** Record animated GIFs (headless browser + `ffmpeg` with visible cursor and click ripple) demonstrating transitions/micro-interactions, plus side-by-side N-up comparison strips so variants can be evaluated in a single glance.
4. **Explicit viewport labels & mandatory self-QA:** State exact CSS viewport dimensions on every capture. Visually inspect **every** rendered PNG/GIF yourself before showing the owner — catch header collisions, overlay/drawer occlusion of active controls, text clipping, and unintended scrollbars beforehand.
5. **Real API fields only — zero hardcoded business alerts:** Never invent or hardcode entity-specific warnings, routing callouts, or highlight heuristics on the frontend (in concepts or production code); render strictly real API fields.
6. **Break visual loops early:** If a redesign direction misses twice, stop shuffling the same boxes — run a structured multi-angle critique (operator task flow + visual craft + IA challenger) against real production code and screenshots before drawing the next round.

---

## Workspace, Identity & Media Craft Invariants

1. **Preserve signature product identity before minimalizing:** Inspect real production CSS and existing visual anchors first. Never blindly delete beloved product-signature anchor cards (e.g., styled cover cards with tilted method, brand, or file plates) during a cleanup pass — preserve or tastefully adapt their authentic styling while decluttering surrounding noise.
2. **Split-workspace proportion & surface discipline:** Keep inspector/secondary sidebars balanced (`~28–32%` / `360–400px` ceiling on `1440px` desktop — never bloated to `37–54%`) with `0px` vertical scroll for primary verification data above the fold. Kill card-soup and cramped 2-up micro-cages inside narrow panels; prefer one unified focus surface + recessed hairline ledger (or at most two clean full-width bands).
3. **Equal-width paired peer tiles:** Side-by-side peer entity/route link cards MUST use equal-width grids (`minmax(0, 1fr) minmax(0, 1fr)`) regardless of label or value length, with unmistakable link affordance, clean ellipsis, and full-value tooltip.
4. **Zero-ambiguity compact / collapsed controls:** Never hide core secondary actions behind double-click when collapsing a sidebar or rail (e.g., previewing an item vs selecting items for a batch action). Give each action an explicit 1-click hit target (such as a split-slot rail with preview thumbnail + dedicated toggle/order slot) and verify expanded drawers never occlude active media or toolbar controls.
5. **Media / video trim timeline craft:** Use edge-to-edge `object-cover` filmstrips (never `object-contain` black letterbox bars), keep active selected frames 100% crisp and untinted (dim **only** trimmed-out outer regions), use full-height solid tactile trim brackets with accessible hit targets (not hollow floating outlines), render a high-contrast playhead needle, and drop intermediate ruler ticks on mobile so labels never collide.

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
