#!/usr/bin/env python3
"""Deterministic unit tests for desktop-sandbox wl_compositor preflight (DSB-WL-PROTO).

Never launches Hyprland, Gamescope, or live desktop sessions: uses a local AF_UNIX
mock Wayland wire-protocol server and mocked protocol outputs.
"""
from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import unittest

REPO = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = REPO / "agents/skills/desktop-sandbox/scripts"
CHECK_WORKSPACES = SCRIPTS_DIR / "check-workspaces.py"
VD_RUN = SCRIPTS_DIR / "vd-run.sh"


def _load_check_workspaces():
    spec = importlib.util.spec_from_file_location("check_workspaces_mod", CHECK_WORKSPACES)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["check_workspaces_mod"] = mod
    spec.loader.exec_module(mod)
    return mod


cw = _load_check_workspaces()


def _pack_wl_global(name: int, interface: str, version: int) -> bytes:
    raw = interface.encode("utf-8") + b"\x00"
    str_len = len(raw)
    padded = raw + b"\x00" * ((4 - (str_len % 4)) % 4)
    payload = struct.pack("=II", name, str_len) + padded + struct.pack("=I", version)
    size = 8 + len(payload)
    return struct.pack("=II", 2, (size << 16) | 0) + payload


def _pack_wl_callback_done(callback_data: int = 1) -> bytes:
    return struct.pack("=III", 3, (12 << 16) | 0, callback_data)


class _MockWaylandServer:
    """Minimal AF_UNIX server speaking wl_display::get_registry + sync."""

    def __init__(self, socket_path: Path, advertised_globals: list[tuple[int, str, int]]) -> None:
        self.socket_path = socket_path
        self.advertised_globals = advertised_globals
        self._sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self._sock.bind(str(socket_path))
        self._sock.listen(5)
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._serve, daemon=True)

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        try:
            self._sock.close()
        except OSError:
            pass

    def _serve(self) -> None:
        self._sock.settimeout(0.2)
        while not self._stop.is_set():
            try:
                conn, _ = self._sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                conn.settimeout(1.0)
                data = conn.recv(64)
                if len(data) >= 24:
                    out = bytearray()
                    for name, iface, version in self.advertised_globals:
                        out.extend(_pack_wl_global(name, iface, version))
                    out.extend(_pack_wl_callback_done())
                    conn.sendall(bytes(out))
            except OSError:
                pass
            finally:
                conn.close()


class DesktopSandboxWlPreflightTests(unittest.TestCase):
    def test_evaluate_v5_vs_v6_emits_dsb_wl_proto_finding(self) -> None:
        res = cw.evaluate_wl_compositor_preflight(
            {"wl_compositor": 5, "wl_shm": 1},
            required_version=6,
            socket_path="/tmp/ow-mock/wayland-0",
            headless=True,
        )
        self.assertFalse(res["ok"])
        self.assertEqual(res["server_version"], 5)
        self.assertEqual(res["required_version"], 6)
        finding = res["finding"]
        self.assertEqual(set(finding.keys()), {"code", "severity", "evidence", "fix_hint"})
        self.assertEqual(finding["code"], "DSB-WL-PROTO")
        self.assertEqual(finding["severity"], "error")
        self.assertIn("wl_compositor v5", finding["evidence"])
        self.assertIn("required v6", finding["evidence"])
        self.assertIn("headless Gamescope", finding["evidence"])
        self.assertTrue(finding["fix_hint"].strip())

    def test_evaluate_v6_passes(self) -> None:
        res = cw.evaluate_wl_compositor_preflight(
            {"wl_compositor": 6, "wl_shm": 2},
            required_version=6,
            socket_path="/tmp/ow-mock/wayland-0",
        )
        self.assertTrue(res["ok"])
        self.assertEqual(res["server_version"], 6)
        self.assertIsNone(res["finding"])

    def test_parse_wayland_info_globals_helper(self) -> None:
        sample = (
            "interface: 'wl_compositor', version: 5, name: 1\n"
            "interface: 'wl_shm', version: 1, name: 2\n"
        )
        parsed = cw.parse_wayland_info_globals(sample)
        self.assertEqual(parsed, {"wl_compositor": 5, "wl_shm": 1})

    def test_wire_probe_cli_fails_fast_on_v5_and_passes_on_v6(self) -> None:
        with tempfile.TemporaryDirectory(prefix="ow-wl-") as tmp:
            v5_sock = Path(tmp) / "wl-v5"
            v6_sock = Path(tmp) / "wl-v6"
            srv5 = _MockWaylandServer(v5_sock, [(1, "wl_compositor", 5), (2, "wl_shm", 1)])
            srv6 = _MockWaylandServer(v6_sock, [(1, "wl_compositor", 6), (2, "wl_shm", 2)])
            srv5.start()
            srv6.start()
            try:
                res5 = subprocess.run(
                    [
                        sys.executable,
                        str(CHECK_WORKSPACES),
                        "--probe-wayland",
                        "--wayland-socket",
                        str(v5_sock),
                        "--headless",
                        "--json",
                    ],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(res5.returncode, 2, res5.stderr + res5.stdout)
                data5 = json.loads(res5.stdout)
                self.assertFalse(data5["ok"])
                self.assertEqual(data5["server_version"], 5)
                self.assertEqual(data5["finding"]["code"], "DSB-WL-PROTO")

                res6 = subprocess.run(
                    [
                        sys.executable,
                        str(CHECK_WORKSPACES),
                        "--probe-wayland",
                        "--wayland-socket",
                        str(v6_sock),
                        "--json",
                    ],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(res6.returncode, 0, res6.stderr + res6.stdout)
                data6 = json.loads(res6.stdout)
                self.assertTrue(data6["ok"])
                self.assertEqual(data6["server_version"], 6)
                self.assertIsNone(data6["finding"])
            finally:
                srv5.stop()
                srv6.stop()

    def test_vd_run_hypr_fails_fast_before_launching_hyprland_on_v5_socket(self) -> None:
        with tempfile.TemporaryDirectory(prefix="ow-vd-") as tmp:
            tmp_path = Path(tmp)
            fake_home = tmp_path / "home"
            fake_home.mkdir()
            runtime_dir = tmp_path / "run"
            runtime_dir.mkdir(mode=0o700)
            wl_sock = runtime_dir / "wayland-0"

            # Put a canary Hyprland binary on PATH that creates a marker file if EVER invoked.
            fake_bin = tmp_path / "bin"
            fake_bin.mkdir()
            canary = tmp_path / "hyprland-was-called"
            fake_hypr = fake_bin / "Hyprland"
            fake_hypr.write_text(
                f"#!/usr/bin/env bash\ntouch {canary}\nexit 99\n",
                encoding="utf-8",
            )
            fake_hypr.chmod(0o755)
            preflight_out = tmp_path / "wl-preflight.json"

            srv5 = _MockWaylandServer(wl_sock, [(1, "wl_compositor", 5), (2, "wl_shm", 1)])
            srv5.start()
            try:
                env = {
                    **os.environ,
                    "HOME": str(fake_home),
                    "XDG_RUNTIME_DIR": str(runtime_dir),
                    "WAYLAND_DISPLAY": "wayland-0",
                    "VD_WL_HEADLESS": "1",
                    "VD_WL_PREFLIGHT_OUT": str(preflight_out),
                    "PATH": f"{fake_bin}:{os.environ.get('PATH', '')}",
                }
                res = subprocess.run(
                    ["bash", str(VD_RUN), "--hypr", "true"],
                    env=env,
                    capture_output=True,
                    text=True,
                    check=False,
                )
                vd_match = re.search(r"\[vd\] песочница: (/tmp/vd-[^\s]+)", res.stderr)
                try:
                    self.assertEqual(res.returncode, 2, res.stderr + res.stdout)
                    self.assertFalse(canary.exists(), "Hyprland must NOT be launched when wl_compositor < v6")
                    self.assertIn("DSB-WL-PROTO", res.stderr)
                    self.assertIn("fix_hint:", res.stderr)
                    self.assertTrue(preflight_out.is_file())
                    preflight = json.loads(preflight_out.read_text(encoding="utf-8"))
                    self.assertFalse(preflight["ok"])
                    self.assertEqual(preflight["server_version"], 5)
                    self.assertEqual(preflight["finding"]["code"], "DSB-WL-PROTO")
                finally:
                    if vd_match:
                        shutil.rmtree(vd_match.group(1), ignore_errors=True)
            finally:
                srv5.stop()


if __name__ == "__main__":
    unittest.main()
