"""Exercise the Tern launcher without a user profile, credentials or model calls."""

import base64
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import threading
import unittest

from tools import agy_route


ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / "local/bin/agy"
PROXIES = ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY")


def pane_env(home, port=11091):
    url = f"http://agy-42:fixture@127.0.0.1:{port}"
    return {"HOME": str(home), "PATH": "/usr/bin:/bin", "TERN_PANE": "42",
            **dict.fromkeys(PROXIES, url)}


class LauncherTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.cli = self.home / ".local/state/teogravity/cli/agy"
        self.cli.parent.mkdir(parents=True)
        self.wrapper = self.home / "agy"
        self.wrapper.symlink_to(LAUNCHER)

    def test_only_agy_consumes_the_pane_route(self):
        original = pane_env(self.home)
        env = agy_route.route_env(original)
        self.assertEqual(env["AGY_HTTP_X"], original["HTTP_PROXY"])
        self.assertEqual(env["AGY_HTTPS_X"], original["HTTPS_PROXY"])
        self.assertTrue(set(env).isdisjoint(PROXIES))
        output = subprocess.check_output(["bash", "-c", 'exec "$@"', "bash", sys.executable,
                                          "-c", "import urllib.request; print(urllib.request.getproxies())"], env=env)
        self.assertEqual(output.strip(), b"{}")

    def test_default_is_opt_in_and_respects_existing_modes(self):
        env = agy_route.route_env(pane_env(self.home))
        routes = self.home / ".config/tern/ai-routes"
        routes.mkdir(parents=True)
        mode = routes / "agy-42.mode"
        agy_route.seed_pane_mode(env)
        self.assertFalse(mode.exists())
        (routes / "agy.default").write_text("alternate\n")
        agy_route.seed_pane_mode(env)
        self.assertEqual(mode.read_text(), "alternate")
        for selected in ("auto", "direct", "via", "system"):
            mode.write_text(selected)
            agy_route.seed_pane_mode(env)
            self.assertEqual(mode.read_text(), selected)
        self.assertFalse((routes / "omp-42.mode").exists())

    def test_only_matching_pane_in_selected_config_gets_default(self):
        env = agy_route.route_env(pane_env(self.home))
        env["XDG_CONFIG_HOME"] = str(self.home / "xdg")
        env["TERN_CONFIG_DIR"] = str(self.home / "profile")
        routes = self.home / "profile/ai-routes"
        routes.mkdir(parents=True)
        (routes / "agy.default").write_text("alternate")
        agy_route.seed_pane_mode({**env, "TERN_PANE": "43"})
        self.assertFalse((routes / "agy-43.mode").exists())
        agy_route.seed_pane_mode(env)
        self.assertEqual((routes / "agy-42.mode").read_text(), "alternate")

    def test_no_pane_or_non_tern_proxy_passes_through(self):
        self.cli.symlink_to("/usr/bin/env")
        outside = pane_env(self.home)
        del outside["TERN_PANE"]
        custom = {**pane_env(self.home), **dict.fromkeys(PROXIES, "http://proxy.invalid:8080")}
        for env in (outside, custom):
            with self.subTest(env=env):
                output = subprocess.check_output([self.wrapper], env=env, text=True).splitlines()
                for key in PROXIES:
                    self.assertIn(f"{key}={env[key]}", output)
                self.assertIn("AGY_CLI_DISABLE_AUTO_UPDATE=true", output)

    def test_disabled_route_stays_disabled(self):
        env = agy_route.route_env(dict.fromkeys(PROXIES, "http://127.0.0.1:0"))
        self.assertEqual(env["AGY_HTTPS_X"], "http://127.0.0.1:0")

    def test_conflicting_proxy_or_unknown_binary_never_launches(self):
        self.cli.symlink_to("/usr/bin/true")
        partial = pane_env(self.home)
        del partial["HTTPS_PROXY"]
        for env, error in ((partial, "inconsistent"), (pane_env(self.home), "AGY changed")):
            proc = subprocess.run([self.wrapper, "acp"], env=env,
                                  capture_output=True, text=True)
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn(error, proc.stderr)
            self.assertNotIn("fixture", proc.stderr)

    @unittest.skipUnless(os.getenv("AGY_TEST_CLI"), "requires the private pinned Linux CLI")
    def test_native_cli_proxy_and_cached_acp_environment(self):
        self.cli.symlink_to(os.environ["AGY_TEST_CLI"])
        routes = self.home / ".config/tern/ai-routes"
        routes.mkdir(parents=True)
        (routes / "agy.default").write_text("alternate")
        requests = []

        class Proxy(BaseHTTPRequestHandler):
            def do_CONNECT(self):
                requests.append((self.path, self.headers.get("Proxy-Authorization")))
                self.send_error(403)

            def do_GET(self):
                requests.append((self.path, self.headers.get("Proxy-Authorization")))
                self.send_response(204)
                self.end_headers()

            def log_message(self, *args):
                pass

        with ThreadingHTTPServer(("127.0.0.1", 0), Proxy) as proxy:
            thread = threading.Thread(target=proxy.serve_forever)
            thread.start()
            env = pane_env(self.home, proxy.server_port)
            try:
                # Refuse CONNECT locally. No TLS, installation, login or model use.
                result = subprocess.run([self.wrapper, "plugin", "validate", "https://example.invalid/test.zip"],
                                        cwd=self.home, env=env, capture_output=True, timeout=15)
                self.assertNotEqual(result.returncode, 0)
                auth = "Basic " + base64.b64encode(b"agy-42:fixture").decode()
                self.assertIn(("example.invalid:443", auth), requests, result.stderr)
                self.assertEqual((routes / "agy-42.mode").read_text(), "alternate")
                target = next(self.cli.parent.glob("tern-*/agy"))
                with self.cli.open("rb") as f:
                    self.assertEqual(hashlib.file_digest(f, "sha256").hexdigest(), agy_route.SOURCE)
                with subprocess.Popen([self.wrapper, "acp"], cwd=self.home, env=env, stdin=subprocess.PIPE,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as proc:
                    try:
                        proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                                                     "params": {"protocolVersion": 1, "clientCapabilities": {}}}) + "\n")
                        proc.stdin.flush()
                        self.assertTrue(select.select([proc.stdout], [], [], 10)[0], "no ACP initialization")
                        self.assertEqual(json.loads(proc.stdout.readline())["result"]["protocolVersion"], 1)
                        self.assertTrue(Path(f"/proc/{proc.pid}/exe").samefile(target))
                        entries = Path(f"/proc/{proc.pid}/environ").read_bytes().decode().split("\0")
                        inherited = dict(item.split("=", 1) for item in entries if item)
                        self.assertTrue(set(inherited).isdisjoint(PROXIES))
                        self.assertEqual(inherited["AGY_HTTPS_X"], env["HTTPS_PROXY"])
                    finally:
                        proc.kill()
                        proc.communicate(timeout=5)
                # Session creation requires a real login. Use the CLI's read-only
                # Git plugin inspection instead to observe a real child offline.
                git = self.home / "git"
                git.write_text('#!/bin/bash\nenv | cut -d= -f1 > "$HOME/child-keys"\n'
                               f'curl -qfsS --max-time 2 http://127.0.0.1:{proxy.server_port}/local\nexit 1\n')
                git.chmod(0o700)
                env["PATH"] = f"{self.home}:/usr/bin"
                check = subprocess.run([self.wrapper, "plugin", "validate", "https://github.com/example/test"],
                                       cwd=self.home, env=env, capture_output=True, timeout=15)
                keys = self.home / "child-keys"
                self.assertTrue(keys.exists(), check.stderr)
                child = keys.read_text().splitlines()
                self.assertIn("HOME", child)
                self.assertTrue(set(child).isdisjoint(PROXIES))
                self.assertIn(("/local", None), requests)
                target.write_bytes(b"corrupt")
                failed = subprocess.run([self.wrapper, "--help"], env=env, capture_output=True, timeout=10)
                self.assertNotEqual(failed.returncode, 0)
                self.assertIn(b"invalid AGY cache", failed.stderr)
            finally:
                proxy.shutdown()
                thread.join()
