#!/usr/bin/env python3
"""Isolated test suite for pc-fans, pc-fans-guard.py, and screen-off-extras.sh.

NEVER touches live /sys, live monitors, live powerprofilesctl, or live systemd.
"""

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest


DIR = Path(__file__).resolve().parent
SCRIPTS_DIR = DIR.parent
GUARD_PY = DIR / "pc-fans-guard.py"
FANS_SH = DIR / "pc-fans.sh"
EXTRAS_SH = SCRIPTS_DIR / "screen-off-extras.sh"


def load_guard_module():
    spec = importlib.util.spec_from_file_location("pc_fans_guard", GUARD_PY)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    return mod


def make_fake_sysfs(
    root: Path,
    *,
    tctl_c: float = 55.0,
    gpu_c: float = 45.0,
    nvme_c: float = 42.0,
) -> Path:
    hwmon = root / "class" / "hwmon"
    hwmon.mkdir(parents=True, exist_ok=True)

    # hwmon0: it8689_90060606 (channels 1,3,4 managed; channel 5 pump READ-ONLY)
    it87 = hwmon / "hwmon0"
    it87.mkdir()
    (it87 / "name").write_text("it8689_90060606\n", encoding="utf-8")
    init = {
        1: (66, 2, 1400),
        3: (63, 2, 950),
        4: (63, 5, 1450),
        5: (123, 2, 2650),  # pump: sentinel values, read-only!
    }
    for ch, (pwm, enable, rpm) in init.items():
        (it87 / f"pwm{ch}").write_text(f"{pwm}\n", encoding="utf-8")
        (it87 / f"pwm{ch}_enable").write_text(f"{enable}\n", encoding="utf-8")
        (it87 / f"fan{ch}_input").write_text(f"{rpm}\n", encoding="utf-8")
    # Enforce read-only on pump channel so any write attempt raises EACCES.
    os.chmod(it87 / "pwm5", 0o444)
    os.chmod(it87 / "pwm5_enable", 0o444)

    # hwmon1: k10temp (TCTL)
    k10 = hwmon / "hwmon1"
    k10.mkdir()
    (k10 / "name").write_text("k10temp\n", encoding="utf-8")
    (k10 / "temp1_input").write_text(f"{int(tctl_c * 1000)}\n", encoding="utf-8")

    # hwmon2: nvme
    nvme = hwmon / "hwmon2"
    nvme.mkdir()
    (nvme / "name").write_text("nvme\n", encoding="utf-8")
    (nvme / "temp1_input").write_text(f"{int(nvme_c * 1000)}\n", encoding="utf-8")

    # hwmon3: nvidia (used by --sysfs isolated mode)
    nvidia = hwmon / "hwmon3"
    nvidia.mkdir()
    (nvidia / "name").write_text("nvidia\n", encoding="utf-8")
    (nvidia / "temp1_input").write_text(f"{int(gpu_c * 1000)}\n", encoding="utf-8")

    return it87


def make_fake_powerprofilesctl(tmp: Path, initial: str = "performance") -> tuple[Path, Path, Path]:
    state_file = tmp / "fake-power-profile"
    log_file = tmp / "fake-power-log"
    state_file.write_text(initial + "\n", encoding="utf-8")
    log_file.write_text("", encoding="utf-8")
    bin_path = tmp / "fake-powerprofilesctl"
    bin_path.write_text(
        f"""#!/usr/bin/env bash
set -euo pipefail
STATE="{state_file}"
LOG="{log_file}"
case "${{1:-}}" in
    get) cat "$STATE" ;;
    set)
        printf '%s\\n' "$2" >"$STATE"
        printf 'set %s\\n' "$2" >>"$LOG"
        ;;
    *) exit 2 ;;
esac
""",
        encoding="utf-8",
    )
    os.chmod(bin_path, 0o755)
    return bin_path, state_file, log_file


def make_fake_systemctl(tmp: Path, *, skwd_active: bool = True) -> tuple[Path, Path, Path]:
    active_file = tmp / "skwd-active"
    log_file = tmp / "fake-systemctl-log"
    active_file.write_text("1\n" if skwd_active else "0\n", encoding="utf-8")
    log_file.write_text("", encoding="utf-8")
    bin_path = tmp / "fake-systemctl"
    bin_path.write_text(
        f"""#!/usr/bin/env bash
set -euo pipefail
ACTIVE="{active_file}"
LOG="{log_file}"
printf '%s\\n' "$*" >>"$LOG"
# Strip --user
if [[ "${{1:-}}" == "--user" ]]; then shift; fi
cmd="${{1:-}}"; shift || true
case "$cmd" in
    is-active)
        if [[ "$*" == *"skwd-walld.service"* ]]; then
            [[ "$(cat "$ACTIVE")" == "1" ]] && exit 0 || exit 3
        fi
        exit 3
        ;;
    stop)
        if [[ "$*" == *"skwd-walld.service"* ]]; then
            echo 0 >"$ACTIVE"
        fi
        exit 0
        ;;
    start)
        if [[ "$*" == *"skwd-walld.service"* ]]; then
            echo 1 >"$ACTIVE"
        fi
        exit 0
        ;;
    *) exit 0 ;;
esac
""",
        encoding="utf-8",
    )
    os.chmod(bin_path, 0o755)
    return bin_path, active_file, log_file


class GuardLogicTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.guard = load_guard_module()
        cls.cfg = cls.guard.read_config(DIR / "pc-fans.conf")

    def test_whisper_stays_under_35_at_86c_tctl(self):
        ctrl = self.guard.GuardController(self.cfg)
        d = ctrl.step({"TCTL": 86.0, "GPU": 45.0, "NVME": 45.0}, "whisper")
        self.assertFalse(d.emergency)
        self.assertEqual(d.cap, 35)
        self.assertLessEqual(d.level, 35)
        self.assertGreater(d.level, 0)
        # Even at 89C (just below 90C emergency), whisper remains capped at 35%.
        d89 = ctrl.step({"TCTL": 89.0, "GPU": 45.0, "NVME": 45.0}, "whisper")
        self.assertFalse(d89.emergency)
        self.assertLessEqual(d89.level, 35)

    def test_ewma_dampens_single_2s_85c_spike(self):
        for mode in ("whisper", "quiet", "auto"):
            ctrl = self.guard.GuardController(self.cfg)
            d0 = ctrl.step({"TCTL": 55.0, "GPU": 45.0, "NVME": 42.0}, mode)
            self.assertEqual(d0.level, 0)
            self.assertAlmostEqual(d0.tctl_ewma, 55.0)
            # Single 2s spike to 85C -> EWMA = 0.25*85 + 0.75*55 = 62.5C (< 70C) -> 0% curve!
            d1 = ctrl.step({"TCTL": 85.0, "GPU": 45.0, "NVME": 42.0}, mode)
            self.assertAlmostEqual(d1.tctl_ewma, 62.5)
            self.assertFalse(d1.emergency)
            self.assertEqual(d1.level, 0, f"mode={mode} should not rev on single 2s 85C spike")
            # Returns to baseline next tick.
            d2 = ctrl.step({"TCTL": 55.0, "GPU": 45.0, "NVME": 42.0}, mode)
            self.assertEqual(d2.level, 0)

    def test_hard_emergency_tctl_breaks_cap_and_hysteresis(self):
        ctrl = self.guard.GuardController(self.cfg)
        # Cold EWMA baseline 55C
        ctrl.step({"TCTL": 55.0, "GPU": 45.0, "NVME": 42.0}, "whisper")
        # Sudden RAW 90C spike: EWMA is only 63.75C, yet RAW >= 90 triggers emergency!
        d_emerg = ctrl.step({"TCTL": 90.0, "GPU": 45.0, "NVME": 42.0}, "whisper")
        self.assertTrue(d_emerg.emergency)
        self.assertEqual(d_emerg.cap, 100)
        self.assertGreater(d_emerg.level, 35)
        self.assertEqual(d_emerg.level, 100)

        # Cooling to 87C (>= 86C hysteresis): emergency stays active!
        d_hold = ctrl.step({"TCTL": 87.0, "GPU": 45.0, "NVME": 42.0}, "whisper")
        self.assertTrue(d_hold.emergency)
        self.assertGreater(d_hold.level, 35)

        # Cooling to 85C (< 86C): emergency clears and ramps down smoothly (-5/tick) to <= 35%.
        d_clear = ctrl.step({"TCTL": 85.0, "GPU": 45.0, "NVME": 42.0}, "whisper")
        self.assertFalse(d_clear.emergency)
        self.assertEqual(d_clear.cap, 35)
        self.assertEqual(d_clear.level, d_hold.level - 5)
        prev = d_clear.level
        for _ in range(25):
            d_cool = ctrl.step({"TCTL": 60.0, "GPU": 45.0, "NVME": 42.0}, "whisper")
            self.assertLessEqual(d_cool.level, prev)
            prev = d_cool.level
        self.assertEqual(prev, 0)

    def test_hard_emergency_gpu_82c_and_hysteresis(self):
        ctrl = self.guard.GuardController(self.cfg)
        d_norm = ctrl.step({"TCTL": 55.0, "GPU": 81.0, "NVME": 42.0}, "whisper")
        self.assertFalse(d_norm.emergency)
        self.assertEqual(d_norm.level, 35)

        d_emerg = ctrl.step({"TCTL": 55.0, "GPU": 82.0, "NVME": 42.0}, "whisper")
        self.assertTrue(d_emerg.emergency)
        self.assertEqual(d_emerg.level, 100)

        d_hold = ctrl.step({"TCTL": 55.0, "GPU": 79.0, "NVME": 42.0}, "whisper")
        self.assertTrue(d_hold.emergency)

        d_clear = ctrl.step({"TCTL": 55.0, "GPU": 77.0, "NVME": 42.0}, "whisper")
        self.assertFalse(d_clear.emergency)
        self.assertEqual(d_clear.cap, 35)

    def test_hard_emergency_nvme_74c_and_hysteresis(self):
        ctrl = self.guard.GuardController(self.cfg)
        d_norm = ctrl.step({"TCTL": 55.0, "GPU": 45.0, "NVME": 73.0}, "whisper")
        self.assertFalse(d_norm.emergency)
        self.assertEqual(d_norm.level, 35)

        d_emerg = ctrl.step({"TCTL": 55.0, "GPU": 45.0, "NVME": 74.0}, "whisper")
        self.assertTrue(d_emerg.emergency)
        self.assertGreater(d_emerg.level, 55)

        d_full = ctrl.step({"TCTL": 55.0, "GPU": 45.0, "NVME": 75.0}, "whisper")
        self.assertTrue(d_full.emergency)
        self.assertEqual(d_full.level, 100)

        d_hold = ctrl.step({"TCTL": 55.0, "GPU": 45.0, "NVME": 71.0}, "whisper")
        self.assertTrue(d_hold.emergency)

        d_clear = ctrl.step({"TCTL": 55.0, "GPU": 45.0, "NVME": 69.0}, "whisper")
        self.assertFalse(d_clear.emergency)
        self.assertEqual(d_clear.cap, 35)

    def test_quiet_cap_55_and_auto_reaches_100(self):
        ctrl_q = self.guard.GuardController(self.cfg)
        dq = ctrl_q.step({"TCTL": 88.0, "GPU": 45.0, "NVME": 45.0}, "quiet")
        self.assertFalse(dq.emergency)
        self.assertEqual(dq.cap, 55)
        self.assertEqual(dq.level, 55)

        ctrl_a = self.guard.GuardController(self.cfg)
        da = ctrl_a.step({"TCTL": 85.0, "GPU": 45.0, "NVME": 45.0}, "auto")
        self.assertFalse(da.emergency)
        self.assertEqual(da.cap, 100)
        self.assertEqual(da.level, 100)


class IsolatedSysfsAndScriptsTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="pc-fans-test-")
        self.tmp = Path(self._tmp.name)
        self.sysfs = self.tmp / "sys"
        self.it87 = make_fake_sysfs(self.sysfs, tctl_c=86.0, gpu_c=45.0, nvme_c=45.0)
        self.mode_file = self.tmp / "state/pc-fans/screen-off-mode"
        self.lock_file = self.tmp / "runtime/screen-off-rgb.lock"
        self.power_saved = self.tmp / "runtime/screen-off-power-profile.saved"
        self.skwd_marker = self.tmp / "runtime/screen-off-skwd-walld.active"
        (self.tmp / "runtime").mkdir(parents=True, exist_ok=True)
        self.ppctl_bin, self.pp_state, self.pp_log = make_fake_powerprofilesctl(self.tmp)
        self.sctl_bin, self.skwd_active, self.sctl_log = make_fake_systemctl(self.tmp)

    def tearDown(self):
        # Restore writable bits on pump files before cleanup
        for p in (self.it87 / "pwm5", self.it87 / "pwm5_enable"):
            if p.exists():
                os.chmod(p, 0o644)
        self._tmp.cleanup()

    def base_env(self) -> dict[str, str]:
        env = os.environ.copy()
        env.update(
            {
                "PC_FANS_SYSFS": str(self.sysfs),
                "PC_FANS_MODE_FILE": str(self.mode_file),
                "XDG_RUNTIME_DIR": str(self.tmp / "runtime"),
                "SCREEN_OFF_RGB_LOCK": str(self.lock_file),
                "SCREEN_OFF_POWER_SAVED": str(self.power_saved),
                "SCREEN_OFF_SKWD_MARKER": str(self.skwd_marker),
                "POWERPROFILESCTL_BIN": str(self.ppctl_bin),
                "SYSTEMCTL_BIN": str(self.sctl_bin),
            }
        )
        return env

    def test_pump_pwm5_never_written_and_default_restores_enables(self):
        env = self.base_env()
        for level in ("0", "35", "55", "100"):
            subprocess.run([str(FANS_SH), "curve", level], env=env, check=True)
            # Pump remains untouched and read-only.
            self.assertEqual((self.it87 / "pwm5").read_text().strip(), "123")
            self.assertEqual((self.it87 / "pwm5_enable").read_text().strip(), "2")
            self.assertEqual(stat.S_IMODE((self.it87 / "pwm5").stat().st_mode), 0o444)

        # At 100%, managed channels are manual (1) and pwm=255.
        for ch in (1, 3, 4):
            self.assertEqual((self.it87 / f"pwm{ch}_enable").read_text().strip(), "1")
            self.assertEqual((self.it87 / f"pwm{ch}").read_text().strip(), "255")

        # default restores original enables (2, 2, 5) and never touches pwm5.
        subprocess.run([str(FANS_SH), "default"], env=env, check=True)
        self.assertEqual((self.it87 / "pwm1_enable").read_text().strip(), "2")
        self.assertEqual((self.it87 / "pwm3_enable").read_text().strip(), "2")
        self.assertEqual((self.it87 / "pwm4_enable").read_text().strip(), "5")
        self.assertEqual((self.it87 / "pwm5_enable").read_text().strip(), "2")

    def test_guard_once_json_does_not_write_sysfs(self):
        env = self.base_env()
        before = {
            f.name: f.read_text()
            for f in self.it87.iterdir()
            if f.name.startswith("pwm")
        }
        proc = subprocess.run(
            ["python3", str(GUARD_PY), "--once", "--json", "--sysfs", str(self.sysfs)],
            env=env,
            check=True,
            capture_output=True,
            text=True,
        )
        data = json.loads(proc.stdout)
        self.assertEqual(data["mode"], "whisper")
        self.assertEqual(data["capPct"], 35)
        self.assertFalse(data["emergency"])
        self.assertLessEqual(data["curvePct"], 35)
        self.assertAlmostEqual(data["tctlC"], 86.0)
        after = {
            f.name: f.read_text()
            for f in self.it87.iterdir()
            if f.name.startswith("pwm")
        }
        self.assertEqual(before, after)

    def test_daemon_loop_reloads_mode_live_and_restores_on_unlock(self):
        env = self.base_env()
        # Set TCTL=88C so whisper=35% (pwm1=147), auto=100% (pwm1=255)
        (self.sysfs / "class/hwmon/hwmon1/temp1_input").write_text("88000\n", encoding="utf-8")
        self.lock_file.write_text("", encoding="utf-8")
        subprocess.run([str(FANS_SH), "mode", "whisper"], env=env, check=True, stdout=subprocess.DEVNULL)

        proc = subprocess.Popen(
            ["python3", str(GUARD_PY), "--sysfs", str(self.sysfs)],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            # Wait for initial whisper write (pwm1 <= 147, enable == 1)
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if (self.it87 / "pwm1_enable").read_text().strip() == "1":
                    break
                time.sleep(0.1)
            self.assertEqual((self.it87 / "pwm1_enable").read_text().strip(), "1")
            pwm1_whisper = int((self.it87 / "pwm1").read_text().strip())
            self.assertEqual(pwm1_whisper, 89 + ((255 - 89) * 35 + 50) // 100)

            # Live mode switch to auto while monitor is still OFF!
            subprocess.run([str(FANS_SH), "mode", "auto"], env=env, check=True, stdout=subprocess.DEVNULL)
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if int((self.it87 / "pwm1").read_text().strip()) == 255:
                    break
                time.sleep(0.1)
            self.assertEqual(int((self.it87 / "pwm1").read_text().strip()), 255)
            # Pump still completely untouched.
            self.assertEqual((self.it87 / "pwm5").read_text().strip(), "123")
            self.assertEqual((self.it87 / "pwm5_enable").read_text().strip(), "2")

            # Unlock -> daemon exits and runs pc-fans.sh default
            self.lock_file.unlink()
            out, err = proc.communicate(timeout=5)
            self.assertEqual(proc.returncode, 0, f"stderr={err} stdout={out}")
            self.assertEqual((self.it87 / "pwm1_enable").read_text().strip(), "2")
            self.assertEqual((self.it87 / "pwm3_enable").read_text().strip(), "2")
            self.assertEqual((self.it87 / "pwm4_enable").read_text().strip(), "5")
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()

    def test_screen_off_extras_wallpaper_and_power_profile_lifecycle(self):
        env = self.base_env()
        # Default mode is whisper
        out = subprocess.check_output([str(FANS_SH), "mode"], env=env, text=True).strip()
        self.assertEqual(out, "whisper")

        # Invalid mode rejected
        bad = subprocess.run([str(FANS_SH), "mode", "turbo"], env=env, capture_output=True)
        self.assertEqual(bad.returncode, 64)

        # Changing mode while screen is ON (no lock) does NOT touch powerprofilesctl.
        subprocess.run([str(FANS_SH), "mode", "quiet"], env=env, check=True, stdout=subprocess.DEVNULL)
        self.assertEqual(self.pp_state.read_text().strip(), "performance")
        self.assertFalse(self.power_saved.exists())

        # Switch back to whisper before going dark.
        subprocess.run([str(FANS_SH), "mode", "whisper"], env=env, check=True, stdout=subprocess.DEVNULL)

        # Simulate dark transition (lock created by wake-on-space.py before extras dark).
        self.lock_file.write_text("", encoding="utf-8")
        subprocess.run([str(EXTRAS_SH), "dark"], env=env, check=True)
        # skwd-walld stopped & marker created
        self.assertEqual(self.skwd_active.read_text().strip(), "0")
        self.assertTrue(self.skwd_marker.exists())
        # power profile saved once ("performance") & switched to "power-saver"
        self.assertEqual(self.power_saved.read_text().strip(), "performance")
        self.assertEqual(self.pp_state.read_text().strip(), "power-saver")

        # Live mode change while dark updates powerprofilesctl without overwriting .saved!
        subprocess.run([str(FANS_SH), "mode", "quiet"], env=env, check=True, stdout=subprocess.DEVNULL)
        self.assertEqual(self.pp_state.read_text().strip(), "balanced")
        self.assertEqual(self.power_saved.read_text().strip(), "performance")

        subprocess.run([str(FANS_SH), "mode", "auto"], env=env, check=True, stdout=subprocess.DEVNULL)
        self.assertEqual(self.pp_state.read_text().strip(), "performance")
        self.assertEqual(self.power_saved.read_text().strip(), "performance")

        subprocess.run([str(FANS_SH), "mode", "whisper"], env=env, check=True, stdout=subprocess.DEVNULL)
        self.assertEqual(self.pp_state.read_text().strip(), "power-saver")

        # Wake transition restores power profile, removes .saved, starts skwd-walld --no-block, removes marker.
        subprocess.run([str(EXTRAS_SH), "wake"], env=env, check=True)
        self.lock_file.unlink(missing_ok=True)
        self.assertEqual(self.pp_state.read_text().strip(), "performance")
        self.assertFalse(self.power_saved.exists())
        self.assertEqual(self.skwd_active.read_text().strip(), "1")
        self.assertFalse(self.skwd_marker.exists())
        self.assertIn("start --no-block skwd-walld.service", self.sctl_log.read_text())

        # Second wake is idempotent when markers are gone.
        subprocess.run([str(EXTRAS_SH), "wake"], env=env, check=True)
        self.assertEqual(self.pp_state.read_text().strip(), "performance")

    def test_status_json(self):
        env = self.base_env()
        proc = subprocess.run(
            [str(FANS_SH), "status", "--json"],
            env=env,
            check=True,
            capture_output=True,
            text=True,
        )
        data = json.loads(proc.stdout)
        self.assertEqual(data["mode"], "whisper")
        self.assertFalse(data["manual"])
        self.assertEqual(len(data["fans"]), 4)
        roles = {f["channel"]: f["role"] for f in data["fans"]}
        self.assertEqual(roles, {1: "aio", 3: "case", 4: "case", 5: "pump"})


if __name__ == "__main__":
    unittest.main(verbosity=2)
