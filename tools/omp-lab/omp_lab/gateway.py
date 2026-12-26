"""Scoped ephemeral auth-gateway + socat UDS<->TCP bridge for sandboxed LLM runs."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import socket
import stat
import subprocess
import time
import urllib.error
import urllib.request

from .paths import LabConfigError, resolve_omp_runtime, resolve_socat

CONTROL_RE = re.compile(r"[\x00-\x1f\x7f]")
GUEST_LOOPBACK_PORT = 18080


def validate_allowed_models(models: list[str]) -> list[str]:
    """Validate scoped client model grants (fail-closed, mirroring omp auth-gateway clients.ts)."""
    if not models:
        raise LabConfigError(
            "LLM mode requires at least one explicit scoped model grant ('provider/model-id' or 'provider/*')"
        )
    validated: list[str] = []
    for raw in models:
        if CONTROL_RE.search(raw):
            raise LabConfigError(f"Invalid model grant: {raw!r}")
        grant = raw.strip()
        if not grant:
            raise LabConfigError(f"Invalid model grant: {raw!r}")
        if "/" not in grant:
            raise LabConfigError(
                f"Scoped model grant must be qualified 'provider/id' or 'provider/*', got: {grant!r}"
            )
        provider, model_id = grant.split("/", 1)
        if (
            not provider
            or not model_id
            or "*" in provider
            or provider.strip() != provider
            or model_id.strip() != model_id
            or ("*" in model_id and model_id != "*")
        ):
            raise LabConfigError(
                f"Invalid scoped model grant {grant!r}; expected 'provider/id' or 'provider/*'"
            )
        if grant not in validated:
            validated.append(grant)
    return validated


def _free_loopback_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def _wait_http_healthz(
    port: int,
    proc: subprocess.Popen[str],
    label: str,
    *,
    path: str = "/healthz",
    timeout_s: float = 12.0,
) -> None:
    url = f"http://127.0.0.1:{port}{path}"
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise LabConfigError(f"{label} exited prematurely with code {proc.returncode}")
        try:
            with urllib.request.urlopen(url, timeout=1.0) as resp:
                if resp.status == 200:
                    return
        except urllib.error.HTTPError as exc:
            exc.close()
        except (OSError, urllib.error.URLError):
            pass
        time.sleep(0.05)
    raise LabConfigError(f"{label} failed to become healthy at {url} within {timeout_s}s")


def _terminate_proc(proc: subprocess.Popen | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    try:
        proc.terminate()
        proc.wait(timeout=3.0)
    except subprocess.TimeoutExpired:
        proc.kill()
        try:
            proc.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            pass
    except OSError:
        pass


def _configured_standing_broker(omp_runtime: Path, env: dict[str, str]) -> bool:
    if env.get("OMP_AUTH_BROKER_URL"):
        return True
    try:
        res = subprocess.run(
            [str(omp_runtime), "auth-broker", "status", "--json"],
            env=env,
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        if res.returncode == 0 and res.stdout.strip():
            data = json.loads(res.stdout)
            return bool(data.get("ok"))
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return False


class GatewayBridge:
    """Host-side scoped auth-gateway + UDS socat bridge, revoked and terminated on exit."""

    def __init__(
        self,
        *,
        run_id: str,
        host_dir: Path,
        bridge_dir: Path,
        allowed_models: list[str],
        isolated_home: Path | None = None,
    ) -> None:
        self.run_id = run_id
        self.host_dir = host_dir
        self.bridge_dir = bridge_dir
        self.allowed_models = validate_allowed_models(allowed_models)
        self.isolated_home = isolated_home

        self.clients_path = self.host_dir / "clients.json"
        self.guest_models_yml = self.host_dir / "guest-models.yml"
        self.socket_path = self.bridge_dir / "gateway.sock"
        self.broker_log_path = self.host_dir / "auth-broker.log"
        self.gateway_log_path = self.host_dir / "auth-gateway.log"
        self.socat_log_path = self.host_dir / "socat-host.log"

        self._client_token: str = ""
        self._broker_proc: subprocess.Popen[str] | None = None
        self._gateway_proc: subprocess.Popen[str] | None = None
        self._socat_proc: subprocess.Popen[str] | None = None
        self._log_files: list = []
        self.gateway_port: int | None = None
        self.ephemeral_broker_started: bool = False

    def start(self) -> None:
        _, omp_runtime = resolve_omp_runtime()
        socat_bin = resolve_socat()

        self.host_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.bridge_dir.mkdir(mode=0o700, parents=True, exist_ok=True)

        base_env = os.environ.copy()
        if self.isolated_home is not None:
            self.isolated_home.mkdir(mode=0o700, parents=True, exist_ok=True)
            base_env["HOME"] = str(self.isolated_home)
            base_env["XDG_CONFIG_HOME"] = str(self.isolated_home / ".config")
            base_env["XDG_DATA_HOME"] = str(self.isolated_home / ".local" / "share")
            base_env["XDG_STATE_HOME"] = str(self.isolated_home / ".local" / "state")
            base_env["XDG_CACHE_HOME"] = str(self.isolated_home / ".cache")
            for key in list(base_env):
                if key.startswith(("OMP_", "PI_", "OPENAI_", "ANTHROPIC_", "GEMINI_", "OPENROUTER_")):
                    base_env.pop(key, None)

        gw_env = base_env.copy()
        try:
            # `omp auth-gateway serve` is itself an auth-broker client.
            # If no standing broker is configured, spin up a per-run ephemeral loopback broker
            # and kill it on exit (zero standing daemons!).
            if self.isolated_home is not None or not _configured_standing_broker(omp_runtime, base_env):
                broker_port = _free_loopback_port()
                broker_log = open(self.broker_log_path, "w", encoding="utf-8")
                self._log_files.append(broker_log)
                self._broker_proc = subprocess.Popen(
                    [str(omp_runtime), "auth-broker", "serve", f"--bind=127.0.0.1:{broker_port}"],
                    env=base_env,
                    stdout=broker_log,
                    stderr=subprocess.STDOUT,
                    text=True,
                )
                self.ephemeral_broker_started = True
                _wait_http_healthz(
                    broker_port,
                    self._broker_proc,
                    "omp auth-broker",
                    path="/v1/healthz",
                    timeout_s=15.0,
                )
                home_root = self.isolated_home if self.isolated_home is not None else Path.home()
                tok_file = home_root / ".omp" / "auth-broker.token"
                deadline = time.monotonic() + 5.0
                while time.monotonic() < deadline and not tok_file.is_file():
                    time.sleep(0.05)
                if not tok_file.is_file():
                    raise LabConfigError("Ephemeral auth-broker started but token file was not created")
                broker_token = tok_file.read_text(encoding="utf-8").strip()
                if not broker_token:
                    raise LabConfigError("Auth-broker token file is empty")
                gw_env["OMP_AUTH_BROKER_URL"] = f"http://127.0.0.1:{broker_port}"
                gw_env["OMP_AUTH_BROKER_TOKEN"] = broker_token

            # Generate fresh per-run scoped client bearer token (revoked on exit).
            self._client_token = secrets.token_hex(32)
            token_sha256 = hashlib.sha256(self._client_token.encode("utf-8")).hexdigest()
            clients_payload = {
                f"lab-{self.run_id}": {
                    "tokenSha256": token_sha256,
                    "models": self.allowed_models,
                }
            }
            fd = os.open(self.clients_path, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(clients_payload, fh, indent=2)
                fh.write("\n")

            self.gateway_port = _free_loopback_port()
            gw_log = open(self.gateway_log_path, "w", encoding="utf-8")
            self._log_files.append(gw_log)
            self._gateway_proc = subprocess.Popen(
                [
                    str(omp_runtime),
                    "auth-gateway",
                    "serve",
                    f"--bind=127.0.0.1:{self.gateway_port}",
                    f"--clients={self.clients_path}",
                ],
                env=gw_env,
                stdout=gw_log,
                stderr=subprocess.STDOUT,
                text=True,
            )
            _wait_http_healthz(self.gateway_port, self._gateway_proc, "omp auth-gateway", timeout_s=15.0)

            # Bridge host loopback auth-gateway -> per-run Unix domain socket.
            if self.socket_path.exists():
                self.socket_path.unlink()
            socat_log = open(self.socat_log_path, "w", encoding="utf-8")
            self._log_files.append(socat_log)
            self._socat_proc = subprocess.Popen(
                [
                    str(socat_bin),
                    f"UNIX-LISTEN:{self.socket_path},fork,mode=0600",
                    f"TCP:127.0.0.1:{self.gateway_port}",
                ],
                stdout=socat_log,
                stderr=subprocess.STDOUT,
                text=True,
            )
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline:
                if self._socat_proc.poll() is not None:
                    raise LabConfigError(f"Host socat bridge exited prematurely ({self._socat_proc.returncode})")
                try:
                    if stat.S_ISSOCK(self.socket_path.lstat().st_mode):
                        break
                except FileNotFoundError:
                    pass
                time.sleep(0.05)
            else:
                raise LabConfigError(f"Host socat UDS did not appear at {self.socket_path}")

            self._write_guest_models_yml()
        except Exception:
            self.close()
            raise

    def _write_guest_models_yml(self) -> None:
        providers = sorted({grant.split("/", 1)[0] for grant in self.allowed_models})
        lines = ["providers:"]
        for prov in providers:
            lines.append(f"  {prov}:")
            lines.append("    transport: pi-native")
            lines.append(f"    baseUrl: http://127.0.0.1:{GUEST_LOOPBACK_PORT}")
            lines.append(f'    apiKey: "{self._client_token}"')
        fd = os.open(self.guest_models_yml, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")

    def close(self) -> None:
        # Revoke client token file immediately, then tear down bridge, gateway, and ephemeral broker.
        try:
            if self.clients_path.exists():
                self.clients_path.write_text("{}\n", encoding="utf-8")
                self.clients_path.unlink(missing_ok=True)
        except OSError:
            pass
        self._client_token = ""

        _terminate_proc(self._socat_proc)
        self._socat_proc = None
        _terminate_proc(self._gateway_proc)
        self._gateway_proc = None
        _terminate_proc(self._broker_proc)
        self._broker_proc = None

        for fh in self._log_files:
            try:
                fh.close()
            except OSError:
                pass
        self._log_files.clear()

        for p in (self.socket_path, self.guest_models_yml):
            try:
                p.unlink(missing_ok=True)
            except OSError:
                pass

    def __enter__(self) -> GatewayBridge:
        self.start()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()
