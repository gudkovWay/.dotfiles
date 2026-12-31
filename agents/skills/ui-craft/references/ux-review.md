# UX Review Mode (`stage: review`) — Cross-Harness Protocol

Strictly **read-only** (`authority: false`): no code edits, no unauthorized `wt ui` dev servers, no case recording. Trigger on `ui-craft review`, `UX review`, `проверь UX`, `UX аудит`, or `stage: review`. **Exempt:** bounded fixes (`Object → delta → boundary`) and `p2p-frontend` Tier-0 copy/padding/logic tweaks.

## Disjoint Skill Boundaries

| Concern | Owner | Notes |
|---|---|---|
| Focus traps, dual inputs, scroll/overflow, hierarchy, forms, states, competitive UX patterns | **`ui-craft review`** | This file (`references/ux-review.md`); cross-harness AGY & OMP |
| Frame budget, jank, memory, profiling, invariant performance | **`plumb`** | Never mix perf tuning into UX review |
| Isolated Wayland capture / headless render transport | **`desktop-sandbox` / `wt ui`** | Capture transport only, never UX rubric |
| Tier-1 code, money logic, API contracts, final PR/MR review | **`wt finalize`** | Runs strictly **downstream** of UX review |
| Personal Linux desktop shortcuts, chord maps, focus traversal | **`references/native.md`** | Personal Linux scope only; never work/client repos |

## Step 1 — Scope & Authority Gate

1. Resolve repository mode via `~/.config/agents/work_repos.py::find_repo_for_path` (handles linked worktrees): **Work DS-Strict** (`p2p-frontend`, `ecom-frontend`), **Work Brand-Bounded**, **Work Documentation**, or **Personal Evolve / Native**.
2. Fix **1–3 critical JTBD flows** (user goal + observable completion criterion) and the exact surface/viewport scope before inspecting artifacts.
3. Enforce Authority Levels 1–4 (`SKILL.md` §2): correctness, owner direction, product contract, and approved product language always outrank external pattern references.

## Step 2 — 3-Layer Evidence & Minimum Fail-Closed Bar

- **No mock substitution (fail-closed):** Pre-code concept GIFs, static HTML mockups, or Storybook stubs NEVER qualify as post-implementation visual proof.
- **4 Mechanical L0 Source Greps (`source-observed`, cite exact `file:line`):**
  1. **Input & focus traps:** competing visible text inputs (`textarea` / text `input`), ancestor `PointerDown`/click handlers stealing focus, or custom carets rendered outside true DOM/native focus.
  2. **Scroll & overflow cascade:** higher-specificity `overflow: hidden` overriding `overflow-x: auto`, primary/control actions trapped inside a horizontally scrolling track instead of pinned outside, or missing vertical-wheel (`delta.y`) → horizontal scroll (`scroll_x`) redirect on chip/tab strips.
  3. **Prompt/form serialization safety:** prefix/quote/chip insertions breaking leading `/command` parsing at index 0, inconsistent decimal separators (`.` vs `,`), or confirmation payloads dropping fields (such as comments/memos).
  4. **Lifecycle cleanup & input parity:** stale selection/surface keys or orphaned badges surviving reset/`/new`/submit, and desktop hover-only affordances (e.g. chip `×`) lacking touch/Android parity.
- **Hostile-Fixture Minimum (`render-observed`, ≥3 stress states):**
  1. **Overflow / Density:** `N ≥ 6` chips/items, 64-char hash or long unbroken ID, long Cyrillic labels, narrow `390px` / split-pane width.
  2. **Active / Error / Empty:** open inline reply/edit state, validation error state, and post-filter empty state.
  3. **Real Input / Focus / Zoom:** actual click-and-type interaction (not synthetic programmatic focus alone), HiDPI zoom (`zoom > 1.0`, checking unit mismatch), and confirmation read-back.
- **Live Sibling Parity:** In mature products (**Work DS-Strict**, **Personal Evolve**), inspect **1–2 live sibling screens** before critiquing toolbars, tab strips, filter placement, or row click/action conventions.
- **Layer-to-Claim Gate & Coverage Ledger:**
  - Tag every finding with its highest proven layer: `source-observed`, `render-observed`, or `runtime-verified`.
  - Interactive defects lacking L0 source evidence OR runtime proof MUST stay **`hypothesis`** — never promote an unverified visual guess to `P0/P1`.
  - Every review ends with an explicit coverage ledger: `inspected_states` vs `unexercised_states (blind_spots)`.

## Step 3 — Tiered Pattern Benchmarking (`L0 → L1/L2 → L3`) & Citation Gate

1. **`L0` (Always first, offline):** Source greps + hostile-fixture captures + `node $HOME/.agents/skills/ui-craft/scripts/ui-check.mjs <target> --ux --json` (advisory UX DOM heuristics without altering exit codes). Close mechanical bugs without network calls.
2. **`L1/L2` (Local-first):** Query `ai ask --store design`, `~/storage/projects/design/wiki/anti-patterns/`, and offline `refero-query.py` (`search-flows` / `get-flow` across 13.7k UX flows) to ground interaction archetypes.
3. **`L3` (Gated live web):** Run `search_web` **ONLY** on an explicit owner benchmark ask or an unresolved interaction archetype. Limit to **≤2–3 sanitized archetype queries** formatted as:
   `[Surface Archetype] + [Interaction Mechanism] + [Edge Constraint] + [WAI-ARIA APG / Baymard / NN/g / reference products]`
   **Strict sanitization:** ZERO work repo names, client brands, internal URLs, routes, or DTO field names in web queries.
4. **Anti-Hallucination Citation Gate:** Tag every external pattern claim:
   - `local-inspected`: verified in `design/wiki/` or an actually inspected Refero UUID/flow (never `url_only`).
   - `web-cited`: URL fetched and read in the current session.
   - `heuristic-unverified`: reasoned UX heuristic — NEVER claim "Product X currently does Y" from memory.

## Work DS-Strict: 3-Gate Filter & 7-Point Dense-Ops / Fintech Checklist

Applies to `p2p-frontend`, `ecom-frontend`, and any DS-Strict work repo.

**3-Gate Filter (every `P0`/`P1` recommendation MUST pass all 3):**
1. **Native Primitive Gate:** Fix uses existing `Shadcn*` / `common-layer` primitives and Payscrow semantic tokens + radii only.
2. **Product Convention Parity Gate:** Fix aligns with inspected live sibling screens (tabs, filter side, row click vs action buttons).
3. **No-Invention Gate (`p2p-code.md §2`):** No invented columns, filters, endpoints, or new DS tokens. Ideas needing new tokens/scope drop or move to **Track B (`scope-gated`)**.

**7-Point Dense-Ops / Fintech Checklist:**
1. **Action/CTA hierarchy & section-scoped Save/Cancel:** Keep Save/Cancel scoped to the edited section (never detached in an outer card header); prevent secondary actions (e.g., "Re-run") from visually overpowering primary decisions.
2. **Affordance clarity:** Interactive icon triggers (e.g., swap `⇄`) require real button chrome; 64-char hashes and Run/Verdict IDs get `<CopyIcon>`; removable chips/files expose explicit 1-click `×`.
3. **390px responsive parity:** No rigid 2-column squeeze (`grid-cols-2` breaking names into 4+ lines), no nested scroll trapping inputs, and no floating widget occlusion.
4. **Single `ResponsiveModal` multi-step:** Use one multi-step `ResponsiveModal` — never stack a second modal on top of an open modal.
5. **Money, direction & confirmation safety:** Consistent decimal separator (`.` vs `,`), `tabular-nums`, signed `-`/`+` directional tints on source/destination cards, high-contrast ack checkbox, comment/memo read-back in confirm step, no automation bias or noisy blue `<CopyIcon>` clusters stealing focus from the transfer amount.
6. **Form & filter ergonomics:** Touched-field validation, zero floating-label/error-text collision or duplicate footer errors, and actionable post-filter empty states with a visible "Reset filters" control.
7. **Migration vs redesign cell IA integrity:** Swapping wrappers (`TheTable` → `TheTableNext`) without improving cell hierarchy/IA is a migration, not a redesign.

## Step 4 — Dual-Track Output & Constrained Blind Critic

Emit two strictly separated tracks (plus the Coverage Ledger):

### Track A — Defects (Blocking / Actionable, `≤5` total; `0` = legal PASS; max 1 pass per SHA)
- **`P0-Blocker`:** Broken flow, focus trap / dual caret, command/data loss, broken 390px layout, WCAG contrast failure, unsafe money confirmation.
- **`P1-Friction`:** Inverted CTA hierarchy, modal-on-modal, dead horizontal scroll, missing `<CopyIcon>` on debug/hash IDs, dead-end empty state, sibling convention drift.
- **Banned in Track A:** Standalone `P2-Polish` items and adjective-only critiques ("feels cramped/dated/busy") without a concrete failure mechanism + evidence tag (`source-observed` / `render-observed` / `runtime-verified`).

### Track B — Proactive UX Opportunities (`≤3` max; `0` = legal; strictly non-blocking opt-in)
- Labels **`Ergonomic Upgrade`** or **`Delighter`** only (NEVER label "Must-Be Gap" — avoids provoking unrequested feature invention).
- Required chain: `Observed Pattern [citation tag] → Why It Works → Constraint Check → Proposal` + `Effort (S | M | L)` + `Contract Fit (within-ds | scope-gated)`.
- **Never auto-implemented in work repos** without explicit owner selection.

### Constrained Blind Critic (Self-Contained for AGY & OMP)
- **Contract:** Spawn **at most 1** read-only child agent (`authority: false`, `reasoning <= high`, **90s cap**, **≤5 defects**).
- **Blind-input hygiene:** Pass **only** (1) JTBD flows, (2) DS/product contract summary, (3) post-implementation captures (desktop + narrow/hostile states), and (4) L0 source diff / `ui-check.mjs --ux` report. **Strip all author rationale, excuses, and self-grades** so the critic cannot inherit confirmation bias.
- **Closure rule:** A critic finding closes **only** with an updated code diff or post-fix capture proving resolution — never by verbal rebuttal alone.
- **Authorization:** Pre-authorized on (a) explicit owner `ui-craft review` / `/ux-review` requests, or (b) brand-new interactive sub-inputs / overlays added inside existing high-use surfaces (e.g., inline reply composer, multi-step modal). Strictly **0 subagents** on Tier-0 or bounded fixes.

## Output Template (Compact, Copy-Ready)

```markdown
### Scope & JTBD
- Repo / Mode: <repo> (<Work DS-Strict | Brand-Bounded | Personal Native | ...>)
- Critical JTBD flows: (1) ... (2) ...
- Sibling parity checked: <screen/file or N/A>

### Track A — Defects (0–5, PASS if 0)
1. **[P0-Blocker | P1-Friction]** <Failure mechanism> — `<source-observed | render-observed | runtime-verified>` (`file:line` / capture) · DS-Strict 3-Gate: pass
   - Fix direction: <concrete minimal fix within contract>

### Track B — Proactive UX Opportunities (0–3, opt-in)
1. **[Ergonomic Upgrade | Delighter]** <Title> · Effort: `S|M|L` · Contract Fit: `within-ds | scope-gated`
   - Observed Pattern [`local-inspected | web-cited | heuristic-unverified`] → Why It Works → Constraint Check → Proposal

### Coverage Ledger
- `inspected_states`: <desktop/390px, hostile states, L0 greps, `ui-check.mjs --ux`, blind critic (yes/no)>
- `unexercised_states (blind_spots)`: <any state/viewport/interaction not exercised; hypotheses stay here>
```
