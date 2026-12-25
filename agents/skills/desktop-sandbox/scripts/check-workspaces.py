#!/usr/bin/env python3
"""Finite owned Hyprland/kitty scenario for personal workspace routing.

Run under guarded-run; creates a private bus after remapping HOME/XDG.
"""
import argparse
import hashlib
import json
import os
import re
import socket
import struct
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from typing import Any

WL_PROTO_CODE = "DSB-WL-PROTO"
DEFAULT_MIN_WL_COMPOSITOR_VERSION = 6
EXIT_WL_PROTO_MISMATCH = 2
_WAYLAND_INFO_RE = re.compile(r"interface:\s*'([^']+)',\s*version:\s*(\d+)")


def probe_wayland_globals(socket_path: Path, *, timeout: float = 2.0) -> dict[str, int]:
    """Read-only Wayland wire-protocol probe returning advertised {interface: max_version}."""
    globals_map: dict[str, int] = {}
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(timeout)
        sock.connect(str(socket_path))
        # wl_display(1)::get_registry(opcode=1, new_id=2) + wl_display(1)::sync(opcode=0, new_id=3)
        sock.sendall(
            struct.pack("=III", 1, (12 << 16) | 1, 2)
            + struct.pack("=III", 1, (12 << 16) | 0, 3)
        )
        buf = bytearray()
        deadline = time.monotonic() + timeout
        while True:
            while len(buf) >= 8:
                obj_id, size_op = struct.unpack_from("=II", buf, 0)
                size = size_op >> 16
                opcode = size_op & 0xFFFF
                if size < 8 or size % 4 != 0:
                    raise ValueError(f"malformed Wayland message header (size={size})")
                if len(buf) < size:
                    break
                payload = bytes(buf[8:size])
                del buf[:size]
                if obj_id == 2 and opcode == 0:  # wl_registry::global(name, interface, version)
                    if len(payload) < 12:
                        raise ValueError("truncated wl_registry.global event")
                    _name, str_len = struct.unpack_from("=II", payload, 0)
                    padded = (str_len + 3) & ~3
                    if 8 + padded + 4 > len(payload):
                        raise ValueError("truncated wl_registry.global string/version")
                    raw_iface = payload[8 : 8 + max(0, str_len - 1)]
                    iface = raw_iface.decode("utf-8", errors="replace")
                    version = struct.unpack_from("=I", payload, 8 + padded)[0]
                    globals_map[iface] = max(globals_map.get(iface, 0), version)
                elif obj_id == 3 and opcode == 0:  # wl_callback::done
                    return globals_map
                elif obj_id == 1 and opcode == 0:  # wl_display::error
                    err_code = struct.unpack_from("=I", payload, 4)[0] if len(payload) >= 8 else 0
                    raise RuntimeError(f"wl_display error (code={err_code})")
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError(f"Wayland registry probe timed out on {socket_path}")
            sock.settimeout(remaining)
            chunk = sock.recv(4096)
            if not chunk:
                raise EOFError(f"Wayland socket closed before wl_callback.done: {socket_path}")
            buf.extend(chunk)


def parse_wayland_info_globals(text: str) -> dict[str, int]:
    """Parse `wayland-info` / `weston-info` text output into {interface: max_version}."""
    globals_map: dict[str, int] = {}
    for match in _WAYLAND_INFO_RE.finditer(text):
        iface = match.group(1)
        version = int(match.group(2))
        globals_map[iface] = max(globals_map.get(iface, 0), version)
    return globals_map


def evaluate_wl_compositor_preflight(
    globals_map: dict[str, int] | None,
    *,
    required_version: int = DEFAULT_MIN_WL_COMPOSITOR_VERSION,
    socket_path: str | None = None,
    probe_error: str | None = None,
    headless: bool = False,
) -> dict[str, Any]:
    """Evaluate wl_compositor compatibility for nested Hyprland/Aquamarine."""
    sock_label = socket_path or "<unknown>"
    mode_note = " (headless Gamescope parent)" if headless else ""
    if probe_error is not None:
        return {
            "ok": False,
            "interface": "wl_compositor",
            "required_version": required_version,
            "server_version": None,
            "socket": socket_path,
            "headless": headless,
            "finding": {
                "code": WL_PROTO_CODE,
                "severity": "error",
                "evidence": f"Wayland protocol probe failed on {sock_label}{mode_note}: {probe_error}",
                "fix_hint": (
                    "Verify WAYLAND_DISPLAY points to an active Wayland socket inside XDG_RUNTIME_DIR "
                    "before launching nested Hyprland/Aquamarine."
                ),
            },
        }
    advertised = globals_map or {}
    server_version = advertised.get("wl_compositor")
    if server_version is None:
        return {
            "ok": False,
            "interface": "wl_compositor",
            "required_version": required_version,
            "server_version": None,
            "socket": socket_path,
            "headless": headless,
            "finding": {
                "code": WL_PROTO_CODE,
                "severity": "error",
                "evidence": (
                    f"Parent Wayland server on {sock_label}{mode_note} did not advertise "
                    f"wl_compositor (required >= v{required_version} for nested Hyprland/Aquamarine)"
                ),
                "fix_hint": (
                    f"Use a parent Wayland compositor advertising wl_compositor >= v{required_version} "
                    "before launching nested Hyprland/Aquamarine."
                ),
            },
        }
    if server_version < required_version:
        return {
            "ok": False,
            "interface": "wl_compositor",
            "required_version": required_version,
            "server_version": server_version,
            "socket": socket_path,
            "headless": headless,
            "finding": {
                "code": WL_PROTO_CODE,
                "severity": "error",
                "evidence": (
                    f"Parent Wayland server on {sock_label}{mode_note} advertises "
                    f"wl_compositor v{server_version}, below required v{required_version} "
                    "for nested Hyprland/Aquamarine"
                ),
                "fix_hint": (
                    f"Run against a parent Wayland compositor advertising wl_compositor >= v{required_version} "
                    f"(upgrade Gamescope/wlroots beyond v{server_version} or select an alternate headless backend) "
                    "instead of launching nested Hyprland/Aquamarine under this server."
                ),
            },
        }
    return {
        "ok": True,
        "interface": "wl_compositor",
        "required_version": required_version,
        "server_version": server_version,
        "socket": socket_path,
        "headless": headless,
        "finding": None,
    }


def resolve_wayland_socket(explicit_socket: str | None = None, env: dict[str, str] | None = None) -> Path:
    if explicit_socket:
        return Path(explicit_socket)
    source_env = os.environ if env is None else env
    display = source_env.get("WAYLAND_DISPLAY", "").strip()
    if not display:
        raise FileNotFoundError("WAYLAND_DISPLAY is unset")
    if os.path.isabs(display):
        return Path(display)
    runtime_dir = source_env.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    return Path(runtime_dir) / display


def run_wayland_preflight(
    socket_path: str | Path | None = None,
    *,
    required_version: int = DEFAULT_MIN_WL_COMPOSITOR_VERSION,
    headless: bool = False,
    timeout: float = 2.0,
) -> dict[str, Any]:
    try:
        resolved = resolve_wayland_socket(str(socket_path) if socket_path else None)
    except FileNotFoundError as exc:
        return evaluate_wl_compositor_preflight(
            None,
            required_version=required_version,
            socket_path=None,
            probe_error=str(exc),
            headless=headless,
        )
    try:
        globals_map = probe_wayland_globals(resolved, timeout=timeout)
    except (OSError, TimeoutError, EOFError, ValueError, RuntimeError) as exc:
        return evaluate_wl_compositor_preflight(
            None,
            required_version=required_version,
            socket_path=str(resolved),
            probe_error=str(exc),
            headless=headless,
        )
    return evaluate_wl_compositor_preflight(
        globals_map,
        required_version=required_version,
        socket_path=str(resolved),
        headless=headless,
    )


def run(command, **kwargs):
    return subprocess.run(command, check=True, capture_output=True, text=True, timeout=5, **kwargs).stdout


def await_value(probe, predicate, label):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        value = probe()
        if predicate(value):
            return value
        time.sleep(0.1)
    raise RuntimeError('not ready: ' + label)


def inner(args):
    root, source = Path(args.output), Path(args.source)
    signature = os.environ['HYPRLAND_INSTANCE_SIGNATURE']
    parent_signature = os.environ.get('OMP_WORKSPACE_CHECK_PARENT')
    if signature == parent_signature or (not parent_signature and os.environ.get('OMP_WORKSPACE_HEADLESS') != '1'):
        raise RuntimeError('refusing the parent/live compositor')
    instance = next(item for item in json.loads(run(['hyprctl', '-j', 'instances'])) if item.get('instance') == signature)
    pid = int(instance['pid'])
    commandline = Path(f'/proc/{pid}/cmdline').read_bytes().split(b'\0')
    status = Path(f'/proc/{pid}/status').read_text().splitlines()
    parent = next(line.split()[1] for line in status if line.startswith('PPid:'))
    if str(root / 'hyprland.lua').encode() not in commandline or int(parent) != os.getppid():
        raise RuntimeError('selected compositor is not the wrapper-owned test process')
    compositor = ['hyprctl', '-i', signature]
    records = {'source': str(source), 'source_sha256': {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in source.iterdir() if p.is_file()}, 'signature': signature, 'scenarios': [], 'capture': 'unverified'}
    children = []
    logs = []
    guard = None
    before = json.loads(run(compositor + ['-j', 'activeworkspace']))
    before_active = run(compositor + ['-j', 'activewindow'])

    def clients():
        return json.loads(run(compositor + ['-j', 'clients']))

    def start(owner, name, agent='Main'):
        sock = Path(os.environ['VD_ROOT']) / (name + '.sock')
        log = (root / (name + '.log')).open('w')
        logs.append(log)
        child = subprocess.Popen([
            sys.executable, str(source / 'agent-app'), '--session', owner, '--agent', agent, '--',
            'kitty', '--config', 'NONE', '--session', 'none', '--single-instance=no',
            '--class', 'agent-test', '--title', name, '--listen-on', 'unix:' + str(sock),
            '-o', 'allow_remote_control=socket-only', '-o', 'confirm_os_window_close=0',
            '-e', 'sh', '-c', 'printf "ready\\n"; while IFS= read -r line; do printf "received: %s\\n" "$line"; done'
        ], stdout=log, stderr=log)
        children.append(child)
        key = hashlib.sha256((owner + '\0' + agent).encode()).hexdigest()[:24]
        expected = 'special:omp-' + key
        item = await_value(lambda: next((c for c in clients() if c.get('pid') == child.pid), None),
                           lambda c: c and c.get('workspace', {}).get('name') == expected, name + ' personal placement')
        assert child.poll() is None, name + ' exited unexpectedly'
        assert Path(f'/proc/{child.pid}/cgroup').read_text() == Path('/proc/self/cgroup').read_text(), 'launcher escaped resource scope'
        assert json.loads(run(compositor + ['-j', 'activeworkspace']))['id'] == before['id'], 'workspace followed window'
        assert run(compositor + ['-j', 'activewindow']) == before_active, 'focus changed on hidden open'
        events = (root / 'focus-events.txt').read_text() if (root / 'focus-events.txt').exists() else ''
        assert f'active:{child.pid}\n' not in events, 'hidden window transiently took focus'
        await_value(sock.exists, bool, name + ' owned kitty socket')
        return child, item, sock, expected

    try:
        a, ca, sa, wa = start('check-session-a', 'owner-a')
        b, cb, sb, wb = start('check-session-b', 'owner-b')
        a2, ca2, sa2, wa2 = start('check-session-a', 'owner-a-repeat')
        c, cc, sc, wc = start('check-session-a', 'other-agent', 'check-reviewer')
        assert wa != wb and wa == wa2 and wc not in (wa, wb)
        records['scenarios'].append('distinct sessions/agents separate; repeated identity reuses workspace; focus and cgroup unchanged')
        for sock, text in [(sa, 'input-for-a'), (sb, 'input-for-b')]:
            run(['kitten', '@', '--to', 'unix:' + str(sock), 'send-text', text + '\n'])
            await_value(lambda: run(['kitten', '@', '--to', 'unix:' + str(sock), 'get-text']),
                        lambda value: text in value and 'received: ' + text in value, 'targeted terminal input')
        a_text = run(['kitten', '@', '--to', 'unix:' + str(sa), 'get-text'])
        b_text = run(['kitten', '@', '--to', 'unix:' + str(sb), 'get-text'])
        assert 'input-for-b' not in a_text and 'input-for-a' not in b_text
        records['scenarios'].append('targeted input reaches only its owned terminal')
        guard_log = (root / 'guard.log').open('w')
        logs.append(guard_log)
        # The guard must upgrade the legacy fallback, using address rather than focus.
        run(compositor + ['dispatch', 'hl.dsp.window.move({ window = "address:%s", workspace = "special:agent-tests", follow = false })' % cb['address']])
        guard = subprocess.Popen([sys.executable, str(source / 'hypr-agent-guard')], stdout=guard_log, stderr=guard_log)
        await_value(lambda: next((c for c in clients() if c.get('pid') == b.pid), None),
                    lambda c: c and c.get('workspace', {}).get('name') == wb, 'exact-address fallback')
        assert run(compositor + ['-j', 'activewindow']) == before_active, 'guard changed focus'
        records['scenarios'].append('fallback moves only addressed legacy client without taking focus')
        for child in (a, a2):
            child.terminate()
            child.wait(timeout=5)
        assert b.poll() is None
        assert 'received: input-for-b' in run(['kitten', '@', '--to', 'unix:' + str(sb), 'get-text'])
        records['scenarios'].append('terminating owner A preserves owner B and its terminal state')
        # Showing the test workspace is allowed only inside this owned compositor.
        run(compositor + ['dispatch', 'hl.dsp.workspace.toggle_special("%s")' % wb.removeprefix('special:')])
        monitors = json.loads(run(compositor + ['-j', 'monitors']))
        output = next(m for m in monitors if m.get('width', 0) > 0 and m.get('height', 0) > 0)
        records['output'] = {k: output.get(k) for k in ('name', 'width', 'height', 'scale')}
        records['fallback'] = {
            'headless_parent': os.environ.get('OMP_WORKSPACE_HEADLESS') == '1',
            'parent_display_removed': os.environ.get('OMP_WORKSPACE_HEADLESS') == '1',
            'private_runtime': os.environ['XDG_RUNTIME_DIR'],
        }
        capture = subprocess.run(['grim', '-o', output['name'], str(root / 'workspace.png')],
                                 capture_output=True, text=True, timeout=8)
        records['capture'] = {'exit': capture.returncode, 'stderr': capture.stderr}
        if capture.returncode:
            raise RuntimeError('owned capture failed: ' + capture.stderr)
        records['scenarios'].append('captured visible test workspace inside hidden owned compositor')
        before_bytes = (root / 'workspace.png').read_bytes()
        assert struct.unpack('>II', before_bytes[16:24]) == (output['width'], output['height'])
        marker = 'fresh-frame-after-targeted-input'
        run(['kitten', '@', '--to', 'unix:' + str(sb), 'send-text', marker + '\n'])
        await_value(lambda: run(['kitten', '@', '--to', 'unix:' + str(sb), 'get-text']),
                    lambda value: 'received: ' + marker in value, 'state change before fresh capture')
        def fresh_capture():
            run(['grim', '-o', output['name'], str(root / 'workspace-after.png')])
            data = (root / 'workspace-after.png').read_bytes()
            assert struct.unpack('>II', data[16:24]) == (output['width'], output['height'])
            return data
        after_bytes = await_value(fresh_capture, lambda data: data != before_bytes, 'fresh frame after input')
        records['frames'] = {
            'before': hashlib.sha256(before_bytes).hexdigest(),
            'after': hashlib.sha256(after_bytes).hexdigest(),
            'dimensions': [output['width'], output['height']],
        }
        records['scenarios'].append('targeted input changes terminal content and the captured frame at verified dimensions')
        records['status'] = 'verified'
        return 0
    except (OSError, subprocess.SubprocessError, RuntimeError, AssertionError, StopIteration) as error:
        records['status'] = 'blocked' if isinstance(error, subprocess.TimeoutExpired) else 'failed'
        records['error'] = str(error)
        print(str(error), file=sys.stderr)
        return 1
    finally:
        if guard is not None:
            guard.terminate()
            guard.wait(timeout=5)
        for child in children:
            if child.poll() is None:
                child.terminate()
                child.wait(timeout=5)
        for log in logs:
            log.close()
        records['teardown'] = 'owned child processes exited'
        (root / 'result.json').write_text(json.dumps(records, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps(records, ensure_ascii=False))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', help='directory containing agent-app, hypr-agent-guard, and lua config modules')
    parser.add_argument('--output', help='new output directory for sandbox config, logs, and result.json')
    parser.add_argument('--inner', action='store_true')
    parser.add_argument('--prepare-only', action='store_true', help='write/verify the minimal config without starting a compositor')
    parser.add_argument('--headless', action='store_true', help='use an independent headless Gamescope parent, never the live display')
    parser.add_argument('--probe-wayland', action='store_true', help='read-only wl_compositor protocol-version preflight probe (no compositor launched)')
    parser.add_argument('--wayland-socket', help='explicit Wayland socket path for --probe-wayland (defaults to $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY)')
    parser.add_argument('--min-wl-compositor-version', type=int, default=int(os.environ.get('VD_MIN_WL_COMPOSITOR_VERSION', str(DEFAULT_MIN_WL_COMPOSITOR_VERSION))), help='minimum wl_compositor version required for nested Hyprland/Aquamarine (default: 6)')
    parser.add_argument('--json', action='store_true', help='emit structured JSON output for --probe-wayland')
    args = parser.parse_args()
    if args.probe_wayland:
        report = run_wayland_preflight(
            args.wayland_socket,
            required_version=args.min_wl_compositor_version,
            headless=args.headless,
        )
        if args.json:
            print(json.dumps(report, ensure_ascii=False, indent=2))
        elif report['ok']:
            print(
                f"wl_compositor preflight ok: server v{report['server_version']} >= required v{report['required_version']} ({report['socket']})"
            )
        else:
            finding = report['finding']
            print(f"[{finding['code']}] {finding['evidence']}", file=sys.stderr)
            print(f"fix_hint: {finding['fix_hint']}", file=sys.stderr)
        return 0 if report['ok'] else EXIT_WL_PROTO_MISMATCH
    if not args.source or not args.output:
        parser.error('--source and --output are required unless --probe-wayland is set')
    if args.inner:
        return inner(args)
    source, root = Path(args.source).resolve(), Path(args.output).resolve()
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
    home = root / 'home'
    home.mkdir(mode=0o700)
    config = root / 'hyprland.lua'
    config.write_text('''hl.monitor({ output = "", mode = "1280x800@60", position = "0x0", scale = 1 })
hl.config({ animations = { enabled = false }, input = { follow_mouse = 0 }, misc = { disable_autoreload = true, disable_hyprland_logo = true, disable_splash_rendering = true } })
package.preload["config.agent_workspace"] = function() return dofile(%s) end
local silent = dofile(%s)
silent.window_rule({ match = { class = { "agent-test", "aquamarine" } }, workspace = "special:agent-tests" })
hl.on("window.active", function(w)
    local file = assert(io.open(%s, "a"))
    file:write("active:", tostring(w and w.pid or 0), "\\n")
    file:close()
end)
''' % (json.dumps(str(source / 'agent_workspace.lua')), json.dumps(str(source / 'silent.lua')), json.dumps(str(root / 'focus-events.txt'))))
    env = dict(os.environ, HOME=str(home), VD_HYPR_CFG=str(config), KITTY_CONFIG_DIRECTORY=str(home / 'kitty'),
               OMP_WORKSPACE_CHECK_PARENT=os.environ.get('HYPRLAND_INSTANCE_SIGNATURE', ''),
               VD_WL_PREFLIGHT_OUT=str(root / 'wl-preflight.json'),
               VD_WL_HEADLESS='1' if args.headless else '0')
    for variable, directory in [('XDG_CONFIG_HOME', 'config'), ('XDG_DATA_HOME', 'data'),
                                ('XDG_STATE_HOME', 'state'), ('XDG_CACHE_HOME', 'cache')]:
        target = root / directory
        target.mkdir(mode=0o700)
        env[variable] = str(target)
    if args.headless:
        # Wayland/Hyprland IPC must fit Linux's 108-byte sockaddr_un.
        runtime = Path(tempfile.mkdtemp(prefix='ow-'))
        env['XDG_RUNTIME_DIR'] = str(runtime)
        (root / 'runtime-path.txt').write_text(str(runtime)+'\n')
        env['OMP_WORKSPACE_HEADLESS'] = '1'
        for variable in ('WAYLAND_DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DBUS_SESSION_BUS_ADDRESS',
                         'DBUS_STARTER_ADDRESS', 'DBUS_STARTER_BUS_TYPE'):
            env.pop(variable, None)
    bus_config = root / 'bus.conf'
    bus_config.write_text('''<busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen><auth>EXTERNAL</auth>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
''')
    env.pop('DISPLAY', None)
    env.pop('XAUTHORITY', None)
    verified = subprocess.run(['Hyprland', '--verify-config', '-c', str(config)], env=env)
    if verified.returncode:
        return verified.returncode
    if args.prepare_only:
        return 0
    # Parent connection is required by vd-run; none of its live config is copied from private HOME.
    vd_run = Path(__file__).resolve().parent / 'vd-run.sh'
    command = [str(vd_run), '--hypr',
               sys.executable, str(Path(__file__).resolve()), '--inner', '--source', str(source), '--output', str(root)]
    if args.headless:
        command = ['gamescope', '--backend', 'headless', '--expose-wayland',
                   '-W', '1280', '-H', '800', '-w', '1280', '-h', '800', '--', *command]
    result = subprocess.run(['dbus-run-session', '--config-file=' + str(bus_config), '--', *command], env=env)
    preflight_path = root / 'wl-preflight.json'
    result_path = root / 'result.json'
    if result.returncode == EXIT_WL_PROTO_MISMATCH and preflight_path.is_file() and not result_path.is_file():
        preflight = json.loads(preflight_path.read_text(encoding='utf-8'))
        finding = preflight.get('finding') or {}
        blocked_record = {
            'status': 'blocked',
            'error': finding.get('evidence') or 'Wayland protocol preflight failed',
            'finding': finding,
            'preflight': preflight,
        }
        result_path.write_text(json.dumps(blocked_record, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    return result.returncode


if __name__ == '__main__':
    sys.exit(main())
