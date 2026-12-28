# Personal Native Concept Packs (C1/C2/C3)

Load **only** for personal native C1/C2 creative exploration (Tern, Quickshell/Noctalia, Hyprland, Qt, Android, TUI) alongside `references/native.md` and `references/concept-packs.md`. Never load on work-repo web tasks. Reference catalog: `~/storage/projects/design/wiki/references/native-creative-atlas.md`.

## 1. Three-Direction Divergence Contract (C1/C2)

- **`A — Evolution`:** Push the existing product language to its architectural peak.
- **`B — Recomposition`:** Change spatial topology — how the surface occupies, anchors, and reveals space.
- **`C — Wildcard`:** Invent a different instrument (never a louder skin) grounded in one physical, architectural, or informational principle.
- **Structural axis rule:** Directions must differ on **>= 2 structural axes** (`silhouette`, `spatial topology`, `material/optical mechanism`, `typography`, `kinetic signature`, `disclosure model`). *Color, glow, blur, particles, and glitch do NOT count. Three glass panels in different colors = failure.*

## 2. Anti-Kitsch Wildcard Rules & Subtraction Test

- Borrow operating principles from references, never decorative costume.
- Every prominent element must communicate state, hierarchy, spatial relationship, or silhouette.
- Use **one dominant visual mechanism**; keep supporting details strictly subordinate.
- **Reject:** fake telemetry, meaningless scales, decorative crosshairs, invented labels, ornamental HUD noise.
- **Subtraction test:** Disable motion, shaders, and accent color — the direction must stay distinctive, legible, and useful on a still frame. If describable only through effects, restart from geometry.

## 3. Hypothesis-Driven Prototype Medium

Test **both** the **400ms transition moment** AND the **8-hour resting state** in the cheapest honest medium:

| Hypothesis Under Test | Prototype Medium |
|---|---|
| Composition, silhouette, spatial topology | HTML / Canvas2D |
| Procedural material, optics, light response | WebGL2 |
| Existing `.qsb` shader, OSD, layer-shell chrome | QML in `desktop-sandbox` |
| Hyprland window/workspace transitions & framing | Nested Hyprland |
| Tern GPU rendering, text layout, WGSL shaders | Native Rust / WGSL |

## 4. Cost, Efficiency & Polish Guardrails

- **Topology-Before-Texture Stop-Loss:** Lock spatial topology, silhouette, and edge-anchoring first in cheap geometry before running shader/image passes — ban blind 5–10-round shotgun generation loops and multi-app showcase collages (**Single-Surface Concept Rule**: show one coherent target surface per concept).
- **Ban QHD 60fps MP4 renders in C1:** Validate the metaphor first on lightweight static frames or interactive Canvas2D/WebGL2 before recording motion.
- **Inspection resolution split:** Use **contact sheets (`2×3` / `4×2`)** for C1 selection to avoid context-window image bloat; switch to **1:1 original crops** for C3 polish so seam and typography defects cannot hide.
- **Mandatory C3 Visual-Defect Polish Pass:** Before shipping, audit seam/crop collisions, bright-zone label contrast, active/search/empty state balance, and 2-wallpaper switch resilience (Dual-Backdrop Law from `references/native.md`).
- **C3 Concept-to-Runtime Parity Gate:** Never silently downgrade an approved concept's silhouette, material kinship, or bar/edge joinery into a flat stock box during implementation; if a native constraint blocks a visual mechanic, stop and report the exact delta before simplifying.

## 5. Five-Axis Native Eval Rubric

Score each axis `0–4`. **Pass:** `>= 16/20`, no axis `< 3`. Any Engineering Invariant breach (Levels 1–3) = **auto-fail**.

1. **Compositional integration** with host environment (wallpaper, bar, lyrics, adjacent windows).
2. **Signature recognizability without effects** (passes Subtraction test).
3. **Legibility & workspace preservation** (text contrast, zero code/content bleed or occlusion).
4. **Resilience across wallpaper & state switches** (light/dark backdrops, active/search/empty states).
5. **Motion & visual-polish fidelity** (event-driven kinetics, crisp seams, physical-pixel alignment).
