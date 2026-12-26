#!/usr/bin/env python3
"""Unit tests for local/bin/tern-voice-dictate against a local loopback companion stub."""
from __future__ import annotations

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.parse

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "local/bin/tern-voice-dictate"

ALLOWED_DRAFT_KEYS = {"text", "mode", "context"}
ALLOWED_CONTEXT_KEYS = {
    "cwd",
    "repo",
    "branch",
    "harness",
    "paneTitle",
    "recentSummary",
    "mode",
    "vanishedContext",
    "files",
    "skills",
    "styleHint",
}
ALLOWED_STT_QUERY_KEYS = {"format", "repo", "epoch"}


class _StubCompanion:
    def __init__(self, expected_token: str) -> None:
        self.expected_token = expected_token
        self.stt_calls: list[dict] = []
        self.rewrite_calls: list[dict] = []
        self.health_calls: int = 0
        self.stt_status = 200
        self.stt_reply: dict = {
            "ok": True,
            "text": "посмотри p2p-frontend",
            "rawText": "посмотри p2nd",
            "noSpeech": False,
            "historyId": "stt-hist-1",
        }
        self.rewrite_status = 200
        self.rewrite_delay = 0.0
        self.rewrite_reply: dict = {
            "text": "Посмотри p2p-frontend и проверь дифф.",
            "changed": True,
            "latencyMs": 42,
            "route": "omp",
            "historyId": "rew-hist-2",
        }
        self.redirect_stt = False

        stub = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args) -> None:  # pragma: no cover
                return

            def _send_json(self, status: int, body: dict) -> None:
                raw = json.dumps(body, ensure_ascii=False).encode("utf-8")
                try:
                    self.send_response(status)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(raw)))
                    self.end_headers()
                    self.wfile.write(raw)
                except (BrokenPipeError, ConnectionResetError):
                    return

            def _check_auth(self) -> bool:
                return self.headers.get("Authorization") == f"Bearer {stub.expected_token}"

            def do_GET(self) -> None:
                parsed = urllib.parse.urlparse(self.path)
                if parsed.path == "/v1/health":
                    stub.health_calls += 1
                    self._send_json(
                        200,
                        {
                            "ok": True,
                            "stt": {"ok": True, "model": "gigaam-v4-e2e-rnnt"},
                            "enhancerRoute": "omp",
                            "ringAvailable": True,
                            "handoffAvailable": True,
                        },
                    )
                    return
                self._send_json(404, {"ok": False, "error": "not_found"})

            def do_POST(self) -> None:
                parsed = urllib.parse.urlparse(self.path)
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length > 0 else b""

                if not self._check_auth():
                    self._send_json(401, {"ok": False, "error": "unauthorized"})
                    return

                if parsed.path == "/v1/stt":
                    if stub.redirect_stt:
                        self.send_response(302)
                        self.send_header("Location", "http://example.com/leak")
                        self.end_headers()
                        return
                    query = dict(urllib.parse.parse_qsl(parsed.query, keep_blank_values=True))
                    if not set(query).issubset(ALLOWED_STT_QUERY_KEYS):
                        self._send_json(400, {"ok": False, "error": "invalid_request"})
                        return
                    stub.stt_calls.append(
                        {
                            "query": query,
                            "content_type": self.headers.get("Content-Type", ""),
                            "size": len(body),
                            "auth": self.headers.get("Authorization", ""),
                        }
                    )
                    self._send_json(stub.stt_status, stub.stt_reply)
                    return

                if parsed.path == "/v1/rewrite":
                    if stub.rewrite_delay > 0:
                        time.sleep(stub.rewrite_delay)
                    try:
                        payload = json.loads(body.decode("utf-8"))
                    except Exception:
                        self._send_json(400, {"ok": False, "error": "invalid_request"})
                        return
                    if not isinstance(payload, dict) or not set(payload).issubset(ALLOWED_DRAFT_KEYS):
                        self._send_json(400, {"ok": False, "error": "invalid_request"})
                        return
                    ctx = payload.get("context")
                    if ctx is not None:
                        if not isinstance(ctx, dict) or not set(ctx).issubset(ALLOWED_CONTEXT_KEYS):
                            self._send_json(400, {"ok": False, "error": "invalid_request"})
                            return
                    stub.rewrite_calls.append(payload)
                    self._send_json(stub.rewrite_status, stub.rewrite_reply)
                    return

                self._send_json(404, {"ok": False, "error": "not_found"})

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.server.server_address[1]
        self.url = f"http://127.0.0.1:{self.port}"
        self._thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self._thread.start()

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self._thread.join(timeout=2.0)


class TestTernVoiceDictate(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.token = "tok_test_secret_value_0123456789abcdef0123456789"
        self.token_file = self.root / "token"
        self.token_file.write_text(self.token + "\n", encoding="ascii")
        self.token_file.chmod(0o600)
        self.stub = _StubCompanion(self.token)
        self.addCleanup(self.stub.close)

    def _run(self, *args: str, env_extra: dict[str, str] | None = None) -> tuple[int, dict, str]:
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(self.root),
            "TERN_COMPANION_URL": self.stub.url,
            "TERN_COMPANION_TOKEN_FILE": str(self.token_file),
            "PYTHONDONTWRITEBYTECODE": "1",
        }
        if env_extra:
            env.update(env_extra)
        proc = subprocess.run(
            [sys.executable, str(CLI), *args],
            env=env,
            capture_output=True,
            text=True,
            timeout=15,
        )
        # Bearer token must NEVER leak into stdout or stderr.
        self.assertNotIn(self.token, proc.stdout)
        self.assertNotIn(self.token, proc.stderr)
        parsed = json.loads(proc.stdout)
        return proc.returncode, parsed, proc.stderr

    def _make_pcm(self, name: str = "sample.pcm", size: int = 3200) -> Path:
        pcm = self.root / name
        pcm.write_bytes(b"\x01\x02" * (size // 2) + (b"\x03" if size % 2 else b""))
        return pcm

    def test_health_does_not_require_token(self) -> None:
        rc, out, _ = self._run(
            "health",
            env_extra={"TERN_COMPANION_TOKEN_FILE": str(self.root / "nonexistent-token")},
        )
        self.assertEqual(rc, 0)
        self.assertTrue(out["ok"])
        self.assertEqual(out["enhancerRoute"], "omp")
        self.assertEqual(out["url"], self.stub.url)
        self.assertEqual(self.stub.health_calls, 1)

    def test_loopback_guard_rejects_non_loopback_urls(self) -> None:
        bad_urls = [
            "https://127.0.0.1:7390",
            "http://example.com:7390",
            "http://198.51.100.10:7390",
            "http://user:pass@127.0.0.1:7390",
            "http://127.0.0.1:7390/extra",
        ]
        for bad in bad_urls:
            with self.subTest(url=bad):
                rc, out, _ = self._run("health", env_extra={"TERN_COMPANION_URL": bad})
                self.assertEqual(rc, 1)
                self.assertFalse(out["ok"])
                self.assertIn(out["error"], ("non_loopback_url", "invalid_companion_url"))

    def test_missing_or_wrong_token_fails_without_leak(self) -> None:
        pcm = self._make_pcm()
        rc, out, _ = self._run(
            "transcribe",
            "--pcm",
            str(pcm),
            env_extra={"TERN_COMPANION_TOKEN_FILE": str(self.root / "missing")},
        )
        self.assertEqual(rc, 1)
        self.assertFalse(out["ok"])
        self.assertEqual(out["error"], "missing_token_file")
        self.assertFalse(pcm.exists(), "PCM must be unlinked even on token error")

        bad_tok = self.root / "bad-token"
        bad_tok.write_text("wrong_token_value_for_401_check_0123456789\n", encoding="ascii")
        pcm2 = self._make_pcm("sample2.pcm")
        rc2, out2, _ = self._run(
            "transcribe",
            "--pcm",
            str(pcm2),
            env_extra={"TERN_COMPANION_TOKEN_FILE": str(bad_tok)},
        )
        self.assertEqual(rc2, 1)
        self.assertFalse(out2["ok"])
        self.assertEqual(out2["error"], "unauthorized")
        self.assertEqual(out2["status"], 401)
        self.assertFalse(pcm2.exists())

    def test_redirect_is_blocked_to_protect_bearer_token(self) -> None:
        self.stub.redirect_stt = True
        pcm = self._make_pcm()
        rc, out, _ = self._run("transcribe", "--pcm", str(pcm))
        self.assertEqual(rc, 1)
        self.assertFalse(out["ok"])
        self.assertEqual(out["error"], "redirect_blocked")
        self.assertFalse(pcm.exists())

    def test_full_stt_to_rewrite_chain_and_cleanup(self) -> None:
        # Odd byte count (3201) should be trimmed to even PCM16LE boundary (3200).
        pcm = self._make_pcm(size=3201)
        rc, out, _ = self._run(
            "transcribe",
            "--pcm",
            str(pcm),
            "--repo",
            "p2p-frontend",
            "--mode",
            "code_prompt",
            "--harness",
            "tg-post",
            "--pane-title",
            "Release notes",
            "--context",
            "Пост: Release notes | [1] Абзац «Preview»",
            "--epoch",
            "7",
        )
        self.assertEqual(rc, 0)
        self.assertTrue(out["ok"])
        self.assertEqual(out["text"], "Посмотри p2p-frontend и проверь дифф.")
        self.assertEqual(out["raw"], "посмотри p2nd")
        self.assertTrue(out["enhanced"])
        self.assertEqual(out["historyId"], "rew-hist-2")
        self.assertEqual(out["sttHistoryId"], "stt-hist-1")
        self.assertEqual(out["route"], "omp")
        self.assertFalse(out["noSpeech"])
        self.assertFalse(pcm.exists(), "PCM must be unlinked after transcribe")

        self.assertEqual(len(self.stub.stt_calls), 1)
        stt = self.stub.stt_calls[0]
        self.assertEqual(stt["query"], {"format": "pcm16le", "repo": "p2p-frontend", "epoch": "7"})
        self.assertEqual(stt["content_type"], "audio/pcm; rate=16000; channels=1")
        self.assertEqual(stt["size"], 3200)
        self.assertEqual(stt["auth"], f"Bearer {self.token}")

        self.assertEqual(len(self.stub.rewrite_calls), 1)
        rew = self.stub.rewrite_calls[0]
        self.assertEqual(rew["text"], "посмотри p2nd")
        self.assertEqual(rew["mode"], "enhance")
        self.assertEqual(
            rew["context"],
            {
                "repo": "p2p-frontend",
                "harness": "tg-post",
                "paneTitle": "Release notes",
                "recentSummary": "Пост: Release notes | [1] Абзац «Preview»",
                "mode": "code_prompt",
            },
        )

    def test_rewrite_error_falls_back_to_stt_text(self) -> None:
        self.stub.rewrite_status = 503
        self.stub.rewrite_reply = {"ok": False, "error": "rewrite_unavailable"}
        pcm = self._make_pcm()
        rc, out, _ = self._run("transcribe", "--pcm", str(pcm), "--repo", "posts")
        self.assertEqual(rc, 0)
        self.assertTrue(out["ok"])
        self.assertEqual(out["text"], "посмотри p2p-frontend")
        self.assertEqual(out["raw"], "посмотри p2nd")
        self.assertFalse(out["enhanced"])
        self.assertEqual(out["historyId"], "stt-hist-1")
        self.assertEqual(out["rewriteError"], "rewrite_unavailable")
        self.assertFalse(out["noSpeech"])
        self.assertFalse(pcm.exists())

    def test_rewrite_timeout_falls_back_to_stt_text(self) -> None:
        self.stub.rewrite_delay = 0.6
        pcm = self._make_pcm()
        rc, out, _ = self._run(
            "transcribe",
            "--pcm",
            str(pcm),
            env_extra={"TERN_VOICE_REWRITE_TIMEOUT": "0.15"},
        )
        self.assertEqual(rc, 0)
        self.assertTrue(out["ok"])
        self.assertEqual(out["text"], "посмотри p2p-frontend")
        self.assertFalse(out["enhanced"])
        self.assertEqual(out["rewriteError"], "timeout")
        self.assertFalse(pcm.exists())

    def test_no_rewrite_and_keep_pcm(self) -> None:
        pcm = self._make_pcm()
        rc, out, _ = self._run("transcribe", "--pcm", str(pcm), "--no-rewrite", "--keep-pcm")
        self.assertEqual(rc, 0)
        self.assertTrue(out["ok"])
        self.assertEqual(out["text"], "посмотри p2p-frontend")
        self.assertEqual(out["raw"], "посмотри p2nd")
        self.assertFalse(out["enhanced"])
        self.assertEqual(out["historyId"], "stt-hist-1")
        self.assertEqual(self.stub.rewrite_calls, [])
        self.assertTrue(pcm.exists(), "--keep-pcm must preserve PCM file")

    def test_no_speech_skips_rewrite_and_cleans_pcm(self) -> None:
        self.stub.stt_reply = {"ok": True, "text": "", "noSpeech": True}
        pcm = self._make_pcm()
        rc, out, _ = self._run("transcribe", "--pcm", str(pcm))
        self.assertEqual(rc, 0)
        self.assertEqual(
            out,
            {
                "ok": True,
                "text": "",
                "raw": "",
                "noSpeech": True,
                "enhanced": False,
                "historyId": None,
            },
        )
        self.assertEqual(self.stub.rewrite_calls, [])
        self.assertFalse(pcm.exists())

    def test_short_pcm_rejected_and_cleaned(self) -> None:
        pcm = self._make_pcm(size=100)
        rc, out, _ = self._run("transcribe", "--pcm", str(pcm))
        self.assertEqual(rc, 1)
        self.assertFalse(out["ok"])
        self.assertEqual(out["error"], "audio_too_short")
        self.assertFalse(pcm.exists())

    def test_start_and_stop_recorder_lifecycle(self) -> None:
        marker = self.root / "stopped.flag"
        recorder = self.root / "fake-recorder"
        recorder.write_text(
            f"""#!/bin/sh
out=""
for arg in "$@"; do out="$arg"; done
dd if=/dev/zero bs=3200 count=1 of="$out" 2>/dev/null
trap 'touch "{marker}"; exit 0' INT TERM
while :; do sleep 0.05; done
""",
            encoding="utf-8",
        )
        recorder.chmod(0o755)

        pcm = self.root / "rec.pcm"
        pid_file = self.root / "rec.pid"
        rc_start, start_out, _ = self._run(
            "start",
            "--pcm",
            str(pcm),
            "--pid",
            str(pid_file),
            env_extra={"TERN_VOICE_RECORDER": str(recorder)},
        )
        self.assertEqual(rc_start, 0)
        self.assertTrue(start_out["ok"])
        self.assertIsInstance(start_out["pid"], int)
        self.assertTrue(pid_file.is_file())
        time.sleep(0.15)

        rc_stop, stop_out, _ = self._run("stop", "--pid", str(pid_file))
        self.assertEqual(rc_stop, 0)
        self.assertTrue(stop_out["ok"])
        self.assertTrue(stop_out["stopped"])
        self.assertFalse(pid_file.exists())
        self.assertTrue(marker.exists())
        self.assertTrue(pcm.is_file())
        self.assertEqual(pcm.stat().st_size, 3200)

        # Idempotent second stop.
        rc_stop2, stop_out2, _ = self._run("stop", "--pid", str(pid_file))
        self.assertEqual(rc_stop2, 0)
        self.assertEqual(stop_out2, {"ok": True, "stopped": False})


if __name__ == "__main__":
    unittest.main()
