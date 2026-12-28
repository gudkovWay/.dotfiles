# Native Platforms: Tern GPU, Linux Shells, Qt, Android & TUI

Never import web DOM/CSS assumptions (hover-only cues, arbitrary pixel boxes, browser-only layout math) onto native surfaces. Check the product's live configuration and passport (`~/storage/projects/design/wiki/products/`) before proposing changes.

## 1. Tern Desktop (`stencil_ui` / Rust / WGSL)

- **Authoritative sources first:** Inspect actual live settings (`~/.config/tern/settings.json`), current `stencil_ui` source files, and `~/storage/projects/design/wiki/products/tern.md` (treat passport values as dated snapshots; live config/source wins on drift).
- **Reuse existing GPU primitives:** Prefer Tern's existing `lib/effects` shaders (`perimeter-gradient()`, `flux()`, `color-field()`, `omp-intro()`, `-stencil-text-effect`, `-stencil-follow`, `-stencil-island`) over ad-hoc hacks.
- **Zero-latency power paths (`M01`):** Command palette, pane focus switch, tab switch, and keyboard navigation execute with `0ms` execution delay. Reserve short critically-damped or mildly underdamped springs for spatial pane drag-reorder, collapsing drawers, and status/toast transitions.
- **Analytical damped harmonic oscillator (`derived` L3 reference):**
  - Closed-form `(x(t), v(t))` is refresh-rate independent (60/120/240Hz) and supports instant mid-flight retargeting (`M03`) by seeding `(x_now - target_new, v_now)`.
  - Critical damping (`ζ = 1`): `x(t) = e^(-ω₀t)(x₀ + (v₀ + ω₀x₀)t)`; stop ticking the GPU redraw loop once `|x| < 0.5px` and `|v| < 0.5px/s` so idle windows burn zero GPU cycles.
  - **Do not rewrite an existing working solver** without inspecting its implementation, measuring a real defect, and confirming need.
- **HiDPI & Shader Discipline:** Render 1px rim highlights in physical pixels (`1.0 / scale_factor`) to avoid fractional blur. Follow `M12` (no nested glass-on-glass; single shared backdrop pass per overlay layer) and provide a static reduced-motion fallback.
- **Focus & Invalidation:** Explicit focus ownership and minimal dirty-region invalidation matter more than ornamental effects.

## 2. Linux Wayland Shells (Quickshell / Noctalia) & Native Qt

- **Passport & memory:** Check `~/storage/projects/design/wiki/products/linux-shell.md` for live shell surfaces, RAM budgets (e.g., QML image decode sizing / `sourceSize` discipline), and active themes.
- **Keyboard & Focus Boundary:** For keyboard shortcuts, chord maps, focus traversal, or compositor binds on the owner's personal Linux desktop, load the `local-linux-keyboard-ui` skill **strictly within its personal Linux scope** (never in work/client repos) and produce a source-backed action/focus map first.
- **Wallpaper-Preservation Invariant:** When building wallpaper-driven panels, frames, pickers, or overlays (Noctalia, `skwd-wall`, Quickshell), **never alter original wallpaper pixels** unless editing the image itself is explicitly the task; compose adaptive chrome around/over the untouched wallpaper.
- **Compositor & Layer-Shell Safety:** Verify layer assignment (`top`/`overlay`/`background`), exclusive zones, keyboard interactivity (`None`/`OnDemand`/`Exclusive`), and multi-monitor/DPMS wake recovery. Never steal global focus from active windows on passive status updates.
- **Native Qt Applications** (e.g., AyuGram `Obsidian Stealth`): Respect existing toolkit themes (`config/ayugram-stealth/design.json`), HiDPI scaling, native scrollbars/selection, and platform key bindings rather than re-skinning Qt into a web mockup.

## 3. Android APK (`so.stencil.tern` / Canvas / WindowManager / Compose)

- **Hit Targets & Ergonomics:** Target **`48×48dp` minimum interactive touch area** (`recommended`; smaller visible glyphs are acceptable when padded hit bounds reach `48dp`), with clear separation (`>= 8dp`) between safe and destructive actions. Place frequent controls and sheets in the lower thumb zone and respect `WindowInsets` / IME insets.
- **Spatial vs Effects Springs (`M05`):**
  - Spatial motion (sheet offset, bounds, shared-element transitions): critically damped (`DampingRatioNoBouncy = 1.0f`) by default for button-triggered transitions, or mildly underdamped (`0.75–0.85f`, `recommended`) only when carrying physical gesture momentum.
  - Effects (alpha, color, numeric text transitions): keep bounded effects within valid ranges and avoid unintended reversal — prefer non-overshooting easing or appropriately constrained springs (never apply a bouncy spring to containers holding animated numeric text).
- **1:1 Direct Touch & Nested Scroll (`M02`, `M11`):** Snap directly to touch offset while dragging (`snapTo`), hand off release velocity via `VelocityTracker` on lift, derive backdrop scrim alpha from current sheet progress, and disambiguate inner list scroll cleanly (`!canScrollBackward` + short post-fling cooldown).
- **Blur, Battery & Lifecycle Invariants:**
  - Use Android API 31+ backdrop blur only on floating controls with a **fail-closed opaque fallback** for API < 31, `Reduce Transparency`, and Battery Saver modes.
  - Cleanly cancel/teardown animators, observers, and biometric overlays on `ACTION_SCREEN_OFF`, window detach, and backgrounding.
  - Respect `Settings.Global.ANIMATOR_DURATION_SCALE == 0f` by collapsing spatial animations to immediate state / short fades.
- **Safe APK Deployment:** Before any `adb install`, APK rebuild, or host pairing work, follow `tern-android-deploy` so app data and paired host keys are never wiped.

## 4. Terminal User Interfaces (TUI — Rust `ratatui` / CLI)

- **Cell-First Geometry:** Design strictly in integer character cells (`cols × rows`), never CSS pixels or sub-pixel hairlines. Handle narrow/wide terminal resizes (`SIGWINCH`) gracefully with explicit truncation priority and zero panic on tiny viewports.
- **Unicode & Width Accuracy:** Account for wide CJK/emoji/Nerd Font glyphs and combining characters; never assume `len(str) == display_width`.
- **Palette Degradation:** Verify legibility across truecolor, 256-color, and 16-color ANSI terminals, plus both dark and light terminal themes (e.g., Nibelung Dark & Light) without assuming a hardcoded dark canvas.
- **Keyboard-Only Discoverability:** Every action must be reachable via keyboard with explicit mode/focus indicators, zero mouse-only affordances, predictable `Esc`/back behavior, and an inline/toggleable keybind footer.
- **Truthful Async / Streaming:** Never block the input loop; separate render ticks from background I/O and show honest status indicators without flicker.

## 5. Hyprland Compositor Choreography

- **Source of truth:** Read `~/storage/projects/design/wiki/products/hyprland.md` and `~/storage/projects/design/wiki/products/desktop-ecosystem.md` before tuning compositor motion, borders, or framing.
- **Motion & corners:** Use Hyprland's Lua spring curves (critically damped for window/workspace focus, mildly underdamped only for spatial reveal) and squircle geometry (`rounding_power=2` matched to shell radii).
- **Framing & coexistence zones:** Respect active framing scripts and exclusive shell zones (top bar, lyrics/dock, OSD, notification lane); compositor animations must never clip layer-shell surfaces or fight shell-owned transitions.

## 6. Creative License & Coexistence Laws (Personal Native)

For personal native C1/C2 creative exploration, load `references/native-concepts.md` and `~/storage/projects/design/wiki/references/native-creative-atlas.md`.

- **Creative License Split:**
  - *Engineering Invariants* (Authority Levels 1–3 — untouchable): `0ms` power paths, focus truthfulness, untouched wallpaper pixels, and RAM/GPU/idle budgets.
  - *Product Identity* (evolvable in C1/C2): signature materials, spatial topology, kinetic voice, and chrome silhouette.
  - *Implementation Accidents* (discard freely): stock defaults like CachyOS borders or generic Primer cards. *Existing ≠ approved; Familiar ≠ intentional.*
- **Expressiveness & Coexistence Laws:**
  - **Constant character, event-driven motion:** *Expressiveness is constant; motion is event-driven.* Static form carries identity; idle surfaces stay still.
  - **Frequency Tax:** Higher-frequency actions get less spectacle; destructive confirms demand clarity and zero theater.
  - **One Hero at a Time:** Only one surface claims visual attention simultaneously; secondary layers recede.
  - **Dual-Backdrop Law (mandatory for wallpaper-facing overlays):** Test **2 contrasting wallpapers × 2 states** — empty live `skwd` (wallpaper + bar + lyrics) AND dense dark Tern window — statically right at C1.
  - **Wayland Behind-Window Limit:** Wayland clients cannot sample pixels behind them; never fake behind-window refraction with muddy drop shadows bleeding over code.
  - **Diegetic Integration:** On wallpapered shells, chrome emerges from surface optics and composition — reject generic web-card defaults and foreign object metaphors disconnected from the wallpaper.
  - **Personal Dark-Only + Breather Default:** Owner's personal Linux desktop surfaces are **dark-only** (never pitch light themes for personal Hyprland/Quickshell/Tern unless explicitly asked), using selective breather transparency (~15% wallpaper peek or frameless blurred stage) rather than opaque floating cards.
- **Live-Desktop Rollout Safety Gate:** Before claiming a personal Linux UI change done, verify live-cutover activation (single managed include, zero shadow/worktree drift) and confirm zero collateral regressions on sibling surfaces (Zen, Satty, Tray/Bar, Hyprland binds).
