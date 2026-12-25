#!/usr/bin/env python3
"""Unit and mock-CDP regression tests for ui-session (`wt ui`)."""
from __future__ import annotations

import base64
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import unittest

PROJECTS_DIR = Path(__file__).resolve().parent.parent
UI_SESSION_PATH = PROJECTS_DIR / "ui-session"

if str(PROJECTS_DIR) not in sys.path:
    sys.path.insert(0, str(PROJECTS_DIR))


def load_ui_session():
    loader = importlib.machinery.SourceFileLoader("ui_session_mod", str(UI_SESSION_PATH))
    spec = importlib.util.spec_from_loader("ui_session_mod", loader)
    assert spec is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["ui_session_mod"] = mod
    loader.exec_module(mod)
    return mod


ui_session = load_ui_session()

TINY_PNG = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde"
    b"\x00\x00\x00\x0cIDATx\x9cc```\x00\x00\x00\x04\x00\x01\xf6\x178U"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


class _MockCdpServer:
    """Minimal loopback HTTP + RFC 6455 WebSocket server simulating Chromium CDP."""

    def __init__(self, *, dom_metrics: dict, events_on_navigate: list[dict] | None = None) -> None:
        self.dom_metrics = dom_metrics
        self.events_on_navigate = list(events_on_navigate or [])
        self.received_calls: list[dict] = []
        self._ws_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._ws_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._ws_sock.bind(("127.0.0.1", 0))
        self._ws_sock.listen(5)
        self.ws_port = self._ws_sock.getsockname()[1]
        self._stop = threading.Event()
        self._ws_thread = threading.Thread(target=self._serve_ws, daemon=True)

        ws_url = f"ws://127.0.0.1:{self.ws_port}/devtools/page/PAGE1"

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self_h):  # noqa: N802
                if self_h.path == "/json/list":
                    body = json.dumps(
                        [{"id": "PAGE1", "type": "page", "webSocketDebuggerUrl": ws_url}]
                    ).encode("utf-8")
                    self_h.send_response(200)
                    self_h.send_header("Content-Type", "application/json")
                    self_h.send_header("Content-Length", str(len(body)))
                    self_h.end_headers()
                    self_h.wfile.write(body)
                    return
                if self_h.path == "/json/version":
                    body = json.dumps({"Browser": "MockChromium", "webSocketDebuggerUrl": ws_url}).encode("utf-8")
                    self_h.send_response(200)
                    self_h.send_header("Content-Type", "application/json")
                    self_h.send_header("Content-Length", str(len(body)))
                    self_h.end_headers()
                    self_h.wfile.write(body)
                    return
                self_h.send_response(404)
                self_h.end_headers()

            def log_message(self_h, format, *args):  # noqa: A002
                return

        self._http = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.http_url = f"http://127.0.0.1:{self._http.server_address[1]}"
        self._http_thread = threading.Thread(target=self._http.serve_forever, daemon=True)

    def start(self) -> None:
        self._http_thread.start()
        self._ws_thread.start()

    def stop(self) -> None:
        self._stop.set()
        self._http.shutdown()
        self._http.server_close()
        try:
            self._ws_sock.close()
        except OSError:
            pass

    @staticmethod
    def _recv_exact(conn: socket.socket, n: int) -> bytes:
        buf = bytearray()
        while len(buf) < n:
            chunk = conn.recv(n - len(buf))
            if not chunk:
                raise EOFError
            buf.extend(chunk)
        return bytes(buf)

    @staticmethod
    def _send_text(conn: socket.socket, payload: dict) -> None:
        data = json.dumps(payload).encode("utf-8")
        header = bytearray([0x81])
        if len(data) < 126:
            header.append(len(data))
        elif len(data) < 65536:
            header.append(126)
            header.extend(struct.pack("!H", len(data)))
        else:
            header.append(127)
            header.extend(struct.pack("!Q", len(data)))
        conn.sendall(bytes(header) + data)

    def _handle_ws_client(self, conn: socket.socket) -> None:
        try:
            raw = b""
            while b"\r\n\r\n" not in raw:
                chunk = conn.recv(4096)
                if not chunk:
                    return
                raw += chunk
            headers: dict[str, str] = {}
            for line in raw.decode("iso-8859-1").split("\r\n")[1:]:
                if ":" in line:
                    k, v = line.split(":", 1)
                    headers[k.strip().lower()] = v.strip()
            key = headers["sec-websocket-key"]
            accept = base64.b64encode(
                hashlib.sha1((key + ui_session.WS_MAGIC).encode("ascii")).digest()
            ).decode("ascii")
            conn.sendall(
                (
                    "HTTP/1.1 101 Switching Protocols\r\n"
                    "Upgrade: websocket\r\n"
                    "Connection: Upgrade\r\n"
                    f"Sec-WebSocket-Accept: {accept}\r\n"
                    "\r\n"
                ).encode("ascii")
            )
            while not self._stop.is_set():
                b1, b2 = self._recv_exact(conn, 2)
                opcode = b1 & 0x0F
                masked = bool(b2 & 0x80)
                length = b2 & 0x7F
                if length == 126:
                    length = struct.unpack("!H", self._recv_exact(conn, 2))[0]
                elif length == 127:
                    length = struct.unpack("!Q", self._recv_exact(conn, 8))[0]
                mask = self._recv_exact(conn, 4) if masked else b""
                payload = self._recv_exact(conn, length) if length else b""
                if masked:
                    payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
                if opcode == 0x8:
                    return
                if opcode != 0x1:
                    continue
                msg = json.loads(payload.decode("utf-8"))
                self.received_calls.append(msg)
                method = msg["method"]
                msg_id = msg["id"]
                if method == "Page.navigate":
                    self._send_text(conn, {"id": msg_id, "result": {"frameId": "F1"}})
                    for ev in self.events_on_navigate:
                        self._send_text(conn, ev)
                    self._send_text(conn, {"method": "Page.loadEventFired", "params": {"timestamp": 1.0}})
                elif method == "Runtime.evaluate":
                    self._send_text(
                        conn,
                        {"id": msg_id, "result": {"result": {"type": "object", "value": self.dom_metrics}}},
                    )
                elif method == "Page.captureScreenshot":
                    self._send_text(
                        conn,
                        {"id": msg_id, "result": {"data": base64.b64encode(TINY_PNG).decode("ascii")}},
                    )
                else:
                    self._send_text(conn, {"id": msg_id, "result": {}})
        except (EOFError, OSError):
            return
        finally:
            conn.close()

    def _serve_ws(self) -> None:
        self._ws_sock.settimeout(0.2)
        while not self._stop.is_set():
            try:
                conn, _ = self._ws_sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            threading.Thread(target=self._handle_ws_client, args=(conn,), daemon=True).start()


class UiSessionTests(unittest.TestCase):
    def test_help_contract_is_sharp_prompt_surface(self) -> None:
        res = subprocess.run(
            [sys.executable, str(UI_SESSION_PATH), "--help"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        out = res.stdout
        for token in (
            "--app",
            "--theme",
            "{dark,light}",
            "--capture",
            "--strict-probe",
            "--dry-run",
            "entry-probe.json",
            "Examples:",
            "wt ui -- --app",
            "Exit codes:",
            "130",
        ):
            self.assertIn(token, out)

    def test_parser_theme_default_dark_and_explicit_light(self) -> None:
        parser = ui_session.build_parser()
        default_args = parser.parse_args(["--app", "web"])
        self.assertEqual(default_args.theme, "dark")
        light_args = parser.parse_args(["--app", "web", "--theme", "light", "--capture"])
        self.assertEqual(light_args.theme, "light")
        self.assertTrue(light_args.capture)
        with self.assertRaises(SystemExit) as ctx:
            parser.parse_args(["--app", "web", "--theme", "sepia"])
        self.assertEqual(ctx.exception.code, 2)

    def test_chromium_args_and_emulated_media_theme_enforcement(self) -> None:
        dark_args = ui_session.build_chromium_args("/usr/bin/chromium", Path("/tmp/b"), "dark")
        self.assertIn("--force-dark-mode", dark_args)
        self.assertIn("--blink-settings=preferredColorScheme=0", dark_args)
        self.assertNotIn("--disable-features=WebContentsForceDark", dark_args)

        light_args = ui_session.build_chromium_args("/usr/bin/chromium", Path("/tmp/b"), "light")
        self.assertNotIn("--force-dark-mode", light_args)
        self.assertIn("--disable-features=WebContentsForceDark", light_args)
        self.assertIn("--blink-settings=preferredColorScheme=1", light_args)

        self.assertEqual(
            ui_session.build_emulated_media_params("dark"),
            {"features": [{"name": "prefers-color-scheme", "value": "dark"}]},
        )
        self.assertEqual(
            ui_session.build_emulated_media_params("light"),
            {"features": [{"name": "prefers-color-scheme", "value": "light"}]},
        )

    def test_dry_run_propagates_default_dark_and_explicit_light(self) -> None:
        from contextlib import ExitStack
        import io
        from unittest import mock

        with tempfile.TemporaryDirectory(prefix="test-ui-dry-") as tmp:
            repo = Path(tmp) / "repo"
            repo.mkdir()
            subprocess.run(["git", "init", "-b", "main"], cwd=repo, check=True, stdout=subprocess.DEVNULL)
            subprocess.run(["git", "remote", "add", "origin", "https://example.invalid/org/demo.git"], cwd=repo, check=True)
            cfg = Path(tmp) / "projects.local.json"
            cfg.write_text(
                json.dumps(
                    {
                        "repos": {
                            "demo": {
                                "remote_suffix": "org/demo",
                                "apps": {
                                    "web": {"directory": "apps/web", "profile": "web", "entry_path": "/"},
                                },
                            }
                        }
                    }
                ),
                encoding="utf-8",
            )
            fake_guard = Path(tmp) / "fake-guard"
            fake_guard.write_text(
                "#!/usr/bin/env python3\nimport sys\n",
                encoding="utf-8",
            )
            fake_guard.chmod(0o755)

            orig_cwd = os.getcwd()
            try:
                os.chdir(repo)
                guard_cmds: list[list[str]] = []
                orig_run = ui_session.subprocess.run

                def spy_run(cmd, *args, **kwargs):
                    if isinstance(cmd, list) and cmd and str(cmd[0]) == str(fake_guard):
                        guard_cmds.append(list(cmd))
                    return orig_run(cmd, *args, **kwargs)

                with mock.patch.dict(os.environ, {"WORKTRUNK_PROJECTS_CONFIG": str(cfg)}), mock.patch.object(
                    ui_session, "GUARD", fake_guard
                ), mock.patch.object(ui_session.subprocess, "run", side_effect=spy_run):
                    buf_dark = io.StringIO()
                    with mock.patch("sys.stdout", buf_dark):
                        rc = ui_session.main(ExitStack(), ["--app", "web", "--dry-run"])
                    self.assertEqual(rc, 0)
                    meta_dark = json.loads(buf_dark.getvalue().splitlines()[0])
                    self.assertEqual(meta_dark["theme"], "dark")
                    self.assertFalse(meta_dark["capture"])
                    self.assertFalse(meta_dark["strict_probe"])

                    buf_light = io.StringIO()
                    with mock.patch("sys.stdout", buf_light):
                        rc = ui_session.main(
                            ExitStack(),
                            ["--app", "web", "--theme", "light", "--capture", "--strict-probe", "--dry-run"],
                        )
                    self.assertEqual(rc, 0)
                    meta_light = json.loads(buf_light.getvalue().splitlines()[0])
                    self.assertEqual(meta_light["theme"], "light")
                    self.assertTrue(meta_light["capture"])
                    self.assertTrue(meta_light["strict_probe"])

                    self.assertEqual(len(guard_cmds), 2)
                    self.assertIn("--theme", guard_cmds[0])
                    self.assertEqual(guard_cmds[0][guard_cmds[0].index("--theme") + 1], "dark")
                    self.assertEqual(guard_cmds[1][guard_cmds[1].index("--theme") + 1], "light")
                    self.assertIn("--capture", guard_cmds[1])
                    self.assertIn("--strict-probe", guard_cmds[1])
            finally:
                os.chdir(orig_cwd)

    def test_capture_with_cdp_dark_pass_and_probe_schema(self) -> None:
        server = _MockCdpServer(
            dom_metrics={
                "media_prefers_color_scheme": "dark",
                "document_color_scheme": "dark",
                "viewport_width": 1280,
                "scroll_width": 1280,
                "horizontal_overflow_px": 0,
                "outer_html": "<html class='dark-mode'><body>ok</body></html>",
            },
            events_on_navigate=[
                {
                    "method": "Network.requestWillBeSent",
                    "params": {"requestId": "1", "type": "Document", "request": {"url": "http://localhost:3000/", "method": "GET"}},
                },
                {
                    "method": "Network.responseReceived",
                    "params": {"requestId": "1", "type": "Document", "response": {"url": "http://localhost:3000/", "status": 200, "statusText": "OK"}},
                },
            ],
        )
        server.start()
        try:
            with tempfile.TemporaryDirectory(prefix="test-ui-cap-") as tmp:
                artifacts = Path(tmp)
                report = ui_session.capture_with_cdp(
                    server.http_url,
                    "http://localhost:3000/",
                    "dark",
                    artifacts,
                    timeout=5.0,
                    settle_seconds=0.05,
                )
                self.assertTrue((artifacts / "entry.png").is_file())
                self.assertTrue((artifacts / "entry.png").read_bytes().startswith(b"\x89PNG\r\n\x1a\n"))
                self.assertTrue((artifacts / "entry-dom.html").is_file())
                probe_path = artifacts / "entry-probe.json"
                self.assertTrue(probe_path.is_file())
                on_disk = json.loads(probe_path.read_text(encoding="utf-8"))
                self.assertEqual(on_disk, report)
                self.assertTrue(report["ok"])
                self.assertEqual(report["theme_requested"], "dark")
                self.assertEqual(report["computed_color_scheme"], "dark")
                self.assertEqual(report["horizontal_overflow_px"], 0)
                self.assertEqual(report["console_errors"], [])
                self.assertEqual(report["console_error_count"], 0)
                self.assertEqual(report["failed_requests"], [])
                self.assertEqual(report["failed_request_count"], 0)
                self.assertEqual(report["failures"], [])

                # Verify CDP Emulation.setEmulatedMedia was invoked with prefers-color-scheme=dark
                emulation_calls = [c for c in server.received_calls if c.get("method") == "Emulation.setEmulatedMedia"]
                self.assertEqual(len(emulation_calls), 1)
                self.assertEqual(
                    emulation_calls[0]["params"],
                    {"features": [{"name": "prefers-color-scheme", "value": "dark"}]},
                )
        finally:
            server.stop()

    def test_capture_with_cdp_detects_probe_failures_and_light_theme(self) -> None:
        server = _MockCdpServer(
            dom_metrics={
                "media_prefers_color_scheme": "light",
                "document_color_scheme": "only dark",
                "viewport_width": 1280,
                "scroll_width": 1344,
                "horizontal_overflow_px": 64,
                "outer_html": "<html><body>broken</body></html>",
            },
            events_on_navigate=[
                {
                    "method": "Runtime.consoleAPICalled",
                    "params": {"type": "error", "args": [{"type": "string", "value": "Hydration mismatch"}]},
                },
                {
                    "method": "Runtime.exceptionThrown",
                    "params": {
                        "exceptionDetails": {
                            "text": "Uncaught",
                            "url": "http://localhost:3000/app.js",
                            "lineNumber": 42,
                            "exception": {"description": "TypeError: boom"},
                        }
                    },
                },
                {
                    "method": "Network.requestWillBeSent",
                    "params": {"requestId": "r1", "type": "XHR", "request": {"url": "http://localhost:3000/api/me", "method": "GET"}},
                },
                {
                    "method": "Network.responseReceived",
                    "params": {
                        "requestId": "r1",
                        "type": "XHR",
                        "response": {"url": "http://localhost:3000/api/me", "status": 500, "statusText": "Internal Server Error"},
                    },
                },
                {
                    "method": "Network.requestWillBeSent",
                    "params": {"requestId": "r2", "type": "Script", "request": {"url": "http://localhost:3000/chunk.js", "method": "GET"}},
                },
                {
                    "method": "Network.loadingFailed",
                    "params": {"requestId": "r2", "type": "Script", "errorText": "net::ERR_CONNECTION_REFUSED", "canceled": False},
                },
                # Canceled ERR_ABORTED should be ignored as non-failure
                {
                    "method": "Network.loadingFailed",
                    "params": {"requestId": "r3", "type": "Fetch", "errorText": "net::ERR_ABORTED", "canceled": True},
                },
            ],
        )
        server.start()
        try:
            with tempfile.TemporaryDirectory(prefix="test-ui-fail-") as tmp:
                artifacts = Path(tmp)
                report = ui_session.capture_with_cdp(
                    server.http_url,
                    "http://localhost:3000/",
                    "light",
                    artifacts,
                    timeout=5.0,
                    settle_seconds=0.05,
                )
                self.assertFalse(report["ok"])
                self.assertEqual(report["theme_requested"], "light")
                self.assertEqual(report["computed_color_scheme"], "dark")
                self.assertEqual(report["horizontal_overflow_px"], 64)
                self.assertEqual(report["console_error_count"], 2)
                self.assertEqual(report["failed_request_count"], 2)
                self.assertEqual(
                    set(report["failures"]),
                    {"theme_matches", "no_horizontal_overflow", "no_console_errors", "no_failed_requests"},
                )
                summary = ui_session.probe_summary(report)
                self.assertFalse(summary["ok"])
                self.assertEqual(summary["console_error_count"], 2)
                self.assertEqual(summary["failed_request_count"], 2)

                emulation_calls = [c for c in server.received_calls if c.get("method") == "Emulation.setEmulatedMedia"]
                self.assertEqual(
                    emulation_calls[0]["params"],
                    {"features": [{"name": "prefers-color-scheme", "value": "light"}]},
                )
        finally:
            server.stop()

    def test_apply_theme_to_cdp_interactive_session(self) -> None:
        server = _MockCdpServer(dom_metrics={})
        server.start()
        try:
            state = ui_session.apply_theme_to_cdp(server.http_url, "dark", timeout=5.0)
            self.assertEqual(state["theme"], "dark")
            self.assertTrue(state["emulated_media_applied"])
            emulation_calls = [c for c in server.received_calls if c.get("method") == "Emulation.setEmulatedMedia"]
            self.assertEqual(len(emulation_calls), 1)
            self.assertEqual(
                emulation_calls[0]["params"],
                {"features": [{"name": "prefers-color-scheme", "value": "dark"}]},
            )
        finally:
            server.stop()


if __name__ == "__main__":
    unittest.main()
