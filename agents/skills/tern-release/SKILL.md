---
name: tern-release
description: Use for personal Tern delivery, обнови Тёрн / залей в прод, Tern reload or activation, stale Carly calls, Tern APK on POCO, Even G2B plugins, G2 Replay, new HUD, gesture or Carly features affecting glasses, Dashboard Widget or Beta releases in AGY or OMP.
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

## G2 Replay when changing glasses behavior

Before changing a HUD screen, gesture, notification or Carly interaction on G2, read the **G2 Replay** section in `$HOME/storage/projects/workflow/README.md`. Include recorder, offline player and redacted sharing in the impact check. Verify the affected path with a representative episode (before/after when available). Report fixture playback separately from physical capture. Never execute actions from a replay or send a private clip as a demo.

## Linux activation: identify the owner before recommending a restart

- **Window (GUI)** displays the session. Closing the window or quitting the GUI leaves daemon-backed programs running. Closing a block, tab or session, or choosing Stop Sessions, is different: it can end programs. Never use those as a reload.
- **`tern daemon` (session core)** owns PTYs, screens, scrollback and the hosted Carly worker for the phone. A GUI-only relaunch does not prove the daemon changed. The owner's native activation command is `tern restart --json`: it asks local windows to relaunch and, if a new build is available, hands the daemon's PTYs to it in place on Linux. Check `failed`, `kept` and the running images. A hung window may be terminated. Do not promise an uninterrupted call, plugin state or replacement of an already running `omp`.
- **`tern-remote.service` (`tern remote serve --user`)** authenticates and proxies remote connections to the daemon. It is not the GUI or the owner of local terminal programs. `tern restart` does not upgrade this service. If its image is stale, the separate owner action is `systemctl --user restart tern-remote.service` outside a call; clients must reconnect. Restarting only the proxy cannot upgrade Carly in an old daemon.

For diagnosis, do not restart anything. Compare the release receipt's desktop SHA-256 to the installed binary and `/proc/<pid>/exe` for each role separately. Use `systemctl --user show tern-remote.service -p MainPID` for the proxy. An `exec` can preserve the PID; `active`, timestamps and paths are not build proof. Never dump command lines, credentials or raw conversations into reports. See Tern `docs/src/guide/tabs-panes-sessions.md` and `app/tern/src/daemon/{server/restart.rs,server/handoff.rs,remote/serve.rs}`.

For a Carly call, correlate the exact time and hosted session: distinguish the voice endpoint/model from the tool executor. Check actual call-start events, not the assistant's self-description, current defaults or an APK receipt. Separate the final input transcript, delegation, tool activity and spoken answer; a guessed correction is not evidence of what was said. A G2 ready frame and phone notification relay success are different signals.

## Failure modes

- Desktop pending: name the stale role(s) or missing evidence. Do not infer data loss from closing the GUI or activation from installing a binary. The no-restart gate above still applies.
- POCO unavailable: reconnect paired TLS ADB or USB. HyperOS prompt: ask for that one confirmation; never loop. UID, signer or first-install mismatch: stop.
- Beta pending: owner opens Even Realities → Tern → Update / Open and wears G2B. Check status again. If `relay=missing` resume with the pinned device and verified Android build. No remote JS or PIN transfer.
- Failed upload: resume the same release after resolving the cause; mismatched immutable bytes require a new version. Rollback requires a reviewed compatible revision, not deletion of the app or tester.

## Session mistakes

2026-12-31: QR preview was mistaken for an installed app. 2027-01-01: upload and Update were reported as working projection before the Android bridge had accepted a frame.

Self-check: report actual activation and outstanding user action per target. Never equate a completed ship command with a working lens.
