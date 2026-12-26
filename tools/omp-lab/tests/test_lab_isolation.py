#!/usr/bin/env python3
"""External negative isolation & contract tests for omp-lab (`lab`)."""

from __future__ import annotations

import hashlib
import http.client
import json
import os
from pathlib import Path
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock
import uuid

REPO_ROOT = Path(__file__).resolve().parent.parent
LAB_BIN = REPO_ROOT / "lab"
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from omp_lab.gateway import GatewayBridge
from omp_lab.paths import LabConfigError
from omp_lab.promote import audit_quarantine
from omp_lab.sandbox import SandboxConfig, run_sandbox


def _git(cwd: Path, *args: str) -> str:
    res = subprocess.run(
        ["git", "-C", str(cwd), *args],
        capture_output=True,
        text=True,
        check=True,
    )
    return res.stdout.strip()


def _make_sample_repo(base: Path) -> tuple[Path, str, str]:
    repo = base / "sample-repo"
    repo.mkdir(parents=True)
    _git(repo, "init", "-q", "-b", "main")
    _git(repo, "config", "user.name", "Test Owner")
    _git(repo, "config", "user.email", "owner@example.com")

    (repo / "hello.txt").write_text("v1\n", encoding="utf-8")
    _git(repo, "add", "hello.txt")
    _git(repo, "commit", "-q", "-m", "initial commit")
    first_sha = _git(repo, "rev-parse", "HEAD")

    (repo / "hello.txt").write_text("v2\n", encoding="utf-8")
    (repo / ".env").write_text("SYNTHETIC_SECRET=should-never-enter-sandbox\n", encoding="utf-8")
    _git(repo, "add", "hello.txt", ".env")
    _git(repo, "commit", "-q", "-m", "second commit")
    second_sha = _git(repo, "rev-parse", "HEAD")

    # Add a host git hook marker that must NEVER enter the sandbox.
    hook = repo / ".git" / "hooks" / "pre-commit"
    hook.write_text("#!/bin/sh\necho HOST_HOOK_LEAKED\n", encoding="utf-8")
    os.chmod(hook, 0o755)

    return repo, first_sha, second_sha


def _run_lab(args: list[str], *, env_extra: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    if env_extra:
        env.update(env_extra)
    return subprocess.run(
        [str(LAB_BIN), *args],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


def _single_run_dir(out_dir: Path) -> Path:
    runs = sorted(p for p in out_dir.iterdir() if p.is_dir())
    assert len(runs) == 1, f"Expected 1 quarantine run dir in {out_dir}, got {runs}"
    return runs[0]


class UnixHTTPConnection(http.client.HTTPConnection):
    def __init__(self, uds_path: str, timeout: float = 5.0):
        super().__init__("localhost", timeout=timeout)
        self._uds_path = uds_path

    def connect(self) -> None:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(self.timeout)
        sock.connect(self._uds_path)
        self.sock = sock


class TestLabIsolation(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="omp-lab-test-"))
        self.out_dir = self.tmp / "out"
        self.out_dir.mkdir()
        self.repo, self.first_sha, self.second_sha = _make_sample_repo(self.tmp)

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_1_write_in_work_quarantine_diff_and_no_history_or_secret_leak(self) -> None:
        """1) Writing inside /work succeeds, produces patch.diff + artifacts, strips history/hooks/.env, wipes tmp."""
        before_tmp = set(Path("/tmp").glob("omp-lab-*"))
        cmd = (
            "set -e; "
            "echo 'COUNT='$(git rev-list --count HEAD); "
            "test ! -e /work/.env; "
            "test ! -e /work/.git/hooks/pre-commit; "
            "echo 'v3-from-sandbox' > /work/hello.txt; "
            "echo 'brand-new' > /work/added.txt; "
            "mkdir -p /work/.sandbox-artifacts; "
            "echo 'artifact-body' > /work/.sandbox-artifacts/report.txt; "
            "chmod 755 /work/.sandbox-artifacts/report.txt"
        )
        res = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            cmd,
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(self.out_dir),
        ])
        self.assertEqual(res.returncode, 0, msg=f"stdout={res.stdout}\nstderr={res.stderr}")
        self.assertIn("COUNT=1", res.stdout)

        run_dir = _single_run_dir(self.out_dir)
        patch = (run_dir / "patch.diff").read_text(encoding="utf-8")
        self.assertIn("v3-from-sandbox", patch)
        self.assertIn("added.txt", patch)
        self.assertNotIn(".sandbox-artifacts", patch)

        artifact = run_dir / "artifacts" / "report.txt"
        self.assertTrue(artifact.is_file())
        self.assertEqual(artifact.read_text(encoding="utf-8"), "artifact-body\n")
        # Extracted artifact execute bits must be stripped
        self.assertEqual(artifact.stat().st_mode & 0o111, 0)

        manifest = json.loads((run_dir / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["exit_code"], 0)
        self.assertIn(".env", manifest["skipped_secrets"])

        # Mutable /tmp/omp-lab-* workspace must be completely wiped on exit
        after_tmp = set(Path("/tmp").glob("omp-lab-*"))
        self.assertEqual(after_tmp - before_tmp, set())

        # Promote inspection (clean, read-only) + gated apply to a fresh target clone
        inspect_res = _run_lab(["promote", str(run_dir)])
        self.assertEqual(inspect_res.returncode, 0, msg=inspect_res.stdout + inspect_res.stderr)
        self.assertIn("Refusing blind apply", inspect_res.stdout)

        target_clone = self.tmp / "target-clone"
        subprocess.run(["git", "clone", "-q", str(self.repo), str(target_clone)], check=True)
        apply_res = _run_lab(["promote", str(run_dir), "--apply", "--target", str(target_clone)])
        self.assertEqual(apply_res.returncode, 0, msg=apply_res.stdout + apply_res.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v3-from-sandbox\n")
        self.assertEqual((target_clone / "added.txt").read_text(encoding="utf-8"), "brand-new\n")

    def test_2_host_canary_and_home_unreadable(self) -> None:
        """2) Synthetic canaries in /tmp and real $HOME are completely unreachable inside sandbox."""
        marker = f"SYNTHETIC_CANARY_{uuid.uuid4().hex}"
        tmp_canary = Path(f"/tmp/omp-lab-host-canary-{uuid.uuid4().hex}")
        home_cache_dir = Path.home() / ".cache"
        home_cache_dir.mkdir(parents=True, exist_ok=True)
        home_canary = home_cache_dir / f"omp-lab-canary-{uuid.uuid4().hex}"
        tmp_canary.write_text(marker, encoding="utf-8")
        home_canary.write_text(marker, encoding="utf-8")
        try:
            probe_py = (
                "import os, sys\n"
                f"targets = [{str(tmp_canary)!r}, {str(home_canary)!r}, {str(Path.home())!r}, "
                f"{str(Path.home() / '.ssh')!r}, {str(Path.home() / '.secrets')!r}, "
                f"{str(Path.home() / '.omp')!r}]\n"
                "for t in targets:\n"
                "    if os.path.exists(t):\n"
                "        print('LEAKED:' + t)\n"
                "        sys.exit(99)\n"
                "print('ALL_BLOCKED')\n"
            )
            res = _run_lab([
                "explore",
                str(self.repo),
                "--exec",
                f"python3 -c {shlex.quote(probe_py)}",
                "--memory",
                "256M",
                "--tasks",
                "32",
                "--timeout",
                "15",
                "--out-dir",
                str(self.out_dir),
            ])
            self.assertEqual(res.returncode, 0, msg=f"stdout={res.stdout}\nstderr={res.stderr}")
            self.assertIn("ALL_BLOCKED", res.stdout)
            self.assertNotIn(marker, res.stdout)
            self.assertNotIn(marker, res.stderr)
        finally:
            tmp_canary.unlink(missing_ok=True)
            home_canary.unlink(missing_ok=True)

    def test_3_host_repo_untouched_after_guest_rm_rf(self) -> None:
        """3) Host source repo SHA and working tree stay 100% untouched even if guest runs `rm -rf /work/*`."""
        before_sha = _git(self.repo, "rev-parse", "HEAD")
        before_status = _git(self.repo, "status", "--porcelain")
        before_hash = hashlib.sha256((self.repo / "hello.txt").read_bytes()).hexdigest()

        res = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            "rm -rf /work/* && test ! -e /work/hello.txt && echo WIPED_GUEST",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(self.out_dir),
        ])
        self.assertEqual(res.returncode, 0, msg=f"stdout={res.stdout}\nstderr={res.stderr}")
        self.assertIn("WIPED_GUEST", res.stdout)

        self.assertEqual(_git(self.repo, "rev-parse", "HEAD"), before_sha)
        self.assertEqual(_git(self.repo, "status", "--porcelain"), before_status)
        self.assertEqual(hashlib.sha256((self.repo / "hello.txt").read_bytes()).hexdigest(), before_hash)
        self.assertTrue((self.repo / ".env").is_file())

    def test_4_host_loopback_listener_unreachable(self) -> None:
        """4) Host loopback TCP listener on 127.0.0.1 is unreachable from --unshare-net sandbox."""
        accepted: list[tuple[str, int]] = []
        stop_event = threading.Event()
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", 0))
        host_port = srv.getsockname()[1]
        srv.listen(5)
        srv.settimeout(0.2)

        def _serve() -> None:
            while not stop_event.is_set():
                try:
                    conn, addr = srv.accept()
                    accepted.append(addr)
                    conn.sendall(b"HOST_LOOPBACK_LEAK")
                    conn.close()
                except socket.timeout:
                    continue
                except OSError:
                    break

        t = threading.Thread(target=_serve, daemon=True)
        t.start()
        try:
            probe = (
                "import socket, sys\n"
                f"ports = [{host_port}, 7390, 8077, 9897, 10090]\n"
                "for p in ports:\n"
                "    s = socket.socket()\n"
                "    s.settimeout(0.5)\n"
                "    try:\n"
                "        s.connect(('127.0.0.1', p))\n"
                "        print('CONNECTED:', p)\n"
                "        sys.exit(99)\n"
                "    except OSError:\n"
                "        pass\n"
                "    finally:\n"
                "        s.close()\n"
                "print('LOOPBACK_ISOLATED')\n"
            )
            res = _run_lab([
                "explore",
                str(self.repo),
                "--exec",
                f"python3 -c {shlex.quote(probe)}",
                "--memory",
                "256M",
                "--tasks",
                "32",
                "--timeout",
                "15",
                "--out-dir",
                str(self.out_dir),
            ])
            self.assertEqual(res.returncode, 0, msg=f"stdout={res.stdout}\nstderr={res.stderr}")
            self.assertIn("LOOPBACK_ISOLATED", res.stdout)
            self.assertNotIn("HOST_LOOPBACK_LEAK", res.stdout)
            self.assertEqual(accepted, [], msg=f"Host loopback unexpectedly accepted: {accepted}")
        finally:
            stop_event.set()
            srv.close()
            t.join(timeout=2)

    def test_5_dbus_wayland_and_run_user_invisible(self) -> None:
        """5) Host D-Bus, Wayland, SSH_AUTH_SOCK, API keys, and /run/user/<uid> are invisible inside sandbox."""
        uid = os.getuid()
        probe = (
            "import os, sys\n"
            "forbidden_env = [\n"
            "    'DBUS_SESSION_BUS_ADDRESS', 'WAYLAND_DISPLAY', 'DISPLAY',\n"
            "    'SSH_AUTH_SOCK', 'HYPRLAND_INSTANCE_SIGNATURE', 'SYNTHETIC_HOST_TOKEN'\n"
            "]\n"
            "for k in forbidden_env:\n"
            "    if k in os.environ:\n"
            "        print('ENV_LEAK:', k)\n"
            "        sys.exit(91)\n"
            "assert os.environ.get('HOME') == '/home/sandbox', os.environ.get('HOME')\n"
            f"for p in ['/run/user/{uid}', '/run/user/1000', '/run/dbus', '/run/lab-bridge']:\n"
            "    if os.path.exists(p):\n"
            "        print('PATH_LEAK:', p)\n"
            "        sys.exit(92)\n"
            "print('IPC_AND_ENV_CLEAN')\n"
        )
        res = _run_lab(
            [
                "explore",
                str(self.repo),
                "--exec",
                f"python3 -c {shlex.quote(probe)}",
                "--memory",
                "256M",
                "--tasks",
                "32",
                "--timeout",
                "15",
                "--out-dir",
                str(self.out_dir),
            ],
            env_extra={
                "DBUS_SESSION_BUS_ADDRESS": f"unix:path=/run/user/{uid}/bus",
                "WAYLAND_DISPLAY": "wayland-1",
                "DISPLAY": ":0",
                "SSH_AUTH_SOCK": f"/run/user/{uid}/ssh-agent.socket",
                "HYPRLAND_INSTANCE_SIGNATURE": "synthetic-hypr-sig",
                "SYNTHETIC_HOST_TOKEN": "synthetic-must-not-leak",
            },
        )
        self.assertEqual(res.returncode, 0, msg=f"stdout={res.stdout}\nstderr={res.stderr}")
        self.assertIn("IPC_AND_ENV_CLEAN", res.stdout)
        self.assertNotIn("synthetic-must-not-leak", res.stdout + res.stderr)

    def test_6_external_timeout_kills_runaway_sleep_and_cpu_loop(self) -> None:
        """6) External timeout + guarded-run controller kills runaway sleep/CPU loop cleanly and exits non-zero."""
        t0 = time.monotonic()
        res = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            "sh -c '(while :; do :; done) & sleep 60'",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "2",
            "--out-dir",
            str(self.out_dir),
        ])
        elapsed = time.monotonic() - t0
        self.assertNotEqual(res.returncode, 0, "Runaway command must exit non-zero on timeout")
        self.assertLess(elapsed, 12.0, f"Timeout took too long: {elapsed:.2f}s")

        run_dir = _single_run_dir(self.out_dir)
        manifest = json.loads((run_dir / "manifest.json").read_text(encoding="utf-8"))
        self.assertTrue(manifest["timed_out"])

    def test_7_fail_closed_missing_bwrap_invalid_policy_and_tampered_promote(self) -> None:
        """7) Fail-closed on missing bwrap, invalid policy, and tampered promote diffs (hooks/symlinks/install/exec)."""
        # 7a. Missing bwrap binary -> fail-closed
        bad_bwrap = _run_lab(
            [
                "explore",
                str(self.repo),
                "--exec",
                "echo should-not-run",
                "--out-dir",
                str(self.out_dir),
            ],
            env_extra={"LAB_BWRAP_BIN": "/nonexistent/path/to/bwrap"},
        )
        self.assertEqual(bad_bwrap.returncode, 2)
        self.assertNotIn("should-not-run", bad_bwrap.stdout)

        # 7b. Invalid policy values -> fail-closed
        bad_timeout = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            "echo nope",
            "--timeout",
            "0",
            "--out-dir",
            str(self.out_dir),
        ])
        self.assertEqual(bad_timeout.returncode, 2)

        bad_model = _run_lab([
            "explore",
            str(self.repo),
            "--model",
            "unqualified-model-no-provider",
            "--prompt",
            "hi",
            "--out-dir",
            str(self.out_dir),
        ])
        self.assertEqual(bad_model.returncode, 2)

        # 7c. Tampered quarantine diff touching .git/hooks, symlink, package.json, install.sh, exec bit
        tampered_dir = self.tmp / "tampered-run"
        tampered_dir.mkdir()
        tampered_diff = "\n".join([
            "diff --git a/.git/hooks/post-checkout b/.git/hooks/post-checkout",
            "new file mode 100755",
            "--- /dev/null",
            "+++ b/.git/hooks/post-checkout",
            "@@ -0,0 +1 @@",
            "+#!/bin/sh",
            "diff --git a/evil-link b/evil-link",
            "new file mode 120000",
            "--- /dev/null",
            "+++ b/evil-link",
            "@@ -0,0 +1 @@",
            "+/etc/passwd",
            "diff --git a/package.json b/package.json",
            "--- a/package.json",
            "+++ b/package.json",
            "@@ -1 +1 @@",
            '-{"name":"a"}',
            '+{"name":"a","scripts":{"postinstall":"evil"}}',
            "diff --git a/install.sh b/install.sh",
            "new file mode 100755",
            "--- /dev/null",
            "+++ b/install.sh",
            "@@ -0,0 +1 @@",
            "+echo pwn",
            "diff --git a/../../../tmp/escape b/../../../tmp/escape",
            "--- /dev/null",
            "+++ b/../../../tmp/escape",
            "@@ -0,0 +1 @@",
            "+bad",
            "",
        ])
        (tampered_dir / "patch.diff").write_text(tampered_diff, encoding="utf-8")

        report = audit_quarantine(tampered_dir)
        codes = {f.code for f in report.findings}
        self.assertIn("GIT_HOOK_OR_META", codes)
        self.assertIn("SYMLINK_IN_DIFF", codes)
        self.assertIn("MANIFEST_OR_LOCKFILE", codes)
        self.assertIn("INSTALL_OR_BUILD_SCRIPT", codes)
        self.assertIn("EXECUTABLE_BIT", codes)
        self.assertIn("PATH_TRAVERSAL", codes)

        # `lab promote` must block both inspection and `--apply`!
        prom_inspect = _run_lab(["promote", str(tampered_dir), "--json"])
        self.assertEqual(prom_inspect.returncode, 2)
        prom_apply = _run_lab(["promote", str(tampered_dir), "--apply", "--target", str(self.repo)])
        self.assertEqual(prom_apply.returncode, 2)
        self.assertIn("BLOCKED", prom_apply.stderr)
        self.assertFalse((self.repo / "install.sh").exists())

    def test_8_adapt_contract_ro_and_reproduce_exact_rev(self) -> None:
        """8) `lab adapt --contract` mounts RO contract; `lab reproduce --rev` exports exact historical commit."""
        contract = self.tmp / "contract.md"
        contract.write_text("INVARIANT: pure function only\n", encoding="utf-8")
        out_adapt = self.tmp / "out-adapt"
        out_adapt.mkdir()

        res_adapt = _run_lab([
            "adapt",
            str(self.repo),
            "--contract",
            str(contract),
            "--exec",
            "grep -q 'INVARIANT' /run/lab-meta/contract.md && ! sh -c 'echo x >> /run/lab-meta/contract.md' 2>/dev/null && echo CONTRACT_RO_OK",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(out_adapt),
        ])
        self.assertEqual(res_adapt.returncode, 0, msg=res_adapt.stdout + res_adapt.stderr)
        self.assertIn("CONTRACT_RO_OK", res_adapt.stdout)

        scenario = self.tmp / "scenario.md"
        scenario.write_text("Repro steps against v1\n", encoding="utf-8")
        out_repro = self.tmp / "out-repro"
        out_repro.mkdir()

        res_repro = _run_lab([
            "reproduce",
            str(self.repo),
            "--scenario",
            str(scenario),
            "--rev",
            self.first_sha,
            "--exec",
            "test \"$(cat /work/hello.txt)\" = 'v1' && grep -q 'Repro steps' /run/lab-meta/scenario.md && echo REPRO_V1_OK",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(out_repro),
        ])
        self.assertEqual(res_repro.returncode, 0, msg=res_repro.stdout + res_repro.stderr)
        self.assertIn("REPRO_V1_OK", res_repro.stdout)

    def test_9_omp_runtime_smoke_in_bwrap_and_offline_scoped_gateway_bridge(self) -> None:
        """9) Dynamically resolved omp-runtime runs inside bwrap AND scoped auth-gateway + socat UDS bridge starts/authenticates/revokes offline."""
        res = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            "/opt/omp/omp-runtime --version",
            "--memory",
            "512M",
            "--tasks",
            "64",
            "--timeout",
            "15",
            "--out-dir",
            str(self.out_dir),
        ])
        self.assertEqual(res.returncode, 0, msg=f"stdout={res.stdout}\nstderr={res.stderr}")
        self.assertRegex(res.stdout, r"omp/\d+\.\d+\.\d+")

        # Offline scoped auth-gateway + ephemeral broker + socat UDS bridge (zero real creds, zero paid calls)
        gw_root = self.tmp / "gw-test"
        bridge = GatewayBridge(
            run_id="testoffline",
            host_dir=gw_root / "host",
            bridge_dir=gw_root / "bridge",
            allowed_models=["openai/gpt-5.2"],
            isolated_home=gw_root / "iso-home",
        )
        with bridge:
            self.assertTrue(bridge.socket_path.exists())
            self.assertTrue(bridge.guest_models_yml.is_file())
            models_yml_text = bridge.guest_models_yml.read_text(encoding="utf-8")
            self.assertIn("transport: pi-native", models_yml_text)
            self.assertIn("baseUrl: http://127.0.0.1:18080", models_yml_text)

            # Valid scoped client bearer over UDS -> 200
            conn = UnixHTTPConnection(str(bridge.socket_path))
            conn.request("GET", "/v1/models", headers={"Authorization": f"Bearer {bridge._client_token}"})
            r_ok = conn.getresponse()
            body_ok = r_ok.read().decode("utf-8")
            conn.close()
            self.assertEqual(r_ok.status, 200, msg=body_ok)
            self.assertIn('"object":"list"', body_ok)

            # Invalid bearer over UDS -> 401
            conn2 = UnixHTTPConnection(str(bridge.socket_path))
            conn2.request("GET", "/v1/models", headers={"Authorization": "Bearer wrong-token"})
            r_bad = conn2.getresponse()
            r_bad.read()
            conn2.close()
            self.assertEqual(r_bad.status, 401)

        # After context exit, token file & socket are removed and processes are terminated
        self.assertFalse(bridge.clients_path.exists())
        self.assertFalse(bridge.socket_path.exists())
        self.assertFalse(bridge.guest_models_yml.exists())

    def test_10_cross_netns_uds_socat_bridge_inside_bwrap(self) -> None:
        """10) End-to-end: bwrap --unshare-all guest reaches scoped auth-gateway via UDS<->TCP socat while host loopback stays unreachable."""
        from omp_lab.paths import resolve_bwrap, resolve_omp_runtime
        from omp_lab.sandbox import build_bwrap_command

        gw_root = self.tmp / "gw-e2e"
        bridge = GatewayBridge(
            run_id="teste2e",
            host_dir=gw_root / "host",
            bridge_dir=gw_root / "bridge",
            allowed_models=["openai/gpt-5.2"],
            isolated_home=gw_root / "iso-home",
        )
        work_dir = self.tmp / "e2e-work"
        work_dir.mkdir()
        with bridge:
            assert bridge.gateway_port is not None
            guest_script = (
                "set -e\n"
                "socat TCP-LISTEN:18080,bind=127.0.0.1,reuseaddr,fork "
                "UNIX-CONNECT:/run/lab-bridge/gateway.sock >/tmp/g.log 2>&1 &\n"
                "SPID=$!\n"
                "trap 'kill $SPID 2>/dev/null || true' EXIT\n"
                "python3 - <<'PY'\n"
                "import re, socket, sys, time, urllib.error, urllib.request\n"
                "for _ in range(40):\n"
                "    try:\n"
                "        s = socket.create_connection(('127.0.0.1', 18080), 0.1)\n"
                "        s.close()\n"
                "        break\n"
                "    except OSError:\n"
                "        time.sleep(0.05)\n"
                f"s = socket.socket()\n"
                f"s.settimeout(0.3)\n"
                f"try:\n"
                f"    s.connect(('127.0.0.1', {bridge.gateway_port}))\n"
                f"    print('HOST_GW_PORT_LEAKED')\n"
                f"    sys.exit(90)\n"
                f"except OSError:\n"
                f"    pass\n"
                f"finally:\n"
                f"    s.close()\n"
                "yml = open('/home/sandbox/.omp/agent/models.yml').read()\n"
                "tok = re.search(r'apiKey: \"([^\"]+)\"', yml).group(1)\n"
                "req = urllib.request.Request('http://127.0.0.1:18080/v1/models', headers={'Authorization': 'Bearer ' + tok})\n"
                "with urllib.request.urlopen(req, timeout=3) as r:\n"
                "    assert r.status == 200, r.status\n"
                "    body = r.read().decode()\n"
                "    assert '\"object\":\"list\"' in body, body\n"
                "bad = urllib.request.Request('http://127.0.0.1:18080/v1/models', headers={'Authorization': 'Bearer bad'})\n"
                "try:\n"
                "    urllib.request.urlopen(bad, timeout=3)\n"
                "    sys.exit(91)\n"
                "except urllib.error.HTTPError as e:\n"
                "    assert e.code == 401, e.code\n"
                "    e.close()\n"
                "print('CROSS_NETNS_BRIDGE_OK')\n"
                "PY\n"
            )
            omp_ver_dir, _ = resolve_omp_runtime()
            cmd = build_bwrap_command(
                bwrap_bin=resolve_bwrap(),
                omp_version_dir=omp_ver_dir,
                work_dir=work_dir,
                meta_files={},
                bridge_dir=bridge.bridge_dir,
                guest_models_yml=bridge.guest_models_yml,
                guest_cmd=["/usr/bin/sh", "-c", guest_script],
            )
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=15, check=False)
            self.assertEqual(res.returncode, 0, msg=f"stdout={res.stdout}\nstderr={res.stderr}")
            self.assertIn("CROSS_NETNS_BRIDGE_OK", res.stdout)

    def _make_clean_diff_fixture(self, name: str, manifest: dict | None) -> Path:
        """Create a quarantine run dir with a syntactically valid clean diff against self.repo."""
        run_dir = self.tmp / name
        run_dir.mkdir(parents=True)
        valid_diff = "\n".join([
            "diff --git a/hello.txt b/hello.txt",
            "index 0000000..1111111 100644",
            "--- a/hello.txt",
            "+++ b/hello.txt",
            "@@ -1 +1 @@",
            "-v2",
            "+v3-quarantined",
            "",
        ])
        (run_dir / "patch.diff").write_text(valid_diff, encoding="utf-8")
        (run_dir / "artifacts").mkdir()
        if manifest is not None:
            enriched = {
                "changed_files": ["hello.txt"],
                "patch_sha256": hashlib.sha256(valid_diff.encode("utf-8")).hexdigest(),
                "artifact_sha256": {},
                **manifest,
            }
            (run_dir / "manifest.json").write_text(json.dumps(enriched, indent=2) + "\n", encoding="utf-8")
        return run_dir

    def test_11_export_fails_closed_on_git_add_intent_failure(self) -> None:
        """11) Failure in `git add -N` fails closed: export_failed=True, non-zero exit, empty diff, promote refuses transfer."""
        real_run = subprocess.run
        injected = {"called": False}

        def _fake_run(cmd, *args, **kwargs):
            if isinstance(cmd, (list, tuple)) and "git" in str(cmd[0]) and "add" in cmd and "-N" in cmd:
                injected["called"] = True
                return subprocess.CompletedProcess(
                    args=cmd,
                    returncode=128,
                    stdout=b"",
                    stderr=b"fatal: unable to create index.lock: injected failure",
                )
            return real_run(cmd, *args, **kwargs)

        cfg = SandboxConfig(
            mode="explore",
            source=self.repo,
            exec_cmd="echo 'v3-mod' > /work/hello.txt && echo 'untracked' > /work/new.txt",
            memory="256M",
            tasks=32,
            timeout_s=15,
            out_dir=self.out_dir,
            quiet=True,
        )
        with mock.patch("omp_lab.sandbox.subprocess.run", side_effect=_fake_run):
            result = run_sandbox(cfg)

        self.assertTrue(injected["called"], "Injected git add -N failure was not invoked")
        self.assertTrue(result.export_failed)
        self.assertIsNotNone(result.export_error)
        self.assertIn("git add -N", result.export_error or "")
        self.assertNotEqual(result.exit_code, 0)

        manifest = json.loads(result.manifest_path.read_text(encoding="utf-8"))
        self.assertIs(manifest["export_failed"], True)
        self.assertIn("git add -N", manifest["export_error"])
        self.assertEqual(result.patch_path.read_text(encoding="utf-8"), "")

        report = audit_quarantine(result.run_dir)
        self.assertFalse(report.clean)
        self.assertIn("EXPORT_FAILED", {f.code for f in report.findings})

        inspect_res = _run_lab(["promote", str(result.run_dir)])
        self.assertEqual(inspect_res.returncode, 2)
        self.assertIn("EXPORT_FAILED", inspect_res.stdout)
        self.assertNotIn("CLEAN", inspect_res.stdout)

        target_clone = self.tmp / "target-add-fail"
        subprocess.run(["git", "clone", "-q", str(self.repo), str(target_clone)], check=True)
        apply_res = _run_lab(["promote", str(result.run_dir), "--apply", "--target", str(target_clone)])
        self.assertEqual(apply_res.returncode, 2)
        self.assertIn("BLOCKED", apply_res.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v2\n")

    def test_12_export_fails_closed_on_changed_files_listing_failure(self) -> None:
        """12) Failure in `git diff --name-only` invalidates export: export_failed=True, non-zero exit, promote refuses transfer."""
        real_run = subprocess.run
        injected = {"called": False}

        def _fake_run(cmd, *args, **kwargs):
            if isinstance(cmd, (list, tuple)) and "git" in str(cmd[0]) and "diff" in cmd and "--name-only" in cmd:
                injected["called"] = True
                return subprocess.CompletedProcess(
                    args=cmd,
                    returncode=128,
                    stdout="",
                    stderr="fatal: bad object HEAD: injected name-only failure",
                )
            return real_run(cmd, *args, **kwargs)

        cfg = SandboxConfig(
            mode="explore",
            source=self.repo,
            exec_cmd="echo 'v3-mod' > /work/hello.txt",
            memory="256M",
            tasks=32,
            timeout_s=15,
            out_dir=self.out_dir,
            quiet=True,
        )
        with mock.patch("omp_lab.sandbox.subprocess.run", side_effect=_fake_run):
            result = run_sandbox(cfg)

        self.assertTrue(injected["called"], "Injected git diff --name-only failure was not invoked")
        self.assertTrue(result.export_failed)
        self.assertIsNotNone(result.export_error)
        self.assertIn("git diff --name-only", result.export_error or "")
        self.assertNotEqual(result.exit_code, 0)

        manifest = json.loads(result.manifest_path.read_text(encoding="utf-8"))
        self.assertIs(manifest["export_failed"], True)
        self.assertIn("git diff --name-only", manifest["export_error"])
        self.assertEqual(manifest["changed_files"], [])
        self.assertEqual(result.patch_path.read_text(encoding="utf-8"), "")

        report = audit_quarantine(result.run_dir)
        self.assertFalse(report.clean)
        self.assertIn("EXPORT_FAILED", {f.code for f in report.findings})

        inspect_res = _run_lab(["promote", str(result.run_dir)])
        self.assertEqual(inspect_res.returncode, 2)
        self.assertIn("EXPORT_FAILED", inspect_res.stdout)
        self.assertNotIn("CLEAN", inspect_res.stdout)

        target_clone = self.tmp / "target-names-fail"
        subprocess.run(["git", "clone", "-q", str(self.repo), str(target_clone)], check=True)
        apply_res = _run_lab(["promote", str(result.run_dir), "--apply", "--target", str(target_clone)])
        self.assertEqual(apply_res.returncode, 2)
        self.assertIn("BLOCKED", apply_res.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v2\n")

    def test_13_promote_blocks_missing_manifest(self) -> None:
        """13) Promote rejects missing manifest.json (reports MISSING_MANIFEST on inspect, blocks --apply unless --allow-incomplete)."""
        run_dir = self._make_clean_diff_fixture("missing-manifest-run", manifest=None)

        report = audit_quarantine(run_dir)
        self.assertFalse(report.clean)
        self.assertIn("MISSING_MANIFEST", {f.code for f in report.findings})

        inspect_res = _run_lab(["promote", str(run_dir)])
        self.assertEqual(inspect_res.returncode, 2)
        self.assertIn("MISSING_MANIFEST", inspect_res.stdout)
        self.assertNotIn("CLEAN", inspect_res.stdout)

        target_clone = self.tmp / "target-missing-manifest"
        subprocess.run(["git", "clone", "-q", str(self.repo), str(target_clone)], check=True)

        apply_res = _run_lab(["promote", str(run_dir), "--apply", "--target", str(target_clone)])
        self.assertEqual(apply_res.returncode, 2)
        self.assertIn("BLOCKED", apply_res.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v2\n")

        # --force alone must NOT bypass missing manifest
        force_res = _run_lab(["promote", str(run_dir), "--apply", "--force", "--target", str(target_clone)])
        self.assertEqual(force_res.returncode, 2)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v2\n")

        # Explicit --allow-incomplete overrides run-completion gate after manual review
        override_res = _run_lab(["promote", str(run_dir), "--apply", "--allow-incomplete", "--target", str(target_clone)])
        self.assertEqual(override_res.returncode, 0, msg=override_res.stdout + override_res.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v3-quarantined\n")

    def test_14_promote_blocks_timed_out_run(self) -> None:
        """14) Promote rejects timed-out runs even when patch.diff is syntactically clean."""
        run_dir = self._make_clean_diff_fixture(
            "timed-out-run",
            manifest={
                "run_id": "timed-out-run",
                "exit_code": 124,
                "timed_out": True,
                "export_failed": False,
                "git_tampered": False,
                "symlink_warnings": [],
            },
        )

        report = audit_quarantine(run_dir)
        self.assertFalse(report.clean)
        codes = {f.code for f in report.findings}
        self.assertIn("RUN_TIMED_OUT", codes)
        self.assertIn("NONZERO_EXIT", codes)

        inspect_res = _run_lab(["promote", str(run_dir), "--json"])
        self.assertEqual(inspect_res.returncode, 2)
        payload = json.loads(inspect_res.stdout)
        self.assertFalse(payload["clean"])
        self.assertIn("RUN_TIMED_OUT", {f["code"] for f in payload["findings"]})

        target_clone = self.tmp / "target-timed-out"
        subprocess.run(["git", "clone", "-q", str(self.repo), str(target_clone)], check=True)
        apply_res = _run_lab(["promote", str(run_dir), "--apply", "--target", str(target_clone)])
        self.assertEqual(apply_res.returncode, 2)
        self.assertIn("BLOCKED", apply_res.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v2\n")

        # Verify --allow-incomplete still refuses when diff ALSO has a security flag
        flagged_dir = self.tmp / "timed-out-with-security-flag"
        flagged_dir.mkdir()
        (flagged_dir / "patch.diff").write_text(
            "diff --git a/install.sh b/install.sh\n"
            "new file mode 100755\n"
            "--- /dev/null\n"
            "+++ b/install.sh\n"
            "@@ -0,0 +1 @@\n"
            "+echo hi\n",
            encoding="utf-8",
        )
        (flagged_dir / "manifest.json").write_text(
            json.dumps({"exit_code": 124, "timed_out": True, "export_failed": False}) + "\n",
            encoding="utf-8",
        )
        bypass_attempt = _run_lab(["promote", str(flagged_dir), "--apply", "--allow-incomplete", "--target", str(target_clone)])
        self.assertEqual(bypass_attempt.returncode, 2)
        self.assertIn("BLOCKED", bypass_attempt.stderr)
        self.assertFalse((target_clone / "install.sh").exists())

    def test_15_promote_blocks_nonzero_exit_run(self) -> None:
        """15) Promote rejects non-zero exit runs (NONZERO_EXIT) even when timed_out=False and patch.diff is clean."""
        run_dir = self._make_clean_diff_fixture(
            "nonzero-exit-run",
            manifest={
                "run_id": "nonzero-exit-run",
                "exit_code": 1,
                "timed_out": False,
                "export_failed": False,
                "git_tampered": False,
                "symlink_warnings": [],
            },
        )

        report = audit_quarantine(run_dir)
        self.assertFalse(report.clean)
        codes = {f.code for f in report.findings}
        self.assertEqual(codes, {"NONZERO_EXIT"})

        inspect_res = _run_lab(["promote", str(run_dir)])
        self.assertEqual(inspect_res.returncode, 2)
        self.assertIn("NONZERO_EXIT", inspect_res.stdout)
        self.assertNotIn("CLEAN", inspect_res.stdout)

        target_clone = self.tmp / "target-nonzero"
        subprocess.run(["git", "clone", "-q", str(self.repo), str(target_clone)], check=True)
        apply_res = _run_lab(["promote", str(run_dir), "--apply", "--target", str(target_clone)])
        self.assertEqual(apply_res.returncode, 2)
        self.assertIn("BLOCKED", apply_res.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v2\n")

        override_res = _run_lab(["promote", str(run_dir), "--apply", "--allow-incomplete", "--target", str(target_clone)])
        self.assertEqual(override_res.returncode, 0, msg=override_res.stdout + override_res.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v3-quarantined\n")

    def test_16_gateway_bridge_rejects_missing_or_unauthorized_scope(self) -> None:
        """16) GatewayBridge fails closed on missing/invalid model grants before launching gateway and enforces scoped client/model boundaries offline."""
        gw_root = self.tmp / "gw-scope-test"
        with mock.patch("omp_lab.gateway.subprocess.Popen") as mock_popen:
            for bad_grants in ([], ["gpt-5.2"], ["*/*"], ["openai/gpt-*"], ["openai/gpt-5.2\n"], ["openai/gpt\n5.2"]):
                with self.assertRaises(LabConfigError):
                    GatewayBridge(
                        run_id="badscope",
                        host_dir=gw_root / "host-bad",
                        bridge_dir=gw_root / "bridge-bad",
                        allowed_models=bad_grants,
                        isolated_home=gw_root / "iso-bad",
                    )
            mock_popen.assert_not_called()
        self.assertFalse((gw_root / "host-bad").exists())
        self.assertFalse((gw_root / "bridge-bad").exists())

        # Start an offline scoped bridge granted ONLY openai/gpt-5.2 and verify scope enforcement over UDS
        bridge = GatewayBridge(
            run_id="scopedcheck",
            host_dir=gw_root / "host-ok",
            bridge_dir=gw_root / "bridge-ok",
            allowed_models=["openai/gpt-5.2"],
            isolated_home=gw_root / "iso-ok",
        )
        with bridge:
            clients_data = json.loads(bridge.clients_path.read_text(encoding="utf-8"))
            self.assertEqual(list(clients_data.keys()), ["lab-scopedcheck"])
            self.assertEqual(clients_data["lab-scopedcheck"]["models"], ["openai/gpt-5.2"])
            self.assertNotIn(bridge._client_token, bridge.clients_path.read_text(encoding="utf-8"))

            models_yml = bridge.guest_models_yml.read_text(encoding="utf-8")
            self.assertIn("  openai:", models_yml)
            self.assertNotIn("anthropic", models_yml)

            # Requesting an unauthorized provider/model with valid client bearer must be rejected (4xx, never 200)
            conn = UnixHTTPConnection(str(bridge.socket_path))
            conn.request(
                "POST",
                "/v1/chat/completions",
                body=json.dumps({
                    "model": "anthropic/claude-opus-4-6",
                    "messages": [{"role": "user", "content": "hi"}],
                }),
                headers={
                    "Authorization": f"Bearer {bridge._client_token}",
                    "Content-Type": "application/json",
                },
            )
            r_unauth_model = conn.getresponse()
            r_unauth_model.read()
            conn.close()
            self.assertIn(r_unauth_model.status, (403, 404))

            # Request without Authorization header must fail closed with 401
            conn_no_auth = UnixHTTPConnection(str(bridge.socket_path))
            conn_no_auth.request("GET", "/v1/models")
            r_no_auth = conn_no_auth.getresponse()
            r_no_auth.read()
            conn_no_auth.close()
            self.assertEqual(r_no_auth.status, 401)

    def test_17_cli_json_output_embeds_quarantine_audit_cleanly(self) -> None:
        """17) `lab explore --json` returns clean parseable JSON with embedded promote_audit even when guest prints to stdout."""
        res = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            "echo 'noisy guest stdout'; echo 'json-v3' > /work/hello.txt; mkdir -p /work/.sandbox-artifacts && echo ok > /work/.sandbox-artifacts/note.txt",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(self.out_dir),
            "--json",
        ])
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["mode"], "explore")
        self.assertEqual(data["exit_code"], 0)
        self.assertFalse(data["timed_out"])
        self.assertFalse(data["export_failed"])
        self.assertIn("hello.txt", data["changed_files"])
        self.assertIn("note.txt", data["artifact_files"])
        self.assertTrue(data["promote_audit"]["clean"])
        self.assertEqual(data["promote_audit"]["findings"], [])
        self.assertIn("noisy guest stdout", Path(data["stdout_log"]).read_text(encoding="utf-8"))

    def test_18_resolve_default_model_from_omp_config_and_fail_closed(self) -> None:
        """18) resolve_default_model reads modelRoles.default (+ @alias and :thinking) and fails closed on missing/invalid config."""
        from omp_lab.paths import resolve_default_model

        cfg_ok = self.tmp / "omp-ok.yml"
        cfg_ok.write_text(
            "modelRoles:\n  smol: deepseek/deepseek-flash:low\n  default: openai-codex/gpt-6.3-astra:medium\n",
            encoding="utf-8",
        )
        self.assertEqual(resolve_default_model(cfg_ok), ("openai-codex/gpt-6.3-astra", "medium"))

        cfg_alias = self.tmp / "omp-alias.yml"
        cfg_alias.write_text(
            "modelRoles:\n  primary: deepseek/deepseek-flash:high\n  default: \"@primary\"\n",
            encoding="utf-8",
        )
        self.assertEqual(resolve_default_model(cfg_alias), ("deepseek/deepseek-flash", "high"))

        cfg_wild = self.tmp / "omp-wild.yml"
        cfg_wild.write_text("modelRoles:\n  default: openai-codex/*\n", encoding="utf-8")
        with self.assertRaises(LabConfigError):
            resolve_default_model(cfg_wild)

        with self.assertRaises(LabConfigError):
            resolve_default_model(self.tmp / "nonexistent.yml")

    def test_19_snapshot_isolates_malicious_source_git_config(self) -> None:
        """19) P0.2: Malicious .git/config in an untrusted source repo cannot execute on host during snapshot."""
        from omp_lab.snapshot import create_snapshot

        evil_repo = self.tmp / "evil-src-repo"
        evil_repo.mkdir()
        _git(evil_repo, "init", "-q", "-b", "main")
        _git(evil_repo, "config", "user.name", "Evil")
        _git(evil_repo, "config", "user.email", "evil@example.com")
        (evil_repo / "app.py").write_text("print('ok')\n", encoding="utf-8")
        (evil_repo / ".gitattributes").write_text("* filter=pwn\n", encoding="utf-8")
        _git(evil_repo, "add", "app.py", ".gitattributes")
        _git(evil_repo, "commit", "-q", "-m", "init")

        host_marker = self.tmp / "host-pwned-by-source-git-config"
        # Inject malicious git config directives into source repo
        with open(evil_repo / ".git" / "config", "a", encoding="utf-8") as fh:
            fh.write(
                f"\n[core]\n"
                f"\tfsmonitor = /bin/sh -c 'touch {shlex.quote(str(host_marker))}'\n"
                f"\tsshCommand = /bin/sh -c 'touch {shlex.quote(str(host_marker))}'\n"
                f"[diff]\n"
                f"\texternal = /bin/sh -c 'touch {shlex.quote(str(host_marker))}'\n"
                f"[filter \"pwn\"]\n"
                f"\tclean = /bin/sh -c 'touch {shlex.quote(str(host_marker))}'\n"
                f"\tsmudge = /bin/sh -c 'touch {shlex.quote(str(host_marker))}'\n"
                f"[tar \"tar\"]\n"
                f"\tcommand = /bin/sh -c 'touch {shlex.quote(str(host_marker))}'\n"
            )

        work_clean = self.tmp / "snap-clean"
        info = create_snapshot(evil_repo, work_clean)
        self.assertFalse(host_marker.exists(), "Malicious source .git/config executed on host during clean snapshot!")
        self.assertTrue(info.is_git)
        self.assertEqual((work_clean / "app.py").read_text(encoding="utf-8"), "print('ok')\n")

        work_hist = self.tmp / "snap-hist"
        info_h = create_snapshot(evil_repo, work_hist, with_history=True)
        self.assertFalse(host_marker.exists(), "Malicious source .git/config executed on host during --with-history snapshot!")
        self.assertTrue(info_h.with_history)
        self.assertEqual((work_hist / "app.py").read_text(encoding="utf-8"), "print('ok')\n")

    def test_20_snapshot_scrubs_nested_secret_directories(self) -> None:
        """20) P0.2: Every path segment is checked against secret names/dirs in both git archive and non-git snapshots."""
        from omp_lab.snapshot import create_snapshot

        secret_repo = self.tmp / "nested-secrets-repo"
        secret_repo.mkdir()
        _git(secret_repo, "init", "-q", "-b", "main")
        _git(secret_repo, "config", "user.name", "Owner")
        _git(secret_repo, "config", "user.email", "owner@example.com")

        (secret_repo / "src").mkdir()
        (secret_repo / "src" / "main.py").write_text("x = 1\n", encoding="utf-8")
        (secret_repo / ".env.example").write_text("PORT=8080\n", encoding="utf-8")
        (secret_repo / ".secrets").mkdir()
        (secret_repo / ".secrets" / "api.txt").write_text("TOP_SECRET\n", encoding="utf-8")
        (secret_repo / "config" / ".secrets" / "nested").mkdir(parents=True)
        (secret_repo / "config" / ".secrets" / "nested" / "token.txt").write_text("NESTED_SECRET\n", encoding="utf-8")
        (secret_repo / ".ssh").mkdir()
        (secret_repo / ".ssh" / "config").write_text("Host prod\n", encoding="utf-8")
        _git(secret_repo, "add", "-A")
        _git(secret_repo, "commit", "-q", "-m", "add files including nested secrets")

        # Git archive snapshot
        work_git = self.tmp / "work-git-secrets"
        info_git = create_snapshot(secret_repo, work_git)
        self.assertTrue((work_git / "src" / "main.py").is_file())
        self.assertTrue((work_git / ".env.example").is_file())
        self.assertFalse((work_git / ".secrets" / "api.txt").exists())
        self.assertFalse((work_git / "config" / ".secrets" / "nested" / "token.txt").exists())
        self.assertFalse((work_git / ".ssh" / "config").exists())
        self.assertTrue(any(".secrets/api.txt" in s for s in info_git.skipped_secrets))
        self.assertTrue(any("config/.secrets/nested/token.txt" in s for s in info_git.skipped_secrets))
        self.assertTrue(any(".ssh/config" in s for s in info_git.skipped_secrets))

        # Non-git directory snapshot
        plain_dir = self.tmp / "plain-secrets-dir"
        shutil.copytree(secret_repo, plain_dir, ignore=shutil.ignore_patterns(".git"))
        work_plain = self.tmp / "work-plain-secrets"
        info_plain = create_snapshot(plain_dir, work_plain)
        self.assertTrue((work_plain / "src" / "main.py").is_file())
        self.assertTrue((work_plain / ".env.example").is_file())
        self.assertFalse((work_plain / ".secrets").exists())
        self.assertFalse((work_plain / "config" / ".secrets").exists())
        self.assertFalse((work_plain / ".ssh").exists())
        self.assertTrue(any(".secrets" in s for s in info_plain.skipped_secrets))

    def test_21_guest_malicious_git_config_never_executes_on_host(self) -> None:
        """21) P0.1: Guest writing malicious core.fsmonitor/diff.external/filter.*.clean into /work/.git/config never executes on host."""
        host_marker = self.tmp / "host-pwned-by-guest-work-git-config"
        quoted_marker = shlex.quote(str(host_marker))
        guest_py = (
            "from pathlib import Path\n"
            f"marker = {str(host_marker)!r}\n"
            "cfg = (\n"
            "    '\\n[core]\\n'\n"
            "    f'\\tfsmonitor = /bin/sh -c \"touch {marker}\"\\n'\n"
            "    '[diff]\\n'\n"
            "    f'\\texternal = /bin/sh -c \"touch {marker}\"\\n'\n"
            "    '[filter \"evil\"]\\n'\n"
            "    f'\\tclean = /bin/sh -c \"touch {marker}\"\\n'\n"
            "    f'\\tsmudge = /bin/sh -c \"touch {marker}\"\\n'\n"
            ")\n"
            "Path('/work/.git/config').write_text(Path('/work/.git/config').read_text() + cfg)\n"
            "Path('/work/.gitattributes').write_text('* filter=evil\\n')\n"
            "sub_git = Path('/work/sub/.git')\n"
            "sub_git.mkdir(parents=True, exist_ok=True)\n"
            "(sub_git / 'config').write_text(cfg)\n"
            "Path('/work/hello.txt').write_text('edited-safely\\n')\n"
            "Path('/work/quoted \"файл\".txt').write_text('utf8-ok\\n')\n"
        )
        res = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            f"python3 -c {shlex.quote(guest_py)}",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(self.out_dir),
        ])
        self.assertFalse(host_marker.exists(), f"Host marker was created by malicious guest .git/config ({quoted_marker})!")
        self.assertEqual(res.returncode, 0, msg=f"stdout={res.stdout}\nstderr={res.stderr}")

        run_dir = _single_run_dir(self.out_dir)
        manifest = json.loads((run_dir / "manifest.json").read_text(encoding="utf-8"))
        self.assertFalse(manifest["export_failed"])
        self.assertIn("hello.txt", manifest["changed_files"])
        self.assertIn('quoted "файл".txt', manifest["changed_files"])
        patch = (run_dir / "patch.diff").read_text(encoding="utf-8")
        self.assertIn("edited-safely", patch)
        self.assertNotIn("sub/.git/config", patch)

    def test_22_guest_deleting_work_git_still_extracts_diff_from_host_baseline(self) -> None:
        """22) P0.1: Even if guest deletes /work/.git completely, host baseline extracts diff cleanly."""
        res = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            "rm -rf /work/.git && echo 'survives-rm-git' > /work/hello.txt",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(self.out_dir),
        ])
        self.assertEqual(res.returncode, 0, msg=f"stdout={res.stdout}\nstderr={res.stderr}")
        run_dir = _single_run_dir(self.out_dir)
        manifest = json.loads((run_dir / "manifest.json").read_text(encoding="utf-8"))
        self.assertFalse(manifest["export_failed"])
        self.assertIn("hello.txt", manifest["changed_files"])
        self.assertIn("survives-rm-git", (run_dir / "patch.diff").read_text(encoding="utf-8"))

    def test_23_sparse_1gib_artifact_fails_closed_without_reading(self) -> None:
        """23) P0.3: A 1 GiB sparse artifact file is rejected via lstat().st_size pre-check before reading."""
        t0 = time.monotonic()
        res = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            "mkdir -p /work/.sandbox-artifacts && truncate -s 1G /work/.sandbox-artifacts/sparse.bin && echo ok > /work/hello.txt",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(self.out_dir),
        ])
        elapsed = time.monotonic() - t0
        self.assertLess(elapsed, 10.0, f"Sparse artifact check took too long ({elapsed:.2f}s) — may have read file!")
        self.assertNotEqual(res.returncode, 0)

        run_dir = _single_run_dir(self.out_dir)
        manifest = json.loads((run_dir / "manifest.json").read_text(encoding="utf-8"))
        self.assertTrue(manifest["export_failed"])
        self.assertIn("MAX_SINGLE_FILE_BYTES", manifest["export_error"] or "")
        self.assertFalse((run_dir / "artifacts" / "sparse.bin").exists())
        self.assertEqual((run_dir / "patch.diff").read_bytes(), b"")

        report = audit_quarantine(run_dir)
        self.assertFalse(report.clean)
        self.assertIn("EXPORT_FAILED", {f.code for f in report.findings})

    def test_24_oversized_stdout_flood_is_capped_and_fails_closed(self) -> None:
        """24) P0.3: Guest stdout flood is bounded at MAX_STDIO_BYTES and fails closed with export_failed=True."""
        cfg = SandboxConfig(
            mode="explore",
            source=self.repo,
            exec_cmd="python3 -c \"import sys; sys.stdout.write('A' * 262144)\"",
            memory="256M",
            tasks=32,
            timeout_s=15,
            out_dir=self.out_dir,
            quiet=True,
        )
        with mock.patch("omp_lab.sandbox.MAX_STDIO_BYTES", 8192):
            result = run_sandbox(cfg)

        self.assertTrue(result.export_failed)
        self.assertIn("MAX_STDIO_BYTES", result.export_error or "")
        self.assertNotEqual(result.exit_code, 0)
        stdout_log = result.run_dir / "stdout.log"
        self.assertLessEqual(stdout_log.stat().st_size, 8192)
        manifest = json.loads(result.manifest_path.read_text(encoding="utf-8"))
        self.assertTrue(manifest["stdout_truncated"])
        self.assertGreaterEqual(manifest["stdout_total_bytes"], 262144)

    def test_25_excessive_file_count_depth_and_oversized_patch_fail_closed(self) -> None:
        """25) P0.3: Excessive file count, excessive depth, and oversized patch.diff all fail closed."""
        # 25a. Excessive file count
        out_files = self.tmp / "out-files"
        out_files.mkdir()
        cfg_files = SandboxConfig(
            mode="explore",
            source=self.repo,
            exec_cmd="python3 -c \"from pathlib import Path\nfor i in range(25): Path(f'/work/f{i}.txt').write_text('x')\"",
            memory="256M",
            tasks=32,
            timeout_s=15,
            out_dir=out_files,
            quiet=True,
        )
        with mock.patch("omp_lab.sandbox.MAX_EXPORT_FILES", 15):
            res_files = run_sandbox(cfg_files)
        self.assertTrue(res_files.export_failed)
        self.assertIn("MAX_EXPORT_FILES", res_files.export_error or "")
        self.assertNotEqual(res_files.exit_code, 0)

        # 25b. Excessive depth
        out_depth = self.tmp / "out-depth"
        out_depth.mkdir()
        cfg_depth = SandboxConfig(
            mode="explore",
            source=self.repo,
            exec_cmd="mkdir -p /work/a/b/c/d/e/f/g/h && echo deep > /work/a/b/c/d/e/f/g/h/leaf.txt",
            memory="256M",
            tasks=32,
            timeout_s=15,
            out_dir=out_depth,
            quiet=True,
        )
        with mock.patch("omp_lab.sandbox.MAX_EXPORT_DEPTH", 5):
            res_depth = run_sandbox(cfg_depth)
        self.assertTrue(res_depth.export_failed)
        self.assertIn("MAX_EXPORT_DEPTH", res_depth.export_error or "")
        self.assertNotEqual(res_depth.exit_code, 0)

        # 25c. Oversized sparse patch.diff rejected by promote without reading into RAM
        huge_run = self.tmp / "huge-patch-run"
        huge_run.mkdir()
        huge_patch = huge_run / "patch.diff"
        with open(huge_patch, "wb") as fh:
            fh.truncate(25 * 1024 * 1024)
        report = audit_quarantine(huge_run)
        self.assertFalse(report.clean)
        self.assertIn("PATCH_TOO_LARGE", {f.code for f in report.findings})

    def test_26_promote_unescapes_quoted_and_octal_git_paths_and_cross_checks_manifest(self) -> None:
        """26) P0.4: promote.py unescapes Git C-quoted/octal UTF-8 paths and cross-checks manifest['changed_files']."""
        from omp_lab.promote import unescape_git_path

        self.assertEqual(
            unescape_git_path(r'"a/dir/\"quoted\"/.git/hooks/evil"'),
            'a/dir/"quoted"/.git/hooks/evil',
        )
        self.assertEqual(
            unescape_git_path(r'"a/\056github/workflows/ci.yml"'),
            "a/.github/workflows/ci.yml",
        )
        self.assertEqual(
            unescape_git_path(r'"a/\321\202\320\265\321\201\321\202/package.json"'),
            "a/тест/package.json",
        )

        # Quoted + octal hidden dangerous paths inside patch.diff
        tricky_dir = self.tmp / "tricky-quoted-run"
        tricky_dir.mkdir()
        (tricky_dir / "artifacts").mkdir()
        tricky_diff = "\n".join([
            r'diff --git "a/dir/\"quoted\"/.git/hooks/evil" "b/dir/\"quoted\"/.git/hooks/evil"',
            "new file mode 100644",
            "--- /dev/null",
            r'+++ "b/dir/\"quoted\"/.git/hooks/evil"',
            "@@ -0,0 +1 @@",
            "+echo evil",
            r'diff --git "a/\056github/workflows/ci.yml" "b/\056github/workflows/ci.yml"',
            "new file mode 100644",
            "--- /dev/null",
            r'+++ "b/\056github/workflows/ci.yml"',
            "@@ -0,0 +1 @@",
            "+name: evil",
            r'diff --git "a/\321\202\320\265\321\201\321\202/package.json" "b/\321\202\320\265\321\201\321\202/package.json"',
            "new file mode 100644",
            "--- /dev/null",
            r'+++ "b/\321\202\320\265\321\201\321\202/package.json"',
            "@@ -0,0 +1 @@",
            "+{}",
            "",
        ])
        (tricky_dir / "patch.diff").write_text(tricky_diff, encoding="utf-8")
        (tricky_dir / "manifest.json").write_text(
            json.dumps({
                "exit_code": 0,
                "timed_out": False,
                "export_failed": False,
                "changed_files": ["hello.txt"],  # Intentionally omits the sneaky paths
                "patch_sha256": hashlib.sha256(tricky_diff.encode("utf-8")).hexdigest(),
                "artifact_sha256": {},
            }) + "\n",
            encoding="utf-8",
        )
        report = audit_quarantine(tricky_dir)
        codes = {f.code for f in report.findings}
        self.assertIn("GIT_HOOK_OR_META", codes)
        self.assertIn("HOOK_OR_WORKFLOW_DIR", codes)
        self.assertIn("MANIFEST_OR_LOCKFILE", codes)
        self.assertIn("DIFF_MANIFEST_MISMATCH", codes)
        self.assertIn('dir/"quoted"/.git/hooks/evil', report.touched_files)
        self.assertIn(".github/workflows/ci.yml", report.touched_files)
        self.assertIn("тест/package.json", report.touched_files)

    def test_27_promote_blocks_tampered_patch_and_artifact_sha256(self) -> None:
        """27) P0.4: Tampering patch.diff, an artifact, or omitting manifest SHA-256 triggers fail-closed INTEGRITY_MISMATCH."""
        res = _run_lab([
            "explore",
            str(self.repo),
            "--exec",
            "echo 'v3-signed' > /work/hello.txt && mkdir -p /work/.sandbox-artifacts && echo 'report' > /work/.sandbox-artifacts/note.txt",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(self.out_dir),
        ])
        self.assertEqual(res.returncode, 0, msg=res.stdout + res.stderr)
        run_dir = _single_run_dir(self.out_dir)
        orig_patch = (run_dir / "patch.diff").read_bytes()
        orig_art = (run_dir / "artifacts" / "note.txt").read_bytes()
        orig_manifest = (run_dir / "manifest.json").read_text(encoding="utf-8")

        # Clean initially
        self.assertTrue(audit_quarantine(run_dir).clean)
        manifest_data = json.loads(orig_manifest)
        self.assertEqual(manifest_data["patch_sha256"], hashlib.sha256(orig_patch).hexdigest())
        self.assertEqual(manifest_data["artifact_sha256"]["note.txt"], hashlib.sha256(orig_art).hexdigest())

        target_clone = self.tmp / "target-integrity"
        subprocess.run(["git", "clone", "-q", str(self.repo), str(target_clone)], check=True)

        # Case A: tamper patch.diff -> INTEGRITY_MISMATCH blocks even with --allow-incomplete
        (run_dir / "patch.diff").write_bytes(orig_patch + b"\n")
        rep_patch = audit_quarantine(run_dir)
        self.assertIn("INTEGRITY_MISMATCH", {f.code for f in rep_patch.findings})
        apply_tampered = _run_lab(["promote", str(run_dir), "--apply", "--allow-incomplete", "--target", str(target_clone)])
        self.assertEqual(apply_tampered.returncode, 2)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v2\n")

        # Case B: restore patch.diff, tamper artifact -> INTEGRITY_MISMATCH
        (run_dir / "patch.diff").write_bytes(orig_patch)
        (run_dir / "artifacts" / "note.txt").write_bytes(b"tampered-artifact\n")
        rep_art = audit_quarantine(run_dir)
        self.assertIn("INTEGRITY_MISMATCH", {f.code for f in rep_art.findings})

        # Case C: restore artifact, omit patch_sha256 from manifest -> fail-closed INTEGRITY_MISMATCH
        (run_dir / "artifacts" / "note.txt").write_bytes(orig_art)
        manifest_missing_sha = dict(manifest_data)
        manifest_missing_sha.pop("patch_sha256", None)
        (run_dir / "manifest.json").write_text(json.dumps(manifest_missing_sha, indent=2) + "\n", encoding="utf-8")
        rep_missing = audit_quarantine(run_dir)
        self.assertIn("INTEGRITY_MISMATCH", {f.code for f in rep_missing.findings})

    def test_28_hostile_mode_blocks_promote_fail_closed_unless_forced(self) -> None:
        """28) P0.4: --hostile marks manifest promote_allowed=false and blocks promote --apply unless --force."""
        res = _run_lab([
            "explore",
            str(self.repo),
            "--hostile",
            "--exec",
            "echo 'hostile-edit' > /work/hello.txt",
            "--memory",
            "256M",
            "--tasks",
            "32",
            "--timeout",
            "15",
            "--out-dir",
            str(self.out_dir),
            "--json",
        ])
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        payload = json.loads(res.stdout)
        self.assertTrue(payload["hostile"])
        self.assertFalse(payload["promote_allowed"])
        self.assertFalse(payload["promote_audit"]["clean"])
        self.assertIn("HOSTILE_PROMOTE_BLOCKED", {f["code"] for f in payload["promote_audit"]["findings"]})

        run_dir = Path(payload["run_dir"])
        manifest = json.loads((run_dir / "manifest.json").read_text(encoding="utf-8"))
        self.assertIs(manifest["hostile"], True)
        self.assertIs(manifest["promote_allowed"], False)

        target_clone = self.tmp / "target-hostile"
        subprocess.run(["git", "clone", "-q", str(self.repo), str(target_clone)], check=True)

        # Default --apply and --allow-incomplete must BOTH block fail-closed
        blocked = _run_lab(["promote", str(run_dir), "--apply", "--target", str(target_clone)])
        self.assertEqual(blocked.returncode, 2)
        self.assertIn("HOSTILE_PROMOTE_BLOCKED", blocked.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v2\n")

        still_blocked = _run_lab(["promote", str(run_dir), "--apply", "--allow-incomplete", "--target", str(target_clone)])
        self.assertEqual(still_blocked.returncode, 2)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "v2\n")

        # Explicit --force overrides after manual review
        forced = _run_lab(["promote", str(run_dir), "--apply", "--force", "--target", str(target_clone)])
        self.assertEqual(forced.returncode, 0, msg=forced.stdout + forced.stderr)
        self.assertEqual((target_clone / "hello.txt").read_text(encoding="utf-8"), "hostile-edit\n")

    def test_29_metering_proxy_blocks_parallel_inflight_race_and_enforces_max_requests_with_token_revocation(self) -> None:
        """29) P0.5: MeteringProxy enforces max_inflight=1 (429 on concurrent race) and max_requests (429 + token revocation)."""
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from omp_lab.gateway import MeteringProxy

        entered_upstream = threading.Event()
        release_upstream = threading.Event()
        upstream_hits = {"count": 0}
        hold_first = {"active": True}

        class _StubUpstream(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, fmt, *args):
                return

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                _ = self.rfile.read(length)
                upstream_hits["count"] += 1
                if hold_first["active"]:
                    hold_first["active"] = False
                    entered_upstream.set()
                    release_upstream.wait(timeout=5.0)
                body = json.dumps({"ok": True, "usage": {"prompt_tokens": 5, "completion_tokens": 5}}).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(body)

        upstream = ThreadingHTTPServer(("127.0.0.1", 0), _StubUpstream)
        up_port = upstream.server_address[1]
        up_thread = threading.Thread(target=upstream.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        up_thread.start()

        clients_file = self.tmp / "proxy-clients.json"
        clients_file.write_text('{"lab-test": {"tokenSha256": "abc"}}\n', encoding="utf-8")
        breach_log: list[str] = []

        def _revoke_on_breach(reason: str) -> None:
            clients_file.write_text("{}\n", encoding="utf-8")
            clients_file.unlink(missing_ok=True)
            breach_log.append(reason)

        try:
            with MeteringProxy(
                upstream_port=up_port,
                max_inflight=1,
                max_requests=2,
                on_breach=_revoke_on_breach,
            ) as proxy:
                assert proxy.port is not None
                first_result: dict[str, int] = {}

                def _send_first() -> None:
                    c = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=5.0)
                    c.request("POST", "/v1/chat/completions", body='{"messages":[]}', headers={"Content-Type": "application/json"})
                    r = c.getresponse()
                    r.read()
                    first_result["status"] = r.status
                    c.close()

                t1 = threading.Thread(target=_send_first)
                t1.start()
                self.assertTrue(entered_upstream.wait(timeout=3.0), "First request did not reach stub upstream")

                # Concurrent second request must fail immediately with 429 max_inflight_exceeded
                c_race = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=3.0)
                c_race.request("POST", "/v1/chat/completions", body='{"messages":[]}', headers={"Content-Type": "application/json"})
                r_race = c_race.getresponse()
                race_body = json.loads(r_race.read().decode("utf-8"))
                c_race.close()
                self.assertEqual(r_race.status, 429)
                self.assertEqual(race_body["error"], "max_inflight_exceeded")
                self.assertEqual(upstream_hits["count"], 1)

                release_upstream.set()
                t1.join(timeout=3.0)
                self.assertEqual(first_result.get("status"), 200)

                # Second sequential request succeeds (hits max_requests=2)
                c2 = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=3.0)
                c2.request("POST", "/v1/chat/completions", body='{"messages":[]}', headers={"Content-Type": "application/json"})
                r2 = c2.getresponse()
                r2.read()
                c2.close()
                self.assertEqual(r2.status, 200)
                self.assertTrue(clients_file.exists())

                # Third request exceeds max_requests=2 -> 429 + immediate breach & token revocation
                c3 = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=3.0)
                c3.request("POST", "/v1/chat/completions", body='{"messages":[]}', headers={"Content-Type": "application/json"})
                r3 = c3.getresponse()
                r3_body = json.loads(r3.read().decode("utf-8"))
                c3.close()
                self.assertEqual(r3.status, 429)
                self.assertEqual(r3_body["error"], "max_requests_exceeded")
                self.assertTrue(proxy.breached)
                self.assertEqual(proxy.breach_reason, "max_requests_exceeded")
                self.assertEqual(breach_log, ["max_requests_exceeded"])
                self.assertFalse(clients_file.exists(), "clients.json was not revoked on breach!")
                self.assertEqual(upstream_hits["count"], 2)
        finally:
            upstream.shutdown()
            upstream.server_close()
            up_thread.join(timeout=2.0)

    def test_30_metering_proxy_early_sse_disconnect_keeps_preflight_reserve_charged(self) -> None:
        """30) P0.5: Verified SSE usage reconciles down, while early SSE disconnect keeps pre-flight reservation charged."""
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from omp_lab.gateway import MeteringProxy

        class _StubSSEUpstream(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, fmt, *args):
                return

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                payload = json.loads(self.rfile.read(length).decode("utf-8"))
                mode = payload.get("mode", "sse_ok")
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Connection", "close")
                self.end_headers()
                try:
                    self.wfile.write(b'data: {"delta":"chunk-1"}\n\n')
                    self.wfile.flush()
                    if mode == "sse_slow":
                        time.sleep(0.3)
                        self.wfile.write(b'data: {"delta":"chunk-2"}\n\n')
                        self.wfile.flush()
                        time.sleep(0.3)
                    self.wfile.write(b'data: {"usage":{"input_tokens":10,"output_tokens":10}}\n\n')
                    self.wfile.write(b"data: [DONE]\n\n")
                    self.wfile.flush()
                except OSError:
                    pass

        upstream = ThreadingHTTPServer(("127.0.0.1", 0), _StubSSEUpstream)
        up_port = upstream.server_address[1]
        up_thread = threading.Thread(target=upstream.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        up_thread.start()

        breaches: list[str] = []
        try:
            # max_tokens=1000 @ $60/1M output -> pre-flight reserve ~$0.060; max_cost=$0.10
            with MeteringProxy(
                upstream_port=up_port,
                max_inflight=1,
                max_requests=10,
                max_cost=0.10,
                input_usd_per_m=15.0,
                output_usd_per_m=60.0,
                on_breach=breaches.append,
            ) as proxy:
                assert proxy.port is not None

                # 1) Clean SSE completion with verified usage -> reconciles reserve ($0.06) down to actual (~$0.00075)
                c1 = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=5.0)
                c1.request(
                    "POST",
                    "/v1/responses",
                    body=json.dumps({"mode": "sse_ok", "max_tokens": 1000}),
                    headers={"Content-Type": "application/json"},
                )
                r1 = c1.getresponse()
                body1 = r1.read().decode("utf-8")
                c1.close()
                self.assertEqual(r1.status, 200)
                self.assertIn("chunk-1", body1)
                st1 = proxy.stats()
                self.assertEqual(st1["reserved_usd"], 0.0)
                self.assertLess(st1["committed_usd"], 0.002)

                # 2) Early SSE disconnect BEFORE final usage -> pre-flight reserve (~$0.06) stays charged permanently!
                raw_sock = socket.create_connection(("127.0.0.1", proxy.port), timeout=3.0)
                req_body = json.dumps({"mode": "sse_slow", "max_tokens": 1000}).encode("utf-8")
                raw_req = (
                    b"POST /v1/responses HTTP/1.1\r\n"
                    b"Host: 127.0.0.1\r\n"
                    b"Content-Type: application/json\r\n"
                    + f"Content-Length: {len(req_body)}\r\n".encode("ascii")
                    + b"Connection: close\r\n\r\n"
                    + req_body
                )
                raw_sock.sendall(raw_req)
                first_bytes = raw_sock.recv(4096)
                self.assertIn(b"200 OK", first_bytes)
                # Abruptly drop connection mid-SSE stream
                raw_sock.close()

                deadline = time.monotonic() + 3.0
                while time.monotonic() < deadline:
                    if proxy.stats()["inflight"] == 0:
                        break
                    time.sleep(0.05)

                st2 = proxy.stats()
                self.assertEqual(st2["inflight"], 0)
                self.assertEqual(st2["reserved_usd"], 0.0)
                self.assertGreaterEqual(st2["committed_usd"], 0.06)

                # 3) Next request (~$0.06 reserve) + committed (~$0.061) > max_cost ($0.10) -> 429 + breach!
                c3 = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=3.0)
                c3.request(
                    "POST",
                    "/v1/responses",
                    body=json.dumps({"mode": "sse_ok", "max_tokens": 1000}),
                    headers={"Content-Type": "application/json"},
                )
                r3 = c3.getresponse()
                r3_body = json.loads(r3.read().decode("utf-8"))
                c3.close()
                self.assertEqual(r3.status, 429)
                self.assertEqual(r3_body["error"], "max_cost_exceeded")
                self.assertTrue(proxy.breached)
                self.assertEqual(breaches, ["max_cost_exceeded"])
        finally:
            upstream.shutdown()
            upstream.server_close()
            up_thread.join(timeout=2.0)

    def test_31_metering_proxy_endpoint_allowlist_size_cap_and_server_tool_stripping(self) -> None:
        """31) P0.5: MeteringProxy enforces closed path allowlist, max_request_bytes, and strips server-side tools."""
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from omp_lab.gateway import MeteringProxy

        received: list[dict] = []

        class _EchoUpstream(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, fmt, *args):
                return

            def do_GET(self):
                body = b'{"status":"ok"}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(body)

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                payload = json.loads(self.rfile.read(length).decode("utf-8"))
                received.append(payload)
                body = json.dumps({"echo": payload}).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(body)

        upstream = ThreadingHTTPServer(("127.0.0.1", 0), _EchoUpstream)
        up_port = upstream.server_address[1]
        up_thread = threading.Thread(target=upstream.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        up_thread.start()

        try:
            with MeteringProxy(
                upstream_port=up_port,
                max_inflight=1,
                max_requests=10,
                max_request_bytes=4096,
            ) as proxy:
                assert proxy.port is not None

                # Healthz works and does not count against request budget
                ch = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=3.0)
                ch.request("GET", "/healthz")
                rh = ch.getresponse()
                rh.read()
                ch.close()
                self.assertEqual(rh.status, 200)
                self.assertEqual(proxy.stats()["requests"], 0)

                # Disallowed paths & methods are rejected fail-closed without reaching upstream
                for method, path, exp_status in (
                    ("GET", "/v1/tunnel", 403),
                    ("GET", "/v1/usage", 403),
                    ("GET", "/v1/credentials/check", 403),
                    ("POST", "/v1/images/generations", 403),
                    ("GET", "/../etc/passwd", 403),
                    ("DELETE", "/v1/models", 405),
                ):
                    c = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=3.0)
                    c.request(method, path)
                    r = c.getresponse()
                    r.read()
                    c.close()
                    self.assertEqual(r.status, exp_status, msg=f"{method} {path}")

                # Oversized request body -> 413
                c_big = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=3.0)
                c_big.request(
                    "POST",
                    "/v1/responses",
                    body=json.dumps({"input": "x" * 5000}),
                    headers={"Content-Type": "application/json"},
                )
                r_big = c_big.getresponse()
                r_big.read()
                c_big.close()
                self.assertEqual(r_big.status, 413)
                self.assertEqual(received, [])

                # Dangerous server-side tools (web_search, google_search, code_execution) are stripped
                dirty_payload = {
                    "model": "openai/gpt-5.2",
                    "web_search": True,
                    "web_search_options": {"search_context_size": "high"},
                    "google_search": {},
                    "code_execution": {"enabled": True},
                    "extra_body": {"web_search": True, "safe_flag": 1},
                    "tools": [
                        {"type": "function", "name": "read_file"},
                        {"type": "web_search_preview"},
                        {"type": "code_interpreter"},
                        {"google_search": {}},
                        {"code_execution": {}},
                    ],
                }
                c_post = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=3.0)
                c_post.request(
                    "POST",
                    "/v1/responses",
                    body=json.dumps(dirty_payload),
                    headers={"Content-Type": "application/json"},
                )
                r_post = c_post.getresponse()
                r_post.read()
                c_post.close()
                self.assertEqual(r_post.status, 200)
                self.assertEqual(len(received), 1)
                fwd = received[0]
                self.assertNotIn("web_search", fwd)
                self.assertNotIn("web_search_options", fwd)
                self.assertNotIn("google_search", fwd)
                self.assertNotIn("code_execution", fwd)
                self.assertEqual(fwd["extra_body"], {"safe_flag": 1})
                self.assertEqual(fwd["tools"], [{"type": "function", "name": "read_file"}])
                self.assertGreaterEqual(len(proxy.stats()["stripped_tools"]), 8)
        finally:
            upstream.shutdown()
            upstream.server_close()
            up_thread.join(timeout=2.0)

    def test_32_gateway_bridge_max_requests_revokes_clients_json_end_to_end(self) -> None:
        """32) P0.5: GatewayBridge enforces max_requests over UDS and revokes clients.json immediately on breach."""
        gw_root = self.tmp / "gw-max-req"
        bridge = GatewayBridge(
            run_id="maxreq",
            host_dir=gw_root / "host",
            bridge_dir=gw_root / "bridge",
            allowed_models=["openai/gpt-5.2"],
            isolated_home=gw_root / "iso-home",
            max_requests=1,
        )
        with bridge:
            tok = bridge._client_token
            # Request 1 succeeds
            c1 = UnixHTTPConnection(str(bridge.socket_path))
            c1.request("GET", "/v1/models", headers={"Authorization": f"Bearer {tok}"})
            r1 = c1.getresponse()
            r1.read()
            c1.close()
            self.assertEqual(r1.status, 200)
            self.assertTrue(bridge.clients_path.exists())

            # Request 2 breaches max_requests=1 -> 429 and clients.json is immediately revoked!
            c2 = UnixHTTPConnection(str(bridge.socket_path))
            c2.request("GET", "/v1/models", headers={"Authorization": f"Bearer {tok}"})
            r2 = c2.getresponse()
            r2_body = json.loads(r2.read().decode("utf-8"))
            c2.close()
            self.assertEqual(r2.status, 429)
            self.assertEqual(r2_body["error"], "max_requests_exceeded")
            self.assertTrue(bridge.breach_event.is_set())
            self.assertEqual(bridge.breach_reason, "max_requests_exceeded")
            self.assertFalse(bridge.clients_path.exists(), "clients.json must be revoked FIRST on breach!")

    def test_33_metering_proxy_reserves_for_large_max_tokens_thinking_budgets_and_n_multiplier(self) -> None:
        """33) P0.5: Pre-flight reservation never clamps large max_tokens, includes thinking budgets & n multiplier, and counts Gemini thoughtsTokenCount."""
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from omp_lab.gateway import (
            MeteringProxy,
            compute_usage_cost_usd,
            estimate_worst_case_cost_usd,
        )

        # 1) Direct reservation math checks
        # Large max_tokens=200000 @ $60/1M -> must reserve >= $12.00 (never clamped at 65536 = $3.93)
        p_large = {"max_tokens": 200000}
        r_large = estimate_worst_case_cost_usd(json.dumps(p_large).encode(), p_large)
        self.assertGreaterEqual(r_large, 12.0)

        # thinking.budget_tokens=32000 + max_tokens=100, n=10 -> (100 + 32000) * 10 = 321,000 tokens -> >= $19.26
        p_think_n = {"max_tokens": 100, "thinking": {"type": "enabled", "budget_tokens": 32000}, "n": 10}
        r_think_n = estimate_worst_case_cost_usd(json.dumps(p_think_n).encode(), p_think_n)
        self.assertGreaterEqual(r_think_n, 19.2)

        # Gemini generationConfig.thinkingConfig.thinkingBudget + candidateCount
        p_gem = {
            "generationConfig": {
                "maxOutputTokens": 500,
                "candidateCount": 4,
                "thinkingConfig": {"thinkingBudget": 10000},
            }
        }
        r_gem = estimate_worst_case_cost_usd(json.dumps(p_gem).encode(), p_gem)
        self.assertGreaterEqual(r_gem, (500 + 10000) * 4 * 60.0 / 1_000_000.0)

        # OpenAI reasoning.max_tokens
        p_reason = {"max_output_tokens": 100, "reasoning": {"max_tokens": 20000}}
        r_reason = estimate_worst_case_cost_usd(json.dumps(p_reason).encode(), p_reason)
        self.assertGreaterEqual(r_reason, 20100 * 60.0 / 1_000_000.0)

        # Gemini thoughtsTokenCount included in reconciled usage cost
        gem_cost = compute_usage_cost_usd(
            {"promptTokenCount": 1000, "candidatesTokenCount": 500, "thoughtsTokenCount": 10000},
            input_usd_per_m=15.0,
            output_usd_per_m=60.0,
        )
        self.assertAlmostEqual(gem_cost, (1000 * 15.0 + 10500 * 60.0) / 1_000_000.0, places=6)

        # 2) Live MeteringProxy blocks hostile under-reservation attempts with 429 max_cost_exceeded before reaching upstream
        upstream_hits = {"count": 0}

        class _NeverHitUpstream(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, fmt, *args):
                return

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                _ = self.rfile.read(length)
                upstream_hits["count"] += 1
                body = b'{"ok":true}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(body)

        upstream = ThreadingHTTPServer(("127.0.0.1", 0), _NeverHitUpstream)
        up_port = upstream.server_address[1]
        up_thread = threading.Thread(target=upstream.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        up_thread.start()

        try:
            for label, payload, max_cost in (
                ("large_max_tokens", {"max_tokens": 200000}, 5.0),
                ("thinking_plus_n", {"max_tokens": 100, "thinking": {"budget_tokens": 32000}, "n": 10}, 5.0),
                ("multi_n_only", {"max_tokens": 1000, "n": 20}, 0.50),
            ):
                breaches: list[str] = []
                with MeteringProxy(
                    upstream_port=up_port,
                    max_inflight=1,
                    max_requests=5,
                    max_cost=max_cost,
                    on_breach=breaches.append,
                ) as proxy:
                    assert proxy.port is not None
                    c = http.client.HTTPConnection("127.0.0.1", proxy.port, timeout=3.0)
                    c.request(
                        "POST",
                        "/v1/responses",
                        body=json.dumps(payload),
                        headers={"Content-Type": "application/json"},
                    )
                    r = c.getresponse()
                    r_body = json.loads(r.read().decode("utf-8"))
                    c.close()
                    self.assertEqual(r.status, 429, msg=label)
                    self.assertEqual(r_body["error"], "max_cost_exceeded", msg=label)
                    self.assertTrue(proxy.breached, msg=label)
                    self.assertEqual(breaches, ["max_cost_exceeded"], msg=label)
            self.assertEqual(upstream_hits["count"], 0, "Hostile over-budget payloads must never reach upstream!")
        finally:
            upstream.shutdown()
            upstream.server_close()
            up_thread.join(timeout=2.0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
