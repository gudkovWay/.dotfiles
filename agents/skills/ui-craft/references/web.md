# Web Surfaces, Component Stacks & Taste Bridge

Covers dense web applications, brand-bounded landings, editorial/greenfield sites, technical documentation, and AI/agentic web interfaces across AGY and OMP.

## 1. Web Surface Modes

| Surface | Mode | Priorities & Guardrails |
|---|---|---|
| **Dense Ops / B2B / Fintech** (`p2p-frontend`, `ecom-frontend`) | DS-Strict | Scan speed, auditability, `tabular-nums`, right-aligned numeric columns, left-aligned text/status, explicit 1-click actions, recoverable errors, zero decorative shaders. Reuse repo DS tokens/components; in `p2p-frontend`, `agent-override/rules/p2p-code.md` governs tokens and radii. |
| **Brand-Bounded Landings** (`landing-luckypay`, `landing-payscrow`) | Brand-Bounded | Expressive composition, clear value proof, conversion flow, varied section rhythm — strictly inside the existing brand palette, typography, and factual claims (no rebranding). |
| **Technical Docs** (`p2p-docs` / VitePress) | Documentation | Clear heading hierarchy, scannable navigation, accurate copyable code blocks, high-contrast light/dark themes, zero distracting chrome. |
| **Greenfield / Editorial** | Art Direction | Start from subject/data inventory, pick one primary visual thesis, maintain craft across all subpages (not hero-only), verify real imagery and copy (for image-heavy C1 spikes, see `references/concept-packs.md` §5). |
| **AI / Agentic Web** | Trust-Critical Overlay | Dual Message + Tool state machines (`references/contexts.md` §4), incremental markdown/code rendering without layout jank, sticky scroll that yields on upward scroll, non-focus-stealing tool cards, explicit HITL approval previews. |

## 2. Framework & Primitive Selection (2026 Verified Stacks)

Always respect the target repository's existing stack first. When choosing primitives for new or personal web surfaces:

- **Vue 3 / Nuxt (primary work stack):**
  - Headless behavioral layer: **Reka UI** (`reka-ui.com`, successor to Radix Vue) — native `v-model`, slots, WAI-ARIA, `<TooltipProvider>` skip-delay, `--reka-popover-content-transform-origin`.
  - Styled / batteries-included: **shadcn-vue** (copy-owned Reka + Tailwind) or **Nuxt UI v3/v4** (Reka + Tailwind v4 semantic theming).
  - Motion: **`motion-v`** (`motion.unovue.com`) for declarative springs, `<AnimatePresence>`, `layoutId`, and `useMotionValue`/`useTransform` (never bind high-frequency `pointermove` to Vue `ref()`). Use Nuxt native View Transitions for route transitions where appropriate.
- **React:**
  - Headless behavioral layer: **`@base-ui/react`** (`base-ui.com`, default primitive layer in newer `shadcn/ui` and `coss ui`), **Radix Primitives** (maintain in existing repos), or **React Aria Components** (complex enterprise i18n/date/grid a11y).
  - Styled / utility registries: **`shadcn/ui`**, **`coss ui`** (`coss.com/ui`, high signal-to-noise product UI), **Motion Primitives** (`motion-primitives.com`, restrained micro-interactions). Treat heavy showcase kits (Magic UI, Aceternity) as high slop risk — strictly Art Direction moments with performance verification, never dense B2B.
  - Motion: **Motion** (`motion.dev`) for state/layout/gesture physics; **GSAP** for complex multi-step timelines/SVG choreography.
- **AI / Agentic Web:** **Vercel AI Elements** (`elements.ai-sdk.dev`, `<Conversation>`, `<Tool>`, `<Reasoning>`, streaming markdown) or **`assistant-ui`** (multi-runtime agentic threads & MCP tool renderers).

## 3. Modern CSS Platform Baseline (2026)

Check browser targets before relying on newer features; treat non-Baseline features strictly as progressive enhancement:

| Feature | Status (`as_of: 2026-12`) | Craft Usage & Caveats |
|---|---|---|
| `@starting-style` + `transition-behavior: allow-discrete` | Baseline Newly Available | Pure-CSS enter/exit on `<dialog>`, `[popover]`, `display: none`. Place `@starting-style` **after** `:popover-open`/`:open` in source order. Wrap `::backdrop` inside `@starting-style { dialog[open]::backdrop { ... } }` (cannot nest inside pseudo-element). |
| CSS `linear()` easing | Baseline | Multi-point visual spring approximations in CSS (`recommended` visual aid — not velocity-inheriting physics). |
| CSS Anchor Positioning (`anchor-name`, `position-anchor`, `position-try-fallbacks`) | Baseline Newly Available | Native tether + flip for tooltips/menus; use `position-try-fallbacks` (not deprecated `position-try-options`). |
| View Transitions API (SPA + MPA `@view-transition`) | Baseline Newly Available | Shared-element morphs; isolate persistent headers with their own `view-transition-name`; gate under `prefers-reduced-motion`. |
| Scroll-Driven Animations (`scroll()` / `view()`) | Baseline Newly Available | Declarative scroll progress/reveals; verify actual compositor behavior per property rather than assuming compositor-only. |
| `field-sizing: content` | Baseline Newly Available | Auto-growing `<textarea>` / AI composers without JS resize loops. |
| `interpolate-size: allow-keywords` / `calc-size()` | Limited (Chromium) | Progressive enhancement only; snapping cleanly must remain acceptable. |

**Web Performance & Dark/Light Token Guardrails:**
- Prefer `transform` and `opacity` for interactive animations; avoid assuming `clip-path` is compositor-only on every engine.
- Never update inherited CSS custom properties on a parent container during 60fps drag over large lists (triggers child style recalc); mutate `el.style.transform` directly.
- Avoid permanent global `will-change`; apply transiently only when measured necessary.
- Pair `content-visibility: auto` with `contain-intrinsic-size`; avoid conflicting `scrollbar-gutter: stable` with `overflow: hidden`.
- Translate all colors, borders, and radii into the target repo's semantic dark/light tokens; never paste standalone prototype hexes into production.

## 4. Harness-Neutral Web Craft & Taste Bridge

Both AGY and OMP share the same core web direction discipline (no OMP toolchain required for AGY):

1. **Subject / Data Inventory:** List real entities, numbers, media, and actions before sketching layout.
2. **One Primary Direction:** Commit to a single visual/structural thesis rather than blending conflicting references into an average.
3. **Competitor / Distinction Test:** Confirm the screen could not be mistaken for a generic unstyled template or an unrelated product class.
4. **App vs Page Separation:** Never apply marketing landing-page rules (tall hero bands, low density, scroll choreography) to dense operational app screens, or vice versa.
5. **Truthful Content:** Real API fields and verified copy in production; visibly labeled demo data only in explicitly requested concepts/prototypes.
6. **Self-Critique & Redesign Evidence:** Check states, keyboard/focus, responsive reflow, and before/after parity (`references/redesign-and-recovery.md`).

**Using Installed Taste (`design-taste-frontend`):**
- In **OMP**, `omp/rules/frontend-design-flow.md` sequences `skill://ui-craft` → `skill://design-taste-frontend` (`references/app-screens.md` for app screens).
- In **AGY**, if `~/.omp/agent/skills/design-taste-frontend/` is present on disk, you may read its reference files on demand as an **optional external library** (never required for basic AGY execution; never copy or modify files inside `omp/skills/design-taste-frontend/`).
- **Precedence:** Under Authority Levels 1–4 (`SKILL.md` §2), product contracts and owner direction override Taste's taste-only bans (such as glass, violet, dark-slate grounds, hairlines, or automatic counts of images/animations/widgets). Never let Taste's sample-data invitation fabricate production facts, and never write `.taste-skill/` into a repository root.
