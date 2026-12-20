#!/usr/bin/env python3
"""Screen Off cooling guard: EWMA-smoothed noise modes with hard thermal override."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import time


BASE = Path(__file__).resolve().parent
SENSORS = {"k10temp": "TCTL", "nvme": "NVME", "nvidia": "GPU"}
VALID_MODES = ("whisper", "quiet", "auto")

DEFAULT_MODE_CURVES = {
    "whisper": {
        "CAP": 35,
        "TCTL": 74, "TCTL_FULL": 88,
        "GPU": 66, "GPU_FULL": 78,
        "NVME": 65, "NVME_FULL": 72,
    },
    "quiet": {
        "CAP": 55,
        "TCTL": 72, "TCTL_FULL": 88,
        "GPU": 65, "GPU_FULL": 78,
        "NVME": 65, "NVME_FULL": 72,
    },
    "auto": {
        "CAP": 100,
        "TCTL": 70, "TCTL_FULL": 85,
        "GPU": 65, "GPU_FULL": 80,
        "NVME": 65, "NVME_FULL": 75,
    },
}

DEFAULT_EMERGENCY = {
    "TCTL": 90, "TCTL_CLEAR": 86,
    "GPU": 82, "GPU_CLEAR": 78,
    "NVME": 74, "NVME_CLEAR": 70,
}


def marker_path() -> Path:
    override = os.environ.get("SCREEN_OFF_RGB_LOCK")
    if override:
        return Path(override)
    return Path(os.environ.get("XDG_RUNTIME_DIR", "/tmp")) / "screen-off-rgb.lock"


def mode_file_path() -> Path:
    override = os.environ.get("PC_FANS_MODE_FILE")
    if override:
        return Path(override)
    state_home = os.environ.get("XDG_STATE_HOME")
    base = Path(state_home) if state_home else (Path.home() / ".local/state")
    return base / "pc-fans/screen-off-mode"


def read_config(conf_path: Path | None = None) -> dict:
    path = conf_path or (BASE / "pc-fans.conf")
    text = path.read_text(encoding="utf-8")
    raw = {
        key: value
        for key, value in re.findall(
            r"^GUARD_([A-Z0-9_]+)=([^\s#]+)[ \t]*(?:#.*)?$", text, re.MULTILINE
        )
    }

    def get_int(key: str, default: int) -> int:
        return int(raw[key]) if key in raw else default

    default_mode = raw.get("DEFAULT_MODE", "whisper")
    if default_mode not in VALID_MODES:
        raise ValueError(f"неверный GUARD_DEFAULT_MODE: {default_mode}")

    interval = get_int("INTERVAL", 2)
    if not 1 <= interval <= 5:
        raise ValueError("неверный интервал опроса")

    alpha_pct = get_int("TCTL_EWMA_ALPHA_PCT", 25)
    if not 1 <= alpha_pct <= 100:
        raise ValueError(f"неверный GUARD_TCTL_EWMA_ALPHA_PCT: {alpha_pct}")

    modes: dict[str, dict[str, int]] = {}
    for mode in VALID_MODES:
        prefix = mode.upper() + "_"
        defaults = DEFAULT_MODE_CURVES[mode]
        mcfg: dict[str, int] = {
            "CAP": get_int(prefix + "CAP", defaults["CAP"]),
        }
        if not 0 <= mcfg["CAP"] <= 100:
            raise ValueError(f"неверный потолок {mode}: {mcfg['CAP']}")
        for sensor in SENSORS.values():
            # For auto, also honor legacy GUARD_TCTL / GUARD_TCTL_FULL keys.
            legacy_start = get_int(sensor, defaults[sensor]) if mode == "auto" else defaults[sensor]
            legacy_full = (
                get_int(sensor + "_FULL", defaults[sensor + "_FULL"])
                if mode == "auto"
                else defaults[sensor + "_FULL"]
            )
            start = get_int(prefix + sensor, legacy_start)
            full = get_int(prefix + sensor + "_FULL", legacy_full)
            if not 0 < start < full:
                raise ValueError(f"неверные пороги {mode}/{sensor}: {start}..{full}")
            mcfg[sensor] = start
            mcfg[sensor + "_FULL"] = full
        modes[mode] = mcfg

    emerg: dict[str, int] = {}
    for sensor in SENSORS.values():
        trig = get_int("EMERG_" + sensor, DEFAULT_EMERGENCY[sensor])
        clear = get_int("EMERG_" + sensor + "_CLEAR", DEFAULT_EMERGENCY[sensor + "_CLEAR"])
        if not 0 < clear < trig:
            raise ValueError(f"неверные аварийные пороги {sensor}: {clear}..{trig}")
        emerg[sensor] = trig
        emerg[sensor + "_CLEAR"] = clear

    return {
        "DEFAULT_MODE": default_mode,
        "INTERVAL": interval,
        "EWMA_ALPHA": alpha_pct / 100.0,
        "MODES": modes,
        "EMERGENCY": emerg,
    }


def read_mode(default_mode: str = "whisper", path: Path | None = None) -> str:
    target = path or mode_file_path()
    try:
        value = target.read_text(encoding="utf-8").strip()
    except OSError:
        return default_mode
    return value if value in VALID_MODES else default_mode


def gpu_temperature() -> float:
    # У дискретной RTX нет hwmon. amdgpu/edge — встроенная графика процессора.
    result = subprocess.run(
        ["/usr/bin/nvidia-smi", "--query-gpu=temperature.gpu", "--format=csv,noheader,nounits"],
        check=True, timeout=2, stdout=subprocess.PIPE, text=True,
    )
    return max(float(line) for line in result.stdout.splitlines() if line.strip())


def sensor_values(root: Path) -> dict[str, float]:
    readings: dict[str, float] = {}
    for device in (root / "class/hwmon").glob("hwmon*"):
        name_file = device / "name"
        if not name_file.is_file():
            continue
        name = name_file.read_text().strip()
        if name not in SENSORS:
            continue
        value = int((device / "temp1_input").read_text()) / 1000.0
        if not 0 < value < 150:
            raise ValueError(f"некорректная температура {name}: {value}")
        key = SENSORS[name]
        readings[key] = max(readings.get(key, 0.0), value)
    # Изолированное дерево --sysfs получает GPU из своего hwmon/nvidia,
    # никогда не подмешивая в сценарий температуру настоящей видеокарты.
    if root == Path("/sys"):
        readings["GPU"] = gpu_temperature()
    for key in SENSORS.values():
        if not 0 < readings.get(key, 0.0) < 150:
            raise ValueError(f"нет достоверной температуры {key}")
    return readings


def demand(temp: float, start: float, full: float, cap: int = 100) -> int:
    # Процент пути от индивидуального минимума до 255, ограниченный cap.
    if cap <= 0 or temp < start:
        return 0
    if cap == 1:
        return 1
    return min(cap, 1 + round((cap - 1) * (temp - start) / (full - start)))


@dataclass
class Decision:
    mode: str
    cap: int
    emergency: bool
    target: int
    level: int
    raw_temps: dict[str, float]
    tctl_ewma: float

    def to_dict(self) -> dict:
        return {
            "mode": self.mode,
            "capPct": self.cap,
            "emergency": self.emergency,
            "curvePct": self.level,
            "targetPct": self.target,
            "tctlC": round(self.raw_temps["TCTL"], 1),
            "tctlEwmaC": round(self.tctl_ewma, 1),
            "gpuC": round(self.raw_temps["GPU"], 1),
            "nvmeC": round(self.raw_temps["NVME"], 1),
        }

    def format_line(self) -> str:
        return (
            f"tctl={self.raw_temps['TCTL']:.1f}(ewma={self.tctl_ewma:.1f}) "
            f"gpu={self.raw_temps['GPU']:.1f} nvme={self.raw_temps['NVME']:.1f} "
            f"mode={self.mode} cap={self.cap}% emerg={int(self.emergency)} "
            f"curve={self.level}%"
        )


class GuardController:
    """Stateful cooling decision engine (EWMA + mode caps + hard thermal override)."""

    def __init__(self, config: dict):
        self.config = config
        self.tctl_ewma: float | None = None
        self.emergency: bool = False
        self.previous_level: int | None = None

    def step(self, raw_temps: dict[str, float], mode: str) -> Decision:
        if mode not in VALID_MODES:
            mode = self.config["DEFAULT_MODE"]

        alpha = self.config["EWMA_ALPHA"]
        if self.tctl_ewma is None:
            self.tctl_ewma = raw_temps["TCTL"]
        else:
            self.tctl_ewma = alpha * raw_temps["TCTL"] + (1.0 - alpha) * self.tctl_ewma

        emerg_cfg = self.config["EMERGENCY"]
        if any(raw_temps[k] >= emerg_cfg[k] for k in ("TCTL", "GPU", "NVME")):
            self.emergency = True
        elif self.emergency and all(
            raw_temps[k] < emerg_cfg[k + "_CLEAR"] for k in ("TCTL", "GPU", "NVME")
        ):
            self.emergency = False

        mode_cfg = self.config["MODES"][mode]
        cap = mode_cfg["CAP"]

        if self.emergency:
            # Break soft cap immediately using RAW instantaneous temps against full curve.
            auto_cfg = self.config["MODES"]["auto"]
            target = max(
                demand(raw_temps[k], auto_cfg[k], auto_cfg[k + "_FULL"], 100)
                for k in ("TCTL", "GPU", "NVME")
            )
            if cap < 100 and target <= cap:
                target = min(100, cap + 15)
            effective_cap = 100
        else:
            eff_temps = {
                "TCTL": self.tctl_ewma,
                "GPU": raw_temps["GPU"],
                "NVME": raw_temps["NVME"],
            }
            target = max(
                demand(eff_temps[k], mode_cfg[k], mode_cfg[k + "_FULL"], cap)
                for k in ("TCTL", "GPU", "NVME")
            )
            effective_cap = cap

        # Нагрев отрабатываем сразу, вниз — не более 5 пунктов за опрос.
        level = target if self.previous_level is None else max(target, self.previous_level - 5)
        self.previous_level = level

        return Decision(
            mode=mode,
            cap=effective_cap,
            emergency=self.emergency,
            target=target,
            level=level,
            raw_temps=dict(raw_temps),
            tctl_ewma=self.tctl_ewma,
        )


def heartbeat() -> None:
    address = os.environ.get("NOTIFY_SOCKET")
    if address:
        if address.startswith("@"):
            address = "\0" + address[1:]
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as sock:
            sock.sendto(b"WATCHDOG=1", address)


def fans(root: Path, *args: str) -> None:
    subprocess.run(
        [BASE / "pc-fans.sh", *args],
        check=True,
        timeout=2,
        env={**os.environ, "PC_FANS_SYSFS": str(root)},
    )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--once", action="store_true", help="показать решение без записи в sysfs")
    parser.add_argument("--json", action="store_true", help="вывести решение в формате JSON")
    parser.add_argument("--mode", choices=VALID_MODES, default=None,
                        help="переопределить режим (для --once/отладки)")
    parser.add_argument("--sysfs", type=Path, default=os.environ.get("PC_FANS_SYSFS", "/sys"),
                        help="корень sysfs (в изолированном дереве нужен hwmon nvidia)")
    args = parser.parse_args()

    config = read_config()
    controller = GuardController(config)
    marker = marker_path()
    last_written_level: int | None = None
    last_logged_key: tuple | None = None

    try:
        while args.once or marker.exists():
            temps = sensor_values(args.sysfs)
            mode = args.mode or read_mode(config["DEFAULT_MODE"])
            decision = controller.step(temps, mode)

            if not args.once and decision.level != last_written_level:
                if not marker.exists():
                    break
                fans(args.sysfs, "curve", str(decision.level))
                last_written_level = decision.level

            log_key = (decision.level, decision.mode, decision.emergency)
            if args.once or log_key != last_logged_key:
                if args.json:
                    print(json.dumps(decision.to_dict(), ensure_ascii=False), flush=True)
                else:
                    print(decision.format_line(), flush=True)
                last_logged_key = log_key

            if args.once:
                return
            heartbeat()
            time.sleep(config["INTERVAL"])
    finally:
        # При SIGKILL/зависании эту же идемпотентную операцию выполнит systemd.
        if not args.once:
            fans(args.sysfs, "default")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        sys.exit(f"pc-fans-guard: {error}")
