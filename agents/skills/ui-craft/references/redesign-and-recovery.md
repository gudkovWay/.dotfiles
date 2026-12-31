# Bounded Fixes, Redesign Matrix, Dense-Ops & Visual Recovery

## 1. Bounded-Fix Invariant (Fast Path)

For small spacing, alignment, styling, or control fixes, do **not** run full redesign matrices, concept packs, or external reference lookups:

1. **State the observable contract before editing:**
   ```text
   Object → requested delta → visible boundary → preserved behavior → verification state
   ```
   Example: whole child container shifts right by 8px from parent edge, including selected highlight background — not text alone.
2. **Respect exact distances & existing DS:** Use the owner's stated distance when given; otherwise reuse the design system scale. Never turn a padding or alignment tweak into a redesign.
3. **Preserve scope & distinctions:** Keep distinctions the owner did not ask to remove. Record the criterion in chat or the existing local spec — never a second ledger.
4. **Verify honestly:** Compare before/after on the **same route, fixture, viewport, theme, and state**, inspecting the settled final frame after the **last** relevant edit. For affected control families check background, borders, label/value/placeholder contrast & weight, spacing, and hover/focus/selected/disabled states.
5. **Do not conflate verification signals:** Unit tests and typecheck do not prove geometry or icon readability. CSS viewport, device scale factor, and browser zoom are distinct observations — report any unexercised one as unverified.

## 2. Full Redesign Protocol (`Reference → Before → After`)

1. **Reference selection:** Inspect the owner's already-redesigned screens in the same app/layer first, using supplied references before arbitrary old siblings. Record the chosen reference revision and why it represents the target language. Remember: a component index is navigation, not approval; newer controls are not auto-approved for wider rollout; never roll newer controls back toward legacy styling when asked to align toward the newer direction.
2. **Inspect the full live surface:** Read full tables, cell renderers, filters, row/detail actions, production CSS, and responsive alternatives — not just outer wrapper components. Preserve or tastefully adapt signature product anchors instead of stripping them during cleanup.
3. **Mandatory Redesign Matrix** (add to the existing local spec before editing):
   ```text
   region | before evidence | reference pattern | intended visible delta | preserved behavior | after evidence | status
   ```
   - Cover every requested region; name justified unchanged regions explicitly.
   - For complex tables, inspect **every column**: real contents, primary/secondary hierarchy, grouping/order, widths/alignment, formatters, statuses, links/copy/actions, tooltips, overflow, and mobile detail.
   - Keep required API, permission, and money semantics; do not invent or drop domain columns just to inflate diff size or copy unrelated fields from another screen.
4. **Migration ≠ Redesign:** Renaming `TheTable` → `TheTableNext`, swapping imports, plumbing tokens, or wrapping legacy cells in new chrome is **migration, not redesign**. If rows/columns stay visually unchanged where redesign was requested, the task fails even when tests pass. Conversely, if the target already matches the chosen reference, show evidence and report the scope mismatch instead of shipping a silent no-op. No arbitrary pixel-change or line-count quotas: every delta must visibly improve the named job.
5. **Triple Post-Edit Verification:**
   - **Reference ↔ Result:** visual and token consistency.
   - **Before ↔ Result (delta):** substantive improvement on every matrix row.
   - **Before ↔ Result (parity):** preserved data, actions, permissions, and responsive behavior.
   Inspect actual screenshots and exercise changed actions at desktop and narrow widths. Link every matrix row to source + render/driving evidence. Missing runtime access stays explicitly `blocked / unverified`, never replaced by a static-review score.

## 3. Dense-Ops Operator Task Playbook

Design dense B2B/fintech tables, queues, and split inspectors around six operator jobs:

| Operator Job | Concrete UI Contract |
|---|---|
| **Scan** | Scannable row rhythm, `tabular-nums`, right-aligned money/counts, left-aligned text/statuses, clear primary vs secondary hierarchy. |
| **Compare** | Equal sibling columns (`minmax(0, 1fr)`), uniform sibling surface tokens and radius scale, explicit unit/currency alignment. Never show positive/matched styling when compared values diverge or are unverified. |
| **Investigate** | Proportional split inspectors and non-occluding drawers that never cover active media, filters, or toolbar controls, and never remount/flicker sibling viewers on resize. |
| **Decide** | Truthful real API fields only; explicit `loading`, `empty`, `partial/stale`, and recoverable `error` states; never color-only status cues. |
| **Execute** | **Safe row actions + 1-click compact controls reconciliation:** give frequent non-destructive/inspection actions explicit **1-click hit targets** in compact rails and rows (never hide behind double-click or hover-only traps), while isolating destructive/mutating actions spatially with clear confirmation/undo and safe state guards. |
| **Monitor** | During live polling / auto-refresh, maintain **stable row keys**, preserve open drawers/menus/selection state, and prevent shifting rows from causing mis-clicks on action buttons. |

## 4. Visual Recovery Loop (7 Steps)

When the owner escalates quality (*"выглядит хуёво"*, *"плоско"*, *"переделай нормально"*) or an iteration misses:

**Hard boundary: escalation expands investigation, NEVER authorization.** It does not authorize out-of-scope refactors, invented features, or bypassing work-repo gates.

```text
1. Freeze → 2. Diagnose → 3. Classify → 4. Retrieve → 5. Commit to delta → 6. Compare → 7. Accept / Reject
```

**Mandatory 6-Field Diagnosis Card** before touching code:
```text
Region:
Observed defect:
Likely cause:
Preserve:
Structural change:
Evidence of improvement:
```

**Eight Cause Classes:**
1. `IA / task flow` · 2. `visual hierarchy` · 3. `density / composition` · 4. `typography` · 5. `material / contrast` · 6. `interaction / motion` · 7. `thematic mismatch` · 8. `implementation fidelity`.

**Two-Miss Circuit Breaker:**
After two unsuccessful visual attempts:
1. **Stop** cosmetic tweaks (nudging padding, tinting borders, swapping shadows).
2. Run deterministic checks (`node $HOME/.agents/skills/ui-craft/scripts/ui-check.mjs <url-or-file> --json`) and invoke **1 read-only blind critic** per `delegation-pipeline.md`:
   - Pass **only** the task brief/job, rendered screenshots, and the deterministic `ui-check.mjs` report — strip author rationale and implementation excuses so the critic cannot inherit confirmation bias.
   - Enforce `delegation-pipeline.md` bounds: 1 read-only child (`authority: false`, `maxRecursionDepth=1`, reasoning `<= high`) under authorized scope or explicit owner opt-in (never spin up an unprompted `/swarm` or expand write permissions; if delegation is not authorized in the session, request opt-in or stop at deterministic evidence + diagnosis card).
   - Critic evaluates across three lenses — operator task flow, visual craft, and IA structure — and names the root cause class + concrete structural delta.
3. Propose a **structurally different** solution targeting the root cause class.
4. Show concrete before/after evidence proving what specific defect ceased to be a problem.
