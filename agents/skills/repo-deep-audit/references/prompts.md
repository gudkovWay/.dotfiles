# 4+1 Prompts & Role Brief Templates

## Exact Verbatim Architecture Prompts

1. **"Reduce this problem to its irreducible constraints and rebuild it from zero."**
2. **"What would a principal architect immediately rewrite before even starting this?"**
3. **"Design the single test that breaks this design on day one."**
4. **"What higher-level abstraction would make this entire problem disappear?"**
5. **Skill lens:** `caldoai/untangle-codebase` (Phases 2–3 strictly read-only — see [`untangle-checklist.md`](./untangle-checklist.md)).

## Mandatory Anti-Noise Constraints (Append to Every Phase 3 Brief)

- Consume **ONLY** Phase 2 `verifier`-approved findings (`Confirmed P0/P1/P2`) plus live source code. Do NOT build arguments on `False Positive` or unverified Phase 1 claims.
- Write the full report to `<scratch>/audit-<role>.md`. Return/post **only 10–15 lines** (executive index + file path) so boards and parent context never truncate.
- Pair every redesign proposal with:
  - **Explicitly Keep / Do NOT Rewrite:** subsystems where churn has negative ROI.
  - **Smallest Structural Wedge:** the minimal diff achieving ≥80% of the proposed benefit without ground-up rewrites.
- Cite exact `file:line` references for every claim. Skip stylistic nits.

## Role Briefs

### `architect-zero` (Prompts #1 + #4)
> Read the verified findings report and the active core modules. Answer:
> 1. "Reduce this problem to its irreducible constraints and rebuild it from zero."
> 2. "What higher-level abstraction would make this entire problem disappear?"
>
> Stay grounded in actual production requirements (no speculative future features). For every ideal abstraction, provide a **Smallest Structural Wedge** that fits the existing repo and an **Explicitly Keep / Do NOT Rewrite** list. Write full output to `<scratch>/audit-architect-zero.md` and return a 10–15 line summary with the path.

### `principal-breaker` (Prompts #2 + #3)
> Read the verified findings report and trace real cross-module execution paths. Answer:
> 1. "What would a principal architect immediately rewrite before even starting this?" (top 5 highest-leverage structural defects, not wishlists)
> 2. "Design the single test that breaks this design on day one." (plus up to 3 subsystem runner-ups: exact realistic input → cross-module path → exploding `file:line` → why current tests missed it)
>
> Include **Explicitly Keep / Do NOT Rewrite** and **Smallest Structural Wedge**. Write full output to `<scratch>/audit-principal-breaker.md` and return a 10–15 line summary with the path.

### `untangler` (`untangle-codebase`, Phases 2–3 Read-Only)
> Follow `references/untangle-checklist.md` strictly read-only (no edits!). Run an import dependency graph script (AST/static) and inspect recent git churn to identify circular imports, layer inversions, and dead code. Classify findings into Hidden Links, Needless Links, Surplus, and Special Cases. Write a unifying Decision Log (`D1..Dn`) where each structural fix sits **above** the problems it eliminates, plus Comments & Tests hygiene candidates. Include **Explicitly Keep / Do NOT Rewrite**. Write full output to `<scratch>/audit-untangler.md` and return a 10–15 line summary with the path.

### `verifier` (Phase 2 Adversarial Gate)
> Independently verify every Critical and High finding from Phase 1 scratch reports against the live source code. Trace reachability, callers, types, and actual runtime defaults (never trust old docs or `.superpowers/plans`). Classify each item as `Confirmed P0`, `Confirmed P1`, `Confirmed P2`, `Downgraded`, or `False Positive` with exact `file:line` proof. List Top-5 pragmatic refactors vs **Explicitly SKIP (negative ROI)**.
