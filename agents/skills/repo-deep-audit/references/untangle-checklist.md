# Untangle Codebase Checklist (Read-Only Adaptation)

Distilled from `caldoai/skills` `untangle-codebase/SKILL.md`, adapted for staged read-only auditing (never auto-loops into unbounded refactoring).

## Governing Question

**"Should these pieces change together?"**

## The 4 Problem Taxonomies

1. **Hidden Links**
   - Copied logic, constants, schemas, or `Literal` sets drifting out of sync.
   - Modules reading globals, env vars, or files implicitly mutated by another module.
   - One feature scattered across layer folders instead of colocated by ownership.
   - Implicit call orders or undocumented conventions.

2. **Needless Links**
   - Callers depending on internals rather than a stable contract.
   - Stable core code importing volatile adapters/experiments (check with import graph!).
   - General functions carrying caller-specific flags/params.
   - Shallow modules whose interface changes whenever internals do.

3. **Surplus**
   - Pass-through wrappers that add no invariant or boundary.
   - Speculative generality/config for cases that never vary.
   - Dead code, expired compat shims, unused scripts, abandoned folders.

4. **Special Cases** (each signals an unaccounted design requirement)
   - One-value `if` branches, caller-specific params.
   - Swallowed exceptions, magic retries/sleeps, `# type: ignore` / `any` casts masking broken contracts.
   - Disabled/skipped tests or tests asserting a bug.

## Decision Log Structure (Phase 3)

Write each unifying structural fix (`D1`, `D2`, ...) **above** the bulleted list of problems/special cases it eliminates — never patch special cases one by one:

```markdown
### D1. <Single unifying fix or invariant>
- Eliminates: <problem A (file:line)>, <problem B (file:line)>, <special case C (file:line)>
- Smallest Structural Wedge: <minimal diff, estimated LOC>
- Risk / Explicitly Keep: <what NOT to churn>
```

## Optional Hygiene Passes (Ask Owner Before Editing in Phase 5)

- **Comments:** remove comments that only restate implementation (even phrased as "why"); keep comments explaining *external* constraints outside the code; remove workaround comments once the redesign removes the workaround.
- **Tests (do last, after refactor):** remove tests mirroring internals or unable to fail; DRY duplicated fixtures/harnesses; rewrite internal-coupled tests to verify observable behavior.

## Scout Tips

- Script a quick static/AST import graph and flag circular imports + `stable -> volatile` edges.
- Use `git log --name-only --since='60 days ago'` to check co-change churn vs folder layout.
- Skeletonize large files (signatures only) when surveying whole subsystems.
