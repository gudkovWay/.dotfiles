---
name: tern-android-deploy
description: >-
  Safe build, update, ADB install, HyperOS hardening, and host re-pairing for
  the Tern Android APK (so.stencil.tern). Use before any `adb install`,
  `tools/android/build.sh`, Android APK deploy, Accessibility/overlay fix, or
  phone↔desktop pairing so app data and paired host keys are never wiped.
---

# Tern Android APK · Safe Build, Update & Pairing

For personal Tern prod releases (including Even G2B), use the shared
`$HOME/.agents/skills/tern-release/SKILL.md` route. This file supplies APK
invariants, not a second delivery path. Never use QR preview to finish a release.

Prevents accidental app-data wipes (`so.stencil.tern` host keys, pairing state,
and Accessibility/overlay permissions) when building and updating Tern on
Android / HyperOS over USB or Wi-Fi ADB.

## Hard invariants (never violate)

1. **NEVER run bare `adb install` or `adb install -r` (Incremental Install).**
   - Modern `adb install` defaults to `--incremental` (`incfs` v4). If Wi-Fi
     drops or the process is killed mid-`Serving...`, Android's
     `IncrementalService` can mark the installed `so.stencil.tern` package
     unhealthy and remove it, causing the next install to run fresh under a new
     UID and **wipe `/data/user/0/so.stencil.tern`** (paired desktop host, SSH
     key, settings, Accessibility & overlay grants).
   - **ALWAYS pass `--no-incremental -r`:**
     ```bash
     adb -s "$SERIAL" install --no-incremental -r target/android/Tern.apk
     ```
   - Never run `adb uninstall so.stencil.tern` unless the owner explicitly
     requested a full wipe.
   - Never kill an in-flight `adb install` mid-transfer unless the device is
     confirmed unreachable (`ping` / `adb devices`).

2. **Verify UID, `firstInstallTime`, and signing key BEFORE & AFTER install.**
   - Before installing, capture baseline:
     ```bash
     adb -s "$SERIAL" shell "dumpsys package so.stencil.tern | grep -E 'userId=|appId=|firstInstallTime|lastUpdateTime|versionCode|signatures'"
     ```
   - Verify the APK's signing certificate matches the installed key (by default
     `~/.android/debug.keystore`, or `$TERN_ANDROID_KEYSTORE` for release):
     ```bash
     "$ANDROID_HOME/build-tools/$(ls "$ANDROID_HOME/build-tools" | sort -V | tail -1)/apksigner" \
       verify --print-certs target/android/Tern.apk
     ```
   - If signatures mismatch (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`), **STOP** and
     report the exact mismatch — never uninstall to force an install.
   - After installing, confirm `firstInstallTime` and `appId`/`userId` did **not**
     change (proves an in-place update with data intact).

3. **Discover the device dynamically & check screen wake state (HyperOS).**
   - Discover active devices via `adb devices -l` and `adb mdns services` — do
     not hardcode stale LAN IPs.
   - Check `adb -s "$SERIAL" shell "dumpsys power | grep mWakefulness"`.
   - On HyperOS/MIUI, `adb install` triggers a 10-second on-screen
     **Install via USB** confirmation prompt. If it returns
     `INSTALL_FAILED_USER_RESTRICTED: Install canceled by user`, ask the owner
     to unlock the phone and confirm the prompt instead of retrying in a loop.

## Safe build procedure (`tools/android/build.sh`)

- Always wrap APK builds with `guarded-run`:
  ```bash
  "$HOME/.config/worktrunk/projects/guarded-run" \
    --need 12G --elastic --ceiling 22G --tasks 512 --wait 60 --runtime 600 -- \
    env CARGO_TARGET_DIR="$PRIMARY_REPO/target" bash tools/android/build.sh
  ```
- When building from a linked worktree, symlink `target/android/deps` from the
  primary checkout (`ln -sfn "$PRIMARY_REPO/target/android/deps" target/android/deps`)
  so Maven jars aren't re-fetched, and copy the resulting signed APK to
  `"$PRIMARY_REPO/target/android/Tern.apk"` before `wt cleanup`.
- Validate Java changes fast with `tools/android/test-push.sh` and `javac`
  against `android-36` before running the full NDK build.

## Post-install HyperOS Accessibility & Overlay check

After any update (or if «Экран для Carly» reports `This service is malfunctioning.`):

```bash
adb -s "$SERIAL" shell "
appops set so.stencil.tern 10008 allow
dumpsys deviceidle whitelist +so.stencil.tern
appops get so.stencil.tern 10008
dumpsys accessibility | grep -E 'Bound services|Enabled services|Crashed services'
"
```

- `MIUIOP(10008): allow` enables HyperOS Background Autostart so `SwipeUpClean`
  does not silently kill `so.stencil.tern:capture` into `mCrashedServices`.
- Optional auto-recovery permission:
  ```bash
  adb -s "$SERIAL" shell pm grant so.stencil.tern android.permission.WRITE_SECURE_SETTINGS
  ```
  On HyperOS this succeeds only when Developer Options → **USB debugging
  (Security settings)** is enabled; if Android returns
  `SecurityException: GRANT_RUNTIME_PERMISSIONS`, report it once and do not
  retry in a loop.

## Re-pairing phone ↔ desktop host

- **CLI (fastest):** run `tern remote pair` on the desktop host (prints QR code
  in terminal), then scan in phone **Tern → Scan the code**.
- **Desktop UI:** Command Palette / menu → **Connect from mobile…** → scan QR.
- **Direct ADB handoff (no QR scan; never print the `s=` one-time secret):**
  ```bash
  URL=$(tern remote pair | grep -m1 '^tern://pair?')
  adb -s "$SERIAL" shell "am start -a android.intent.action.VIEW -d '$URL' so.stencil.tern/so.stencil.platform.StencilActivity"
  ```
  Always keep `$URL` inside single quotes for remote Android `sh` (so `&` is not
  interpreted by the shell and no literal `\&` corrupts query parameters), then
  confirm login in `journalctl --user -u tern-remote.service -n 8 --no-pager`.
