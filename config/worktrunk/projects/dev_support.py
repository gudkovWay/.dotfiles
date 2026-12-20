"""Shared readiness/preparation boundary for dev and headless UI sessions.

Project-specific topology (apps, ports, profiles, auth selectors) is loaded from
`${XDG_CONFIG_HOME:-~/.config}/worktrunk/projects.local.json` (or
`WORKTRUNK_PROJECTS_CONFIG`). See `dotfiles-private.example/`.
"""
from __future__ import annotations

from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import re
import socket
import stat
import subprocess
import time
import urllib.error
import urllib.request
from resource_policy import Busy


class ReadinessFailure(subprocess.CalledProcessError):
    def __init__(self, reason_code, detail, *, returncode=1, **details):
        super().__init__(returncode, "readiness preflight")
        self.reason_code = reason_code
        self.detail = detail
        self.details = details

    def __str__(self):
        return f"{self.reason_code}: {self.detail}"


def projects_config_path() -> Path:
    override = os.environ.get("WORKTRUNK_PROJECTS_CONFIG")
    if override:
        return Path(override).expanduser()
    xdg = os.environ.get("XDG_CONFIG_HOME")
    base = Path(xdg) if xdg else Path.home() / ".config"
    return base / "worktrunk" / "projects.local.json"


def load_projects_config() -> dict:
    path = projects_config_path()
    if not path.is_file():
        raise RuntimeError(
            f"missing project profile config {path}; "
            "copy dotfiles-private.example/config/worktrunk/projects.local.json.example"
        )
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or not isinstance(data.get("repos"), dict):
        raise RuntimeError(f"invalid projects config structure: {path}")
    return data


def detect_repo_entry(remote_url: str | None = None) -> tuple[str, dict]:
    if remote_url is None:
        remote_url = subprocess.check_output(
            ["git", "remote", "get-url", "origin"], text=True
        ).strip()
    norm = remote_url.removesuffix("/").removesuffix(".git")
    cfg = load_projects_config()
    for repo_id, entry in cfg["repos"].items():
        suffix = str(entry.get("remote_suffix") or "").removesuffix("/").removesuffix(".git")
        if suffix and norm.endswith(suffix):
            return repo_id, entry
    raise RuntimeError(f"repository remote is not registered in {projects_config_path()}")


def app_entry(app: str, repo_entry: dict | None = None) -> dict:
    if repo_entry is None:
        _, repo_entry = detect_repo_entry()
    apps = repo_entry.get("apps") or {}
    if app not in apps:
        raise RuntimeError(f"no reviewed dev profile for application: {app}")
    return apps[app]


def profile_for(app: str, repo_entry: dict | None = None) -> str:
    return str(app_entry(app, repo_entry)["profile"])


def entry_url(app: str, port: int, repo_entry: dict | None = None) -> str:
    origin = f"http://localhost:{port}"
    return origin + str(app_entry(app, repo_entry).get("entry_path") or "/")


def warm_guard_memory(repo_entry: dict | None = None) -> tuple[str, ...]:
    if repo_entry is None:
        _, repo_entry = detect_repo_entry()
    raw = repo_entry.get("warm_guard_memory")
    if isinstance(raw, list) and raw:
        return tuple(str(x) for x in raw)
    return ("--need", "3G", "--elastic", "--ceiling", "8G")


def _http_response(url, method="GET", headers=None, timeout=1):
    request = urllib.request.Request(url, method=method, headers=headers or {})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(request, timeout=timeout) as response:
            return (
                response.status,
                {key.lower(): value for key, value in response.headers.items()},
                response.read(65536),
            )
    except urllib.error.HTTPError as error:
        return (
            error.code,
            {key.lower(): value for key, value in error.headers.items()},
            error.read(65536),
        )


def http_json(url, method="GET", headers=None, timeout=1):
    status, response_headers, body = _http_response(url, method, headers, timeout)
    try:
        payload = json.loads(body.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        payload = {}
    return status, response_headers, payload


def cdp_preflight(cdp_url):
    version_url = cdp_url.rstrip("/") + "/json/version"
    try:
        status, _, payload = http_json(version_url, timeout=2)
    except (OSError, urllib.error.URLError, ValueError) as error:
        raise ReadinessFailure(
            "cdp_not_ready", "CDP version request failed", error=type(error).__name__
        ) from None
    websocket = payload.get("webSocketDebuggerUrl")
    if status != 200 or not isinstance(websocket, str) or not websocket:
        raise ReadinessFailure(
            "cdp_not_ready", "CDP version response is incomplete", status=status, url=version_url
        )
    return {
        "url": version_url,
        "status": status,
        "web_socket_url": websocket,
        "browser": payload.get("Browser"),
    }


def validate_target_contract(target_route, target_selector):
    if not isinstance(target_route, str) or not target_route.startswith("/") or not target_route:
        raise ReadinessFailure("target_not_ready", "target route must be an absolute local path")
    if not isinstance(target_selector, str) or not target_selector.strip():
        raise ReadinessFailure("target_not_ready", "target selector is required")
    return {"route": target_route, "selector": target_selector}


ENVIRONMENT = Path(__file__).resolve().parent / "project-environment"


def resource_snapshot():
    relative = Path("/proc/self/cgroup").read_text().strip().split("::", 1)[1]
    directory = Path("/sys/fs/cgroup") / relative.lstrip("/")
    names = (
        "pids.current",
        "pids.max",
        "pids.peak",
        "pids.events",
        "memory.current",
        "memory.peak",
        "memory.events",
        "memory.max",
        "memory.high",
        "memory.swap.max",
        "cpu.max",
    )
    return {
        name: (directory / name).read_text().strip()
        for name in names
        if (directory / name).is_file()
    }


def port_available(port):
    with socket.socket() as sock:
        try:
            sock.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


def dev_command(app, port, repo_entry):
    command = ["npm", "run", "dev", "-w", app, "--", "--host", "127.0.0.1", "--port", str(port)]
    if repo_entry.get("strict_ports"):
        allowed = tuple(int(p) for p in repo_entry.get("ports") or (3000, 3001, 3002))
        if port not in allowed:
            raise RuntimeError(f"localhost requires one of ports {allowed}")
        command += ["--strictPort", "--no-takeover"]
    return command


@contextmanager
def localhost_port(repo_id, preferred, repo_entry, *, runtime=None):
    allowed = tuple(int(p) for p in repo_entry.get("ports") or ())
    if not repo_entry.get("strict_ports") or not allowed:
        if not port_available(preferred):
            with socket.socket() as sock:
                sock.bind(("127.0.0.1", 0))
                preferred = sock.getsockname()[1]
        yield preferred
        return
    if preferred not in allowed:
        raise RuntimeError(f"localhost requires one of ports {allowed}")
    directory = (
        Path(runtime) if runtime is not None else Path("/run/user") / str(os.getuid())
    ) / f"wt-{repo_id}-localhost"
    directory.mkdir(mode=0o700, exist_ok=True)
    metadata = directory.lstat()
    if (
        not stat.S_ISDIR(metadata.st_mode)
        or metadata.st_uid != os.getuid()
        or stat.S_IMODE(metadata.st_mode) != 0o700
    ):
        raise RuntimeError("localhost lease directory must be owned and mode 0700")
    ports = (preferred, *(port for port in allowed if port != preferred))
    for port in ports:
        fd = os.open(
            directory / f"{port}.lock",
            os.O_CREAT | os.O_RDWR | os.O_CLOEXEC | os.O_NOFOLLOW,
            0o600,
        )
        try:
            metadata = os.fstat(fd)
            if (
                not stat.S_ISREG(metadata.st_mode)
                or metadata.st_uid != os.getuid()
                or stat.S_IMODE(metadata.st_mode) != 0o600
            ):
                raise RuntimeError("localhost lease file must be owned and mode 0600")
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                continue
            if not port_available(port):
                continue
            yield port
            return
        finally:
            os.close(fd)
    raise Busy(f"localhost ports {allowed} are occupied; no server started")


def status(profile):
    return json.loads(subprocess.check_output([str(ENVIRONMENT), "--profile", profile], text=True))


def ensure_environment(profile, prepare=True):
    current = status(profile)
    if not prepare or (current["dependencies"] == "ready" and current["generated"] == "ready"):
        return current
    subprocess.run([str(ENVIRONMENT), "--profile", profile, "--install", "--prepare"], check=True)
    current = status(profile)
    if current["dependencies"] != "ready" or current["generated"] != "ready":
        raise RuntimeError("environment not ready after preparation: " + json.dumps(current))
    return current


def dev_environment(environment, repo_entry):
    result = dict(environment)
    for key, val in (repo_entry.get("env_defaults") or {}).items():
        result.setdefault(str(key), str(val))
    return result


def owned_listener(port, leader):
    output = subprocess.check_output(["ss", "-H", "-lptn", f"sport = :{port}"], text=True)
    if not output.strip():
        return False
    expected = Path("/proc/self/cgroup").read_text()
    for row in output.splitlines():
        if f"127.0.0.1:{port}" not in row:
            raise RuntimeError("listener is not restricted to the selected loopback origin")
        pids = re.findall(r"pid=(\d+)", row)
        if not pids:
            raise RuntimeError("cannot prove listener ownership")
        for value in pids:
            pid = int(value)
            if Path(f"/proc/{pid}/cgroup").read_text() != expected:
                raise RuntimeError("port belongs to a foreign cgroup")
            seen = set()
            while pid != leader and pid > 1 and pid not in seen:
                seen.add(pid)
                pid = int(Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[1])
            if pid != leader:
                raise RuntimeError("port is not owned by the launched server tree")
    return True


def loopback_response(url):
    return urllib.request.build_opener(urllib.request.ProxyHandler({})).open(url, timeout=1)


def wait_ready(process, port, deadline, root, app, mode, *, repo_entry=None):
    url = entry_url(app, port, repo_entry)
    readiness_deadline = time.monotonic() + 60
    if deadline is not None:
        readiness_deadline = min(deadline, readiness_deadline)
    while time.monotonic() < readiness_deadline:
        code = process.poll()
        if code is not None:
            raise ReadinessFailure(
                "server_not_ready", "owned dev server exited before readiness", returncode=code or 1
            )
        try:
            listener_ready = owned_listener(port, process.pid)
        except (OSError, RuntimeError) as error:
            raise ReadinessFailure("server_not_ready", str(error)) from None
        if listener_ready:
            try:
                with loopback_response(url) as response:
                    if response.status != 200:
                        time.sleep(0.2)
                        continue
                owned_listener(port, process.pid)
                remaining = max(0, deadline - time.monotonic()) if deadline is not None else None
                record = {
                    "event": "ready",
                    "url": url,
                    "root": str(root),
                    "app": app,
                    "branch": subprocess.check_output(
                        ["git", "-C", str(root), "branch", "--show-current"], text=True
                    ).strip(),
                    "head": subprocess.check_output(
                        ["git", "-C", str(root), "rev-parse", "HEAD"], text=True
                    ).strip(),
                    "server_pid": process.pid,
                    "cgroup": Path("/proc/self/cgroup").read_text().strip(),
                    "mode": mode,
                    "remaining_seconds": round(remaining, 2) if remaining is not None else None,
                    "expires_at": time.time() + remaining if remaining is not None else None,
                    "backend": {"state": "not-checked", "reason": "backend readiness is disabled"},
                }
                print(json.dumps(record), flush=True)
                return record
            except ReadinessFailure:
                raise
            except (OSError, subprocess.SubprocessError) as error:
                if process.poll() is not None:
                    raise ReadinessFailure("server_not_ready", str(error)) from None
        time.sleep(0.2)
    raise ReadinessFailure(
        "server_not_ready", "owned server readiness deadline exceeded; no automatic retry"
    )


def wait_finite(process, deadline):
    if deadline is None:
        code = process.wait()
        print(
            json.dumps({"event": "stopping", "reason": "server-exited", "exit_code": code}),
            flush=True,
        )
        return code
    remaining = max(0, deadline - time.monotonic())
    if remaining > 60:
        try:
            code = process.wait(timeout=remaining - 60)
            print(
                json.dumps({"event": "stopping", "reason": "server-exited", "exit_code": code}),
                flush=True,
            )
            return code
        except subprocess.TimeoutExpired:
            print(json.dumps({"event": "preview-expiring", "remaining_seconds": 60}), flush=True)
    try:
        code = process.wait(timeout=max(0, deadline - time.monotonic()))
        print(
            json.dumps({"event": "stopping", "reason": "server-exited", "exit_code": code}),
            flush=True,
        )
        return code
    except subprocess.TimeoutExpired:
        print(json.dumps({"event": "stopping", "reason": "finite-session-complete"}), flush=True)
        return 0
