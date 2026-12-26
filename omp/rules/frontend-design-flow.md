---
alwaysApply: false
description: "Web UI in OMP: sequence ui-craft + design-taste-frontend, enforce artifact isolation, browser API and verification boundaries."
---

# Web UI in OMP · Harness Adapter

Applies to designing, building, redesigning, or restyling websites and web-app screens in OMP.
Does **not** trigger for backend work, prose/comment-only edits, pure data/config/logic fixes (`.ts`/`.js`/JSON maps, allowlists, API plumbing without template/style/layout edits covered by native unit tests), native desktop work, or skill discussions.
Review-only requests stay strictly read-only.
For pure data/config/logic fixes, do **not** read `design-taste-frontend`/`app-screens.md` and do **not** launch `wt ui` dev servers unless the owner explicitly asks for visual/browser verification.

## 1. Sequencing & Shared Design Contract

1. Load **`skill://ui-craft`** first as the single source of truth for Hard Gate, 11-axis Context Resolution, 9-level Authority Hierarchy, Bounded-Fix Invariant (`references/redesign-and-recovery.md`), Redesign Matrix (`region / before / reference / delta / preserved / after / status`), Concept Packs (`references/concept-packs.md`), and Web Conflict Precedence (`references/web.md`).
2. For non-bounded web implementation or visual redesigns, load **`skill://design-taste-frontend`** next as the art-direction and Anti-Slop filter (installed root: `~/.omp/agent/skills/design-taste-frontend/`; read its `SKILL.md` directly if discovery has not refreshed).
3. For application screens, take Taste's `references/app-screens.md` branch instead of landing-page rules.
4. **Skip Taste entirely for bounded fixes.** Do not apply Concept Pack multi-state/GIF scope to routine implementation unless redesign concepts are explicitly requested.
5. Under `skill://ui-craft` Authority Levels 1–4, current owner direction and product contracts outrank Taste's taste-only bans (glass, violet, dark-slate grounds, hairlines, automatic counts of images/animations/widgets) and never allow Taste's sample-data invitation to fabricate production facts.

## 2. Upstream Immutability & Helper Isolation

- **Upstream Taste stays unmodified:** never edit files inside `omp/skills/design-taste-frontend/` (pinned SHA-256 manifest in `~/.omp/agent/skills/design-taste-frontend/INSTALLATION.json`).
- Re-review helpers before use and after updates; installation is not permission to run browser, model, or network workloads.
- Taste helpers live at `~/.omp/agent/skills/design-taste-frontend/scripts/{draw,assets,lint,inspect,scenes}.mjs` — never assume a relative `scripts/` path belongs to the target repo.
- Put direction sheets/specs under `<worktree>/.superpowers/specs/`, inspection/audit notes under `.superpowers/research/`, and agent-only media/Refero downloads under `.superpowers/assets/`.
- Ensure local ignore before writing scratch; never modify project `.gitignore` and never create root `.taste-skill/` or unrequested `DESIGN.md` / audit folders.
- For `draw.mjs`, pass `--out <worktree>/.superpowers/specs/taste` and set `TASTE_SKILL_HISTORY=<worktree>/.superpowers/specs/taste/history.json` (never write to `~/.taste-skill/`).
- For other helpers, use verified output flags or an isolated cwd under `.superpowers/` with absolute input paths, and keep browser profiles inside a unique owned `TASTE_SKILL_TMP` directory.

## 3. Browser Driving, Previews & Verification

- Read **`help://eval/browser`** once before browser driving: its direct helpers and raw page context are **not** Playwright (do not assume `getByRole`, mixed role/CSS selectors, or array-shaped diagnostics; execute DOM predicates in page context).
- After navigation, rerender, or an action error, re-observe and scope selectors to the current dialog/state before acting again; capture the settled final frame within the owned runtime window without blind retries.
- Before claiming a preview serves your changes, confirm its owned readiness, actual URL, worktree/source identity, and expiry.
- Follow `skill://repository-testing`, `rule://testing-policy`, and `rule://heavy-jobs-resource-guard`; Taste diagnostics never replace native regressions/typecheck or authorize an extra dev server.
- Keep OMP `wt ui` dark-mode capture defaults unless light captures are explicitly requested (distinct from product light/dark design policy in `skill://ui-craft`).
- Finish by checking the authorized UI at desktop and narrow widths, exercising changed actions/states, and recording concrete evidence plus explicit design exceptions.
- Report unavailable or skipped checks honestly as `blocked / unverified`, never `PASS`; a Taste measurement is diagnostic, never proof of accessibility or runtime behavior.

Self-check: `ui-craft` resolved mode/authority first; Taste informed non-bounded web direction without overriding product contracts; scratch stayed inside `.superpowers/`; verification claims match exercised surfaces.
