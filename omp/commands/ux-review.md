---
description: Read-only UX review via ui-craft (L0 source greps, hostile fixtures, DS-Strict filter, Dual-Track output, Blind Critic).
---

Load `skill://ui-craft` and `references/ux-review.md` (`/home/q/.agents/skills/ui-craft/references/ux-review.md`) and run a strictly read-only UX review (`stage: review`, `authority: false`) for:

$@

Resolve repo mode via `work_repos.py`, enforce the no-mock-substitution and 4 L0 source grep bars, apply the Work DS-Strict 3-Gate Filter when applicable, and report Dual-Track findings (Track A ≤5 defects, Track B ≤3 opt-in opportunities) plus `inspected_states` / `blind_spots`.
