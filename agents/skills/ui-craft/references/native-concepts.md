# Personal Native Concepts (C1/C2 Exploration & Refinement)

Load **only** for personal native C1/C2 exploration or refinement (Tern, Quickshell/Noctalia, Hyprland, Qt, Android, TUI) alongside `references/native.md` and `references/concept-packs.md`. Never load on work-repo web tasks.

## 1. Content & Proportion First

- Lock minimal truthful content, grouping, and tight **content-sized proportions** before choosing material, shaders, or accents (never stretch sparse items across a full QHD/ultrawide viewport).
- Keep one coherent target surface per concept; every visible element must earn its place through task clarity, hierarchy, or real state — zero leaked plumbing, invented subtitles, or decorative HUD noise.

## 2. Exploration vs Refinement Split

- **Exploration (before architecture is chosen):** Optional `A / B / C` divergence (`Evolution`, `Recomposition`, `Wildcard`) differs on real structural axes (layout, anchoring, disclosure, or interaction model — not cosmetic color swaps). Do not force an arbitrary physical metaphor when a cleaner native instrument fits the job.
- **Refinement (once the owner selects an architecture):** **Stop inventing new directions.** Refine proportions, rhythm, and material of **one** composition against a **clean dark control baseline** — if an effect loses to the clean baseline, cut the effect.
- **Diagnostic Subtraction (not an exam):** Remove one doubtful element at a time and check whether the real interface improves; never build a fake alternate monochrome design.

## 3. Lean Prototype Medium

Follow **topology-before-texture** (lock proportions and silhouette in cheap geometry before shaders) and **ban heavy video/MP4 renders in C1**. Choose the cheapest honest medium for the hypothesis under test:

| Hypothesis Under Test | Medium |
|---|---|
| Composition, proportions, spatial topology | HTML / Canvas2D |
| Procedural material, optics, light response | WebGL2 |
| Layer-shell chrome, OSD, existing `.qsb` shader | QML in `desktop-sandbox` |
| Hyprland transitions & framing / Tern WGSL rendering | Nested Hyprland / Native Rust+WGSL |

## 4. Defect-First Inspection & Blind Review

- **Inspection order:** Inspect a **1:1 full-resolution surface crop FIRST** (edges, corners, text over surface, color cleanliness), then full-screen desktop context or a compact contact sheet.
- **Zero-score blind review:** Give the read-only critic **only** the 1-sentence job + 1:1 crop + full-screen context (no rubric, no code, no author rationale) and run a **2-pass Defect Veto**:
  - *Pass 1:* "What looks cheap, muddy, accidental, or disproportionate FIRST? Allowed verdict: NONE."
  - *Pass 2:* "What slows the job or is unnecessary?"
