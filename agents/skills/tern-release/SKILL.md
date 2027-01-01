---
name: tern-release
description: Use for personal Tern delivery, обнови Тёрн / залей в прод, Tern APK on POCO, Even G2B plugins, Dashboard Widget, Beta releases or resuming a pending Tern activation in AGY or OMP.
---

## HARD GATE

For the owner's desktop, POCO and Even G2B, prod means the existing owner-only Beta, never Public, Prototype, QR, localhost preview or a second app. Read-only requests stay read-only. No user process restart, reset, uninstall, permission change, tester change or new PIN to make an update pass. Android safety: read `$HOME/.agents/skills/tern-android-deploy/SKILL.md` before APK work. Explicit preview requests only: debuggable APK with `TERN_G2_PREVIEW=1` on an isolated test device; never substitute it for delivery.

Driver: `$HOME/.config/worktrunk/projects/tern_release.py`. Use Worktrunk, not a hand-written upload script. Host-owned config: `$HOME/.config/tern-release.json`. Never print relay paths, tokens, tester addresses or pairing codes.

## Scripts

Prefix each `wt ship` below with `$HOME/.config/worktrunk/projects/guarded-run --need 14G --elastic --ceiling 22G --tasks 512 --wait 60 --`. Only the outer job may request elasticity. Stop on a guard refusal, OOM or infra failure; never bypass or retry without renewed authorization.

| Action | Command |
| --- | --- |
| Plan in the verified, committed linked worktree | `wt ship -- --prod --dry-run` |
| Deliver from that same worktree | `wt ship -- --prod` |
| Read status from `$HOME/dev/qol/workflow/tern` | `python3 $HOME/.config/worktrunk/projects/tern_release.py --status` |
| Resume from that clean primary, only after clearing the blocker | `wt ship -- --prod --deploy-only` |

Before delivery run affected native checks under the resource guard. Use `$HOME/.config/worktrunk/projects/guarded-run` for ship, and canonical `tools/tern-cargo.sh` profiles for Rust. Bump only `app/tern-g2/app.json` when changing the installed plugin or Widget, above the highest immutable Hub build. `bun run pack` needs the private HTTPS relay base from the driver. Do not change the package ID `so.stencil.tern.g2` or the APK signer. For data-only changes use the existing frame and relay fields rather than rebuilding the plugin.

## Current state

2027-01-01: Beta channel, one Active tester. The private release receipt is `$HOME/dev/qol/workflow/tern/target/tern-release/release.json`. Check SHA, each artifact hash and target status. Missing targets are outside this release, not verified. Collector and Netcup relay are external; the release checks their health, it does not deploy arbitrary server scripts.

## Failure modes

- Desktop pending: new binary installed but older processes still exist. Do not terminate user sessions. Report activation separately.
- POCO unavailable: reconnect paired TLS ADB or USB. HyperOS prompt: ask for that one confirmation; never loop. UID, signer or first-install mismatch: stop.
- Beta pending: owner opens Even Realities → Tern → Update / Open and wears G2B. Check status again. If `relay=missing` resume with the pinned device and verified Android build. No remote JS or PIN transfer.
- Failed upload: resume the same release after resolving the cause; mismatched immutable bytes require a new version. Rollback requires a reviewed compatible revision, not deletion of the app or tester.

## Session mistakes

2026-12-31: QR preview was mistaken for an installed app. 2027-01-01: upload and Update were reported as working projection before the Android bridge had accepted a frame.

Self-check: report actual activation and outstanding user action per target. Never equate a completed ship command with a working lens.
