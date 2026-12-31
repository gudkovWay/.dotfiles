# Native Platforms: Tern GPU, Linux Shells, Qt, Android & TUI

Never import web DOM/CSS assumptions (hover-only cues, arbitrary pixel boxes, browser-only layout math) onto native surfaces. Check live config and product passports (`~/storage/projects/design/wiki/products/`) before proposing changes.

## 1. Tern Desktop (`stencil_ui` / Rust / WGSL)

- **Authoritative sources first:** Inspect `~/.config/tern/settings.json`, current `stencil_ui` source, and `wiki/products/tern.md` (live config/source wins on drift).
- **Reuse existing GPU primitives:** Prefer Tern's `lib/effects` shaders (`perimeter-gradient()`, `flux()`, `color-field()`, `omp-intro()`, `-stencil-text-effect`, `-stencil-follow`, `-stencil-island`) over ad-hoc hacks.
- **Zero-latency power paths (`M01`):** Command palette, pane focus switch, tab switch, and keyboard navigation execute at `0ms`. Reserve short springs for spatial drag-reorder, collapsing drawers, and status/toasts.
- **Analytical damped harmonic oscillator (`derived` L3):** Closed-form `(x(t), v(t))` is refresh-rate independent and retargetable mid-flight (`M03`) via `(x_now - target_new, v_now)`. For critical damping (`ζ = 1`), `x(t) = e^(-ω₀t)(x₀ + (v₀ + ω₀x₀)t)`; stop ticking GPU redraws once `|x| < 0.5px` and `|v| < 0.5px/s` so idle windows burn zero GPU cycles. Never rewrite a working solver without measuring a real defect.
- **HiDPI, shaders & focus:** Render 1px rims in physical pixels (`1.0 / scale_factor`), follow `M12` (no nested glass-on-glass; one shared backdrop pass per overlay), provide a static reduced-motion fallback, and prioritize explicit focus ownership and minimal dirty-region invalidation.

## 2. Linux Wayland Shells (Quickshell / Noctalia) & Native Qt

- **Passport & memory:** Check `wiki/products/linux-shell.md` for live shell surfaces and RAM budgets (e.g., QML image `sourceSize` decode discipline).
- **Personal Linux keyboard & focus contract** (owner's personal Linux desktop/interfaces ONLY — **never** apply to `p2p-frontend` or any work/client/product repo; effects, reloads, and restarts stay owner-gated):
  1. **Read deployed binds & handlers first:** Inspect live compositor binds (`mainMod`), deployed plugin `capture_keys` + `onKey`/handler (e.g., `~/.config/hypr/noctalia-plugins/...`, never trusting comments, help text, or authored packaging copies), and TUI handlers with exact `file:line`. Unknown stays `unknown`, proposed chords are tagged `proposed`, and existing bindings are never remapped or redundantly aliased.
  2. **Check capture↔handler parity:** A captured chord without a handler branch is swallowed; a handler without capture is unreachable; a host may grab before a panel sees it. Count static bindings as `source-observed` at most — never `implemented` without runtime proof.
  3. **Separate `focused`, `active`, `playing`, and `hover`:** Passive desktop surfaces (bar, dock, widget, shell overview) are **never** drawn focused — no focus rings, no Tab/Enter local footers, no keyboard grab. Every focused state names exactly one owner, focus enter/leave/restore, and held-key repeat lifecycle.
  4. **RU-layout twins, modal stack & global allowlist:** Separate browse navigation from text modes, record physical key + non-Latin (RU) layout twins explicitly, order the modal stack, and name the explicit global allowlist of chords that still reach the host/compositor while a modal, panel, or text mode is open.
- **Compositor & layer-shell safety:** Verify layer (`top`/`overlay`/`background`), exclusive zones, keyboard interactivity (`None`/`OnDemand`/`Exclusive`), and multi-monitor/DPMS wake recovery. Never steal global focus on passive status updates; Wayland clients cannot sample pixels behind them.
- **Native Qt apps** (e.g., AyuGram `Obsidian Stealth`): Respect toolkit themes (`config/ayugram-stealth/design.json`), HiDPI scaling, native scrollbars/selection, and platform key bindings rather than re-skinning Qt into a web mockup.

## 3. Android APK (`so.stencil.tern` / Canvas / WindowManager / Compose)

- **Hit targets & ergonomics:** Target **`48×48dp` minimum touch area** (padded bounds acceptable for smaller glyphs), `>= 8dp` separation between safe and destructive actions, frequent controls in the lower thumb zone, and strict `WindowInsets` / IME insets.
- **Spatial vs effects springs (`M05`):** Critically damped (`DampingRatioNoBouncy = 1.0f`) by default for button-triggered spatial motion, or mildly underdamped (`0.75–0.85f`) only when carrying gesture momentum; keep alpha/color/numeric transitions non-overshooting.
- **1:1 direct touch & nested scroll (`M02`, `M11`):** Snap directly while dragging (`snapTo`), hand off `VelocityTracker` velocity on lift, derive scrim alpha from sheet progress, and disambiguate inner scroll (`!canScrollBackward` + short cooldown).
- **Blur, battery & lifecycle:** Use API 31+ backdrop blur only on floating controls with a **fail-closed opaque fallback** (API < 31, Reduce Transparency, Battery Saver). Teardown animators/observers/biometrics on `ACTION_SCREEN_OFF`, detach, and backgrounding; collapse spatial motion when `ANIMATOR_DURATION_SCALE == 0f`.
- **Safe APK deployment:** Follow `tern-android-deploy` before any `adb install`, rebuild, or pairing work so app data and paired host keys are never wiped.

## 4. Terminal User Interfaces (TUI — Rust `ratatui` / CLI)

- **Cell-first & Unicode:** Design in integer cells (`cols × rows`), handle `SIGWINCH` resizes with explicit truncation and zero panic, and account for wide CJK/emoji/Nerd Font/combining glyphs (`len(str) != display_width`).
- **Palette degradation:** Verify legibility across truecolor, 256-color, and 16-color ANSI plus both dark and light terminals (e.g., Nibelung Dark & Light).
- **Keyboard & truthful async:** Keep every action keyboard-reachable with explicit mode/focus indicators, predictable `Esc`/back, and a non-blocking render/I/O loop without flicker.

## 5. Hyprland Compositor

- **Source & coexistence:** Inspect `~/storage/projects/design/wiki/products/hyprland.md` and `wiki/products/desktop-ecosystem.md` before tuning compositor motion, borders, or framing. Respect active framing scripts and exclusive shell zones (bar, lyrics/dock, OSD, notifications) so transitions never clip layer-shell surfaces or fight shell-owned state.

## 6. Personal Native Craft & Coexistence

For personal native C1/C2 exploration or refinement, load `references/native-concepts.md` (open `wiki/references/native-creative-atlas.md` only on demand when implementing an already-chosen shader/effect).

- **Untouchable engineering invariants (Levels 1–3):** `0ms` power paths, focus truthfulness, untouched wallpaper pixels, and RAM/GPU/idle budgets.
- **Identity ≠ implementation accidents:** Stock defaults (CachyOS borders, generic card templates) are not approved product language (*Existing ≠ approved*).
- **Content before chrome:** Start from the smallest truthful set of information and actions needed for the task; establish grouping, proportions, and reading rhythm before designing the surrounding surface. Decorative ambition must never expand product scope or leak plumbing, badges, or subtitles.
- **Primary-scene first:** Design for the intended primary scene; test other relevant backdrops strictly for actual legibility or occlusion failures — a stress-test backdrop must never dictate the primary visual language.
- **Personal desktop preferences & material honesty:** Owner's personal Linux desktop is **dark-only** (unless explicitly asked); wallpaper pixels stay untouched; wallpaper interaction is an artistic option, never a mandate. When using translucent glass over colorful photography, preserve chroma and luminosity separation (`blur` + saturation boost + luminosity-stabilized dark tint + crisp 1px rim) instead of naively darkening blurred wallpaper into grey-brown mud.
- **Restraint heuristics:** *Frequency Tax* (higher-frequency actions get less spectacle; destructive confirms demand clarity and zero theater) and *One Hero at a Time* (one surface claims visual attention while secondary layers recede; idle surfaces stay still).
- **Live-Desktop Rollout Safety Gate (authorized delivery only — never C1/C2 ideation):** Before claiming a shipped personal Linux UI change done, verify live-cutover activation (single managed include, zero shadow/worktree drift) and zero collateral regressions on sibling surfaces (Zen, Satty, Tray/Bar, Hyprland binds).
