# Visual Craft Foundations & 12 Motion Laws

Context-aware verification contracts. Apply each rule relative to the resolved product, density, and platform — never as a single global house style.

## 1. Seven Verifiable Craft Contracts

| Area | Verification Contract |
|---|---|
| **Typography** | Clear role hierarchy, real glyph coverage (Latin + Cyrillic + symbols), readable measure (`55–75ch` for prose; `recommended`), tested with real long strings/locales. Use `font-variant-numeric: tabular-nums` for live counters, currency, timestamps, IDs, and numeric table columns. Avoid universal tiny `10–11px` labels or mandatory `-webkit-font-smoothing: antialiased`. |
| **Colour & Contrast** | Explicit semantic foreground/background pairs verified on final composited pixels (including translucent overlays). **WCAG AA is normative:** `4.5:1` normal text, `3:1` large text (`>= 24 CSS px` or `>= 18.67 CSS px` bold), `>= 3:1` non-text UI boundaries/focus states. **APCA (`|Lc|`)** is a diagnostic supplement (never replaces WCAG). **OKLCH** aids perceptual ramp authoring (never guarantees contrast on its own). |
| **Geometry** | Consistent alignment axes, intentional proximity grouping, optical compensation for asymmetric icons (e.g. play triangle `+1–2px` toward point; `recommended`), and concentric nested radii: `R_inner = max(0, R_outer - inset)` accounting for actual padding and border width (`derived`). |
| **Density** | Row pitch, control height, padding, and font size scale together coherently (`sparse / medium / dense / extreme`). Never shrink padding while leaving oversized radii or huge gaps. |
| **Composition** | Focal object and reading order directly serve the brief's `job`. Preserve signature product anchors rather than flattening into generic minimalism. Do not force equal card heights, a fixed 4/8px grid, or a 2-line headline cap when the product contract says otherwise. |
| **States & A11y** | Cover real `default`, `hover`, `focus-visible`, `active`, `selected`, `loading` (layout-stable skeleton), `empty`, `partial/stale`, `error` (recoverable, preserves input), and `disabled` states. **Forced-colors guard:** never rely solely on `outline: none` + `box-shadow` for focus (box-shadow is stripped in Windows High Contrast / `forced-colors: active`; preserve a transparent/system `outline` or explicit `forced-colors` rule). |
| **Motion** | Every animation states its reason, spatial direction, interruptibility, and reduced-motion / low-power degradation. |

### Typography & Surface Starting Ranges (`recommended`, adapt to product DS)

- **Display / Hero:** tight tracking (`-0.02em` to `-0.04em`), tight leading (`0.98–1.12`), `font-optical-sizing: auto`, `text-wrap: balance`.
- **Headings / Titles:** `-0.01em` to `-0.02em`, leading `1.15–1.35`, `min-width: 0` in flex/grid to prevent overflow.
- **Body / Dense UI:** leading `1.45–1.60` (prose) or `1.35–1.45` (dense ops), `text-wrap: pretty` for paragraphs.
- **Matte dark elevation (`taste`/`recommended` when dark mode applies):** step surface lightness smoothly in OKLCH (`ΔL ≈ +0.03–0.04` per tier) with subtle translucent hairlines rather than heavy black drop shadows; light themes rely on subtle luminance contrast + crisp borders/ambient shadows.

## 2. Evidence Tiers

Tag numerical recipes, benchmarks, and debatable heuristics explicitly so taste is never mistaken for physics:

| Tier | Meaning | Example |
|---|---|---|
| `measured` | Direct measurement with stated method/env | Frame time `4.2ms` in GPU profiler (`measured`) |
| `observed` | Observed directly in source/render/runtime (state which) | `--menu-ease: cubic-bezier(.22,.61,.36,1)` (`observed:source`) |
| `derived` | Calculated from documented formulas/parameters | `ζ = c / (2√(k·m))`; `R_inner = max(0, R_outer - inset)` (`derived`) |
| `recommended` | Practical starting range, not an invariant | `150–200ms` popover enter (`recommended`) |
| `taste` | Deliberate aesthetic preference, context-bound | Achromatic cockpit with ≤5% accent pixels (`taste`) |

Optional provenance fields when citing external facts: `source`, `scope`, `as_of`, `confidence`.

## 3. Twelve Motion Laws

Normative engineering rules (full sources, timestamps, and math live in `~/storage/projects/design/wiki/references/motion-laws-and-recipes.md` under IDs `M01`–`M12`):

**Global Gate (above all 12):** Every motion MUST respect `prefers-reduced-motion` / OS animator scale, support cancellation, obey native lifecycle teardown, and degrade cleanly under performance pressure.

| ID | Law | Normative Rule |
|---|---|---|
| `M01` | **Frequency** | High-frequency and keyboard paths execute with `0ms` execution delay; expressiveness scales inversely with frequency. Informative feedback is still allowed when it does not block input. |
| `M02` | **Direct manipulation** | During active drag, the object tracks pointer/finger 1:1 without artificial easing; boundary rubber-banding resistance is permitted. |
| `M03` | **Retargeting** | Mid-flight interruption starts from current position without jumping; preserve velocity continuity where perceptually significant (springs or velocity-matched trajectories; CSS transitions preserve position continuity on retarget, not velocity; `@keyframes` remain valid for predetermined choreography and one-shot feedback). |
| `M04` | **Momentum** | Default to zero decorative overshoot; add bounce/inertia only when justified by physical gesture momentum, product identity, interaction frequency, and low risk. |
| `M05` | **Spatial vs Effects** | Separate spatial motion (position/bounds/scale) from bounded effects; opacity, color, and animated numeric digits must not overshoot or oscillate backward. |
| `M06` | **Asymmetry** | Enter and exit durations may differ; exits are usually faster while preserving spatial relationship to the trigger (`125–250ms` UI micro-dynamics is a `recommended` range, not a hard ceiling). |
| `M07` | **Easing** | Fast response on entry, coherent A→B relocation; choose curves by meaning (`ease-out` common for enter, `ease-in-out` for on-screen moves; `ease-in` is not forbidden by physics and can fit purposeful exits). |
| `M08` | **Origin** | Reveal anchors to its visual source (`transform-origin`). Do not materialize heavy panels from `scale(0)` without reason (`scale(0.92–0.96)` is a `recommended` default for popovers/dialogs; `scale(0)` remains valid for dots, indicators, or particle emission). |
| `M09` | **Logical completion** | Business state is governed by system events, never animation duration. Never gate authoritative state changes on spring settling tails. |
| `M10` | **Grouped feedback** | Initial hover tooltips may wait (`recommended` `300–500ms`) to suppress noise; adjacent sibling tooltips share a short skip-delay window for immediate reading. |
| `M11` | **Derived coupling** | Coupled properties (backdrop scrim, shadow depth, background scale) derive from one progress value, never independent timers that desync on reversal. |
| `M12` | **Material discipline** | Translucency serves hierarchy (typically floating controls above content); avoid nested glass-on-glass and always supply a legible opaque fallback (`Reduce Transparency` / low-end GPUs). |

**Cross-engine warning:** Do not copy spring parameters (`stiffness`, `damping`, `dampingRatio`, `bounce`, `visualDuration`) across engines as equivalent without conversion. For example, `stiffness: 300, damping: 28, mass: 1` has `ζ = 28 / (2√300) ≈ 0.808` (`derived`) — underdamped, **not** critically damped (`c_crit ≈ 34.64`). CSS curves approximate visual feel, never spring physics.

## 4. Anti-Slop Audit (Symptom → Structural Fix)

| Slop Signal | Structural Fix |
|---|---|
| Generic decorative gradients, neon card borders, sparkle badges (`✨`) added without product meaning | Let hierarchy, typography, and real domain status carry structure; keep decorative accents intentional and product-authentic. |
| Box-in-box border soup around every nested row | Group via whitespace rhythm and subtle surface contrast; reserve borders for structural splits, inputs, and interactive focus. |
| Unaligned nested radii or arbitrary spacing drift | Apply concentric radii (`R_inner = max(0, R_outer - inset)`) and follow the repo's spacing scale. |
| Dead spinners > 2s or violent streaming reflow | Show truthful phase status, reserve layout height with skeletons, and stabilize incremental text/code rendering. |
| Unstyled default kit pasted with placeholder copy | Bind real domain data/labels (or visibly tagged demo fixtures in concepts) and map tokens to the target product contract. |
