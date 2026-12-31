---
name: ui-craft
description: Use for UI/UX design, UX review/audit ("ui-craft review", "UX review", "UX audit", "проверь UX"), bounded UI fixes, visual redesigns, web marketing/docs, interactive concept packs, motion & micro-interactions, Linux shells, native desktop/Android, TUI, and AI/agentic interfaces, or when the owner escalates visual quality ("выглядит хуёво", "переделай красиво", "глянь рефы"). Cross-harness protocol for AGY and OMP.
---

# UI Craft · Cross-Harness Design Protocol

Unified decision sequence for Web, Desktop (`Tern`/`stencil_ui`/WGSL, Qt/QML), Linux Shells (Quickshell/Noctalia), Android, TUI, and AI/Agentic overlays.

## Hard Gate (Before Any Visual Choice)

1. Identify the real product, surface, and task before picking any visual style.
2. Determine the allowed scope of change independently of desired expressiveness.
3. Never sacrifice existing behavior, data truth, permissions, money logic, or accessibility for aesthetics.
4. Review-only requests stay strictly read-only: no edits, no dev servers, no case recording.

## 1. Context Resolution (11 Axes → Brief)

Extract from source code, live screens, product passport, and request (do not ask 11 questions; **unknown ≠ permission to invent**):
`ownership`, `stage`, `product`, `domain`, `audience`, `job`, `risk`, `surface`, `density`, `identity`, `constraints`.

- **Bounded fix fast-path:** `Object → requested delta → visible boundary → preserved behavior → verification state`. Skip UX review subagents, concept packs, and external network lookups.
- **Exit gate:** Name what the user tries to do, why the visual language fits, what is preserved, what visibly changes, and what observation proves success. "Modern/clean/premium" does not pass.

## 2. Unified Authority Hierarchy (9 Levels)

Resolves taste vs system conflicts (design authority only; never overrides harness/security rules):

1. **Correctness:** safety, permissions, privacy, money, WCAG accessibility, truthful data.
2. **Current owner direction:** explicit active request within authorized boundaries.
3. **Product contract:** mandatory DS, brand boundaries, API, architectural invariants.
4. **Approved product language:** established, accepted UI of the target product.
5. **Approved transferable cases:** relevant verified cases from `design/wiki/cases/`.
6. **Platform conventions:** native input, focus, touch, IME, lifecycle expectations.
7. **Wiki primitives & research:** mechanics, evidence-tiered observations and ranges.
8. **External references & heuristics:** visual hypotheses and comparative critiques.
9. **Model preference:** agent's own aesthetic preference.

Newer components are not authoritative merely for being newer.

## 3. Mode Routing & Progressive Disclosure

Resolve work repos via `~/.config/agents/work_repos.py::find_repo_for_path` (handles linked worktrees; no second registry):
- `p2p-frontend`, `ecom-frontend` → **Work DS-Strict** (for `p2p-frontend`, `agent-override/rules/p2p-code.md` is authoritative).
- `landing-luckypay`, `landing-payscrow` → **Work Brand-Bounded** (compositional freedom inside brand contract; no rebranding).
- `p2p-docs` → **Work Documentation** (readability, navigation, code examples).
- Personal mature products → **Evolve / Native Craft**; Greenfield / Editorial → **Art Direction**; AI/Agentic → **Trust-Critical Overlay**.

Load **only** the reference file(s) required for the active task (`agents/skills/ui-craft/references/`):

| Reference File | Load When |
|---|---|
| `references/contexts.md` | Filling 11-axis Brief, resolving product/repo mode, or designing AI/Agentic dual state machines |
| `references/foundations.md` | Checking typography, OKLCH/WCAG/APCA contrast, concentric geometry, states, 12 Motion Laws, Anti-Slop |
| `references/web.md` | Building Web apps, landings, docs, AI web, Vue/Nuxt/React stacks, 2026 CSS baseline |
| `references/native.md` | Building Tern (`stencil_ui`/WGSL), Quickshell/Noctalia (+ personal Linux keyboard/focus), Qt, Android APK, or TUI |
| `references/native-concepts.md` | Personal native C1/C2 exploration or refinement only (never work-repo web packs) |
| `references/ux-review.md` | Running `ui-craft review` / `UX review` / `stage: review` (read-only audit, L0 greps, benchmarking, Blind Critic) |
| `references/redesign-and-recovery.md` | Running bounded fixes, full redesign matrix, dense-ops playbooks, or Visual Recovery Loop |
| `references/concept-packs.md` | Building C1/C2/C3 interactive concept packs, N-up comparisons, C1 image-heavy art direction (§5), or motion prototypes |
| `references/knowledge.md` | Querying `ai ask --store design`, `design/wiki/`, `design/web/INDEX.md`, Refero CLI, or recording cases |

## 4. Research & Direction

- **L1 local discovery first:** For any non-trivial UI, motion, or redesign task, load `references/knowledge.md` and run L1 local discovery (`ai ask --store design`, or direct `wiki/INDEX.md` + `web/INDEX.md` fallback) before external lookups.
- **Escalation expands investigation, never authorization.** Escalating quality never grants permission to refactor out-of-scope repos, invent controls, or bypass work-repo gates.
- Pick **one primary reference direction**; synthesize mechanics via `borrow → why → reject → adapt → verify`, never average conflicting styles into mush.
- Keep design, implementation, memory, and image generation separate (one-way image-gen call only when needed).
- Never require live network, Refero, or RAG for routine fixes; if offline/unavailable, fall back cleanly to local `wiki/INDEX.md` and `web/INDEX.md`.

## 5. Execution & Visual Recovery

- **Global theme rule:** Light or dark is decided by the product and task — never force global dark-first, glass-first, or minimalism-first. (Keep harness `wt ui` dark capture default separate from product theme policy.)
- **Bounded fix:** Touch only the requested boundary; compare before/after on the same route, fixture, viewport, theme, and state.
- **Redesign:** Complete the `region / before / reference / delta / preserved / after / status` matrix; component renames without visible delta are migrations, not redesigns.
- **After two misses:** Stop cosmetic tweaks; run the 7-step Visual Recovery Loop (`Freeze → Diagnose → Classify → Retrieve → Commit → Compare → Accept/Reject`) using **1 read-only blind critic** per `delegation-pipeline.md` (screenshots + brief + deterministic `ui-check.mjs` report without author rationale; `authority: false`, reasoning `<= high`, under authorized scope/opt-in — never unprompted `/swarm`).

## 6. Verification & Two-Way Cases Loop

- Visually inspect every captured PNG (and GIF/MP4 keyframes) using the available image reader before reporting; deliver images as clickable `[name.png](file:///abs/path)` links (never auto-open via `tern open`).
- **No mock substitution (fail-closed):** Pre-code concept GIFs or static HTML mockups NEVER count as post-implementation visual proof; always verify actual rendered output after the last code edit.
- Separate static source analysis, screenshots, and interactive runtime proof — never claim click-through from source or pass from `exit 0`.
- **Two-Way Cases Loop:** Record **only** `approved + shipped + non-trivial` solutions (never drafts or chosen-but-unshipped concepts). Personal repos: write case via `design/wiki/cases/README.md`, refresh `INDEX.md`, rebuild `design` store, verify retrieval read-back. Work repos: ask explicit permission first and sanitize strictly.

## 7. Bundled Scripts & Common Failure Modes

- **Bundled scripts:**
  - `$HOME/.agents/skills/ui-craft/scripts/ui-check.mjs`: deterministic dark-mode headless Chromium check (`>= 2` viewports) for WCAG contrast (`>= 4.5:1` / `>= 3:1` large), horizontal overflow, clipped/zero-rect interactive elements, and optional `--check-hex` outside CSS custom properties (`--json` supported; exits non-zero on violations). Run before visual inspection on HTML prototypes/pages.
  - `$HOME/.agents/skills/ui-craft/scripts/refero-query.py`: on-demand local-first Refero CLI (`doctor`, `search-screens`, `get-screen --content`, `similar-screens`, `search-flows`, `get-flow`, `search-styles`, `get-style`, `search-site`, `search-app`, `download-screen --output-dir <abs>`, `catalog`). Pinned MIT `348a042`, local SQLite/styles/flows + private Google Drive ZIP64 Range CAS, UUID-first, explicit absolute `--output-dir` required.
  - `$HOME/.agents/skills/ui-craft/scripts/build-design-index.py`: deterministic generator (`--check` / `--write` / `--allow-removals` / stdout) for `~/storage/projects/design/web/INDEX.md`.
- **Avoid:** running full review/redesign pipelines on a bounded fix; substituting pre-code concept GIFs or HTML mocks for post-implementation renders; inventing fake production data; equating timeout with confirmed failure.
