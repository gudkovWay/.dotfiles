"""AGY run_workflow script for /repo-deep-audit (Phases 0-4, strictly read-only).

Invoke via run_workflow(
    ScriptPath="/home/q/.agents/skills/repo-deep-audit/scripts/audit_workflow.py",
    Description="Repo deep audit (4+1 lenses + untangle-codebase)",
    Args={
        "repo_path": "/abs/path/to/repo",
        "scope": "entire active repo (or narrow subdir/branch/diff)",
        "output_path": "/home/q/storage/projects/<name>/audit-YYYY-MM-DD.md",
        "model": "inherit",  # optional: inherit | pro | flash
    },
)
"""

repo_path = args["repo_path"]
scope = args.get("scope", "entire active repo")
output_path = args["output_path"]
model = args.get("model", "inherit")

SUMMARY_SCHEMA = {
    "type": "object",
    "properties": {
        "role": {"type": "string"},
        "findings": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "id": {"type": "string"},
                    "severity": {"type": "string"},
                    "location": {"type": "string"},
                    "summary": {"type": "string"},
                    "evidence": {"type": "string"},
                },
                "required": ["id", "severity", "location", "summary", "evidence"],
            },
        },
        "keep": {"type": "array", "items": {"type": "string"}},
        "notes": {"type": "string"},
    },
    "required": ["role", "findings", "notes"],
}

VERIFIER_SCHEMA = {
    "type": "object",
    "properties": {
        "confirmed_p0": {"type": "array", "items": {"type": "string"}},
        "confirmed_p1": {"type": "array", "items": {"type": "string"}},
        "confirmed_p2": {"type": "array", "items": {"type": "string"}},
        "downgraded": {"type": "array", "items": {"type": "string"}},
        "false_positives": {"type": "array", "items": {"type": "string"}},
        "explicitly_skip": {"type": "array", "items": {"type": "string"}},
        "report": {"type": "string"},
    },
    "required": ["confirmed_p0", "confirmed_p1", "confirmed_p2", "downgraded", "false_positives", "report"],
}

phase("Phase 0: Freshness, Scope & Liveness Scout")
scout = await agent(
    f"""Read-only scout of `{repo_path}` (scope: {scope}).
1. Run `git -C {repo_path} fetch origin --prune` (read-only ref refresh only; do NOT edit files or checkout branches). Compare HEAD vs origin default branch and report staleness.
2. Inspect `git log --since='60 days ago' --stat`, top-level directories, entrypoints, and AGENTS.md / .agents/ rules presence.
3. Flag likely dead/unused/experimental directories (candidates to skip so we don't waste audit quota).
4. Split the ACTIVE code into 3-4 disjoint subsystem slices suitable for parallel read-only auditing.
Return JSON with active slices, dead candidates, git freshness, and rules summary.""",
    schema={
        "type": "object",
        "properties": {
            "git_freshness": {"type": "string"},
            "rules_present": {"type": "array", "items": {"type": "string"}},
            "dead_candidates": {"type": "array", "items": {"type": "string"}},
            "slices": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": {
                        "role": {"type": "string"},
                        "focus": {"type": "string"},
                        "paths": {"type": "array", "items": {"type": "string"}},
                    },
                    "required": ["role", "focus", "paths"],
                },
            },
        },
        "required": ["git_freshness", "rules_present", "dead_candidates", "slices"],
    },
    role="Phase 0 Scout",
    type_name="research",
    model=model,
)
log("Scout freshness:", scout["git_freshness"])
log("Dead candidates:", scout["dead_candidates"])

phase("Phase 1: Parallel Subsystem Audits (Read-Only)")
phase1 = await parallel(
    scout["slices"],
    lambda s: agent(
        f"""Read-only audit of `{repo_path}` — slice `{s['role']}` ({s['focus']}).
Owned paths: {s['paths']}. Dead/skip candidates (do not waste time on these unless reachable from active code): {scout['dead_candidates']}.
Rules present: {scout['rules_present']}.
Report at most 12 concrete, high-signal findings (security/PII/contracts, SOLID/DRY/KISS, runtime/memory/tests, code cleanliness like `# type: ignore`/`any`, hand-rolled parsers, duplicated test fixtures, dead wrappers).
Every finding MUST cite exact `file:line` and concrete evidence. Skip pedantic style nits. Do NOT edit files.""",
        schema=SUMMARY_SCHEMA,
        role=f"Audit: {s['role']}",
        type_name="research",
        model=model,
    ),
)
log(f"Phase 1 finished: {len(phase1)} subsystem reports")

phase("Phase 2: Adversarial Verifier Gate (Strict Barrier)")
verified = await agent(
    f"""You are the adversarial verifier for `{repo_path}` (freshness: {scout['git_freshness']}).
Cross-check EVERY Critical/High/Medium finding below against live source code (reachability, callers, types, defaults — NEVER trust old plans/docs).
Classify each into confirmed_p0, confirmed_p1, confirmed_p2, downgraded, or false_positives (with exact `file:line` proof).
Also list `explicitly_skip` (negative-ROI churn).

Phase 1 findings:
{phase1}""",
    schema=VERIFIER_SCHEMA,
    role="Phase 2 Verifier Gate",
    type_name="research",
    model=model,
)
log("Verified P0:", len(verified["confirmed_p0"]), "P1:", len(verified["confirmed_p1"]), "FP:", len(verified["false_positives"]))

phase("Phase 3: Parallel 4+1 Architectural & Untangle Lenses")
lenses = await parallel(
    [
        (
            "architect-zero",
            f"""Read-only architecture lens on `{repo_path}` (scope: {scope}).
Consume ONLY these verified findings + live source (do NOT amplify rejected False Positives):
{verified['report']}

Answer:
1. "Reduce this problem to its irreducible constraints and rebuild it from zero."
2. "What higher-level abstraction would make this entire problem disappear?"

MANDATORY: include `Explicitly Keep / Do NOT Rewrite` and `Smallest Structural Wedge` (minimal diff delivering >=80% benefit). Return concise structured Markdown.""",
        ),
        (
            "principal-breaker",
            f"""Read-only principal-breaker lens on `{repo_path}` (scope: {scope}).
Consume ONLY these verified findings + live source (do NOT amplify rejected False Positives):
{verified['report']}

Answer:
1. "What would a principal architect immediately rewrite before even starting this?" (top 5 highest-leverage structural defects)
2. "Design the single test that breaks this design on day one." (+ up to 3 subsystem runner-ups: exact realistic input -> cross-module failure chain -> exploding file:line -> why existing tests missed it)

MANDATORY: include `Explicitly Keep / Do NOT Rewrite` and `Smallest Structural Wedge`. Return concise structured Markdown.""",
        ),
        (
            "untangler",
            f"""Read-only `untangle-codebase` (Phases 2-3 ONLY, NO edits) on `{repo_path}` (scope: {scope}).
Governing question: "Should these pieces change together?"
Run a static/AST import dependency graph (flag circular imports and stable-imports-volatile inversions) and inspect git churn.
Verified findings context:
{verified['report']}

Classify into: Hidden Links, Needless Links, Surplus (dead code/wrappers/expired shims), Special Cases.
Write a unifying Decision Log (D1..Dn) where each structural fix sits ABOVE the problems it eliminates, plus Comments & Tests hygiene candidates and `Explicitly Keep / Do NOT Rewrite`. Return concise structured Markdown.""",
        ),
    ],
    lambda item: agent(item[1], schema={"type": "string"}, role=f"Lens: {item[0]}", type_name="research", model=model),
)
log("Phase 3 finished: 3 lens reports")

phase("Phase 4: Unified Synthesis")
synthesis = await agent(
    f"""Produce ONE concise, decision-ready Russian Markdown synthesis report for `{repo_path}` (target save path for parent: `{output_path}` — return the full Markdown string; do NOT edit the repo).

Sections required:
1. Актуальность и скоуп (`{scout['git_freshness']}`, мёртвые кандидаты: {scout['dead_candidates']}, правила: {scout['rules_present']})
2. Таблица верифицированных находок (Confirmed P0 / P1 / P2 / Downgraded / False Positive)
3. Day-One Breaker (главный тест + runner-ups)
4. Untangle Decision Log (`D1..Dn`) + граф импортов
5. Explicitly SKIP (negative ROI) — что НЕ переписываем
6. Волны правок: Wave A (P0/safety), Wave B (Smallest Structural Wedges), Wave C (cleanliness/deletion/test DRY) — с обязательным Cleanliness & Parity Gate для Phase 5.

Inputs:
VERIFIED:
{verified}

ARCHITECT-ZERO:
{lenses[0]}

PRINCIPAL-BREAKER:
{lenses[1]}

UNTANGLER:
{lenses[2]}""",
    schema={"type": "string"},
    role="Phase 4 Synthesis",
    type_name="research",
    model=model,
)
print(synthesis)
