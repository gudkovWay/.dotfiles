"""One public question via Tern's native AGY ACP transport in a private workspace."""
import contextlib
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile

MODEL = 'gemini-4-neon-high'
BASE_MODEL = 'gemini-4-neon'
PROXY = 'http://127.0.0.1:10090'
SETTINGS = {
    'toolPermission': 'request-review',
    'useG1Credits': False,
    'permissions': {'deny': ['read_file(*)', 'write_file(*)', 'command(*)', 'mcp(*)',
                             'read_url(*)', 'execute_url(*)', 'download_url(*)']},
}


class Unavailable(Exception):
    """Only fixed diagnostics, never the CLI's logs, auth URLs or raw protocol."""


def route():
    binary = Path('/usr/bin/agy')
    if not binary.is_file() or not os.access(binary, os.X_OK):
        raise Unavailable('Tern AGY CLI not executable; no alternate binary')
    if os.environ.get('TERN_PROXY_US') == '0':
        raise Unavailable('Tern proxy disabled; refusing a direct connection')
    try:
        with socket.create_connection(('127.0.0.1', 10090), timeout=1):
            pass
    except OSError as exc:
        raise Unavailable('Tern HTTP proxy unavailable; refusing a direct connection') from exc
    return binary


@contextlib.contextmanager
def keyring_bus():
    # Let the native CLI authenticate normally. Do not mount the session bus or read/export tokens.
    runtime = Path('/run/user') / str(os.getuid())
    with tempfile.TemporaryDirectory(dir=runtime, prefix='omp-agy-') as tmp:
        endpoint = str(Path(tmp) / 'bus')
        reader, writer = socket.socketpair()
        with reader, writer:
            fd = writer.fileno()
            proc = subprocess.Popen(['/usr/bin/xdg-dbus-proxy', f'--fd={fd}',
                                     f'unix:path={runtime}/bus', endpoint, '--filter',
                                     '--talk=org.freedesktop.secrets'], pass_fds=(fd,),
                                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
            writer.close()
            try:
                reader.settimeout(4)
                if not reader.recv(1):
                    raise Unavailable('Could not open the filtered Secret Service connection')
                yield endpoint
            finally:
                reader.close()
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()


def isolated_command(home, binary, bus, settings_fd):
    # An empty ephemeral HOME is deliberate: no shared skills, MCP, project instructions, or credentials in env.
    child_env = {'HOME': '/home/user', 'PATH': '/usr/bin', 'LANG': 'C.UTF-8',
                 'XDG_RUNTIME_DIR': '/run/guest', 'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/run/guest/bus',
                 'AGY_CLI_DISABLE_AUTO_UPDATE': '1', 'HTTPS_PROXY': PROXY, 'HTTP_PROXY': PROXY,
                 'ALL_PROXY': 'socks5h://127.0.0.1:10089', 'NO_PROXY': 'localhost,127.0.0.1,::1,*.local'}
    args = ['/usr/bin/bwrap', '--unshare-all', '--share-net', '--die-with-parent', '--new-session',
            '--clearenv', '--proc', '/proc', '--dev', '/dev', '--tmpfs', '/tmp',
            '--dir', '/home/user', '--dir', '/work', '--chdir', '/work',
            '--ro-bind', '/usr', '/usr', '--symlink', 'usr/lib', '/lib', '--symlink', 'usr/lib', '/lib64',
            '--symlink', 'usr/bin', '/bin', '--ro-bind', bus, '/run/guest/bus',
            '--ro-bind-data', str(settings_fd), '/home/user/.gemini/antigravity-cli/settings.json']
    for path in ('/etc/passwd', '/etc/hosts', '/etc/resolv.conf', '/etc/nsswitch.conf',
                 '/etc/ssl/certs', '/etc/ca-certificates/extracted'):
        args.extend(('--ro-bind', path, path))
    for path in ('.config/antigravity/credential-user-scope', '.gemini/antigravity-cli/installation_id'):
        args.extend(('--ro-bind-try', str(home / path), '/home/user/' + path))
    for name, value in child_env.items():
        args.extend(('--setenv', name, value))
    return [*args, '--', str(binary), 'acp', '--include-default-customizations=false']


class ACP:
    def __init__(self, process):
        self.process = process
        self.seq = 0
        self.session = None

    def send(self, **message):
        self.process.stdin.write(json.dumps({'jsonrpc': '2.0', **message}) + '\n')
        self.process.stdin.flush()

    def call(self, method, **params):
        self.seq += 1
        self.send(id=self.seq, method=method, params=params)
        text = []
        size = 0
        while True:
            line = self.process.stdout.readline(4 * 1024 * 1024)
            if not line:
                raise Unavailable(f'AGY ACP closed during {method}')
            msg = json.loads(line)
            if 'method' in msg:
                if 'id' in msg:
                    # No filesystem, terminal, login, permission or extension callbacks.
                    self.send(id=msg['id'], error={'code': -32601, 'message': 'Not supported'})
                    continue
                if msg['method'] != 'session/update' or method != 'session/prompt':
                    continue
                event = msg['params']
                if event['sessionId'] != self.session:
                    raise Unavailable('Unexpected ACP session')
                update = event['update']
                kind = update['sessionUpdate']
                if kind == 'config_option_update':
                    verify_config(update['configOptions'])
                elif kind == 'agent_message_chunk' and update['content']['type'] == 'text':
                    chunk = update['content']['text']
                    size += len(chunk)
                    if size > 512 * 1024:
                        raise Unavailable('AGY answer too large')
                    text.append(chunk)
                continue
            if msg.get('id') != self.seq:
                raise Unavailable('Unexpected ACP response id')
            if 'error' in msg:
                code = msg['error'].get('code')
                reason = 'authentication required' if code == -32000 else f'error {code}' if type(code) is int else 'error'
                raise Unavailable(f'AGY ACP {method}: {reason}')
            result = msg['result']
            if method != 'session/prompt':
                return result
            answer = ''.join(text).strip()
            if result.get('stopReason') != 'end_turn' or not answer:
                raise Unavailable('AGY did not complete a nonempty answer')
            return answer

    def run(self, prompt):
        init = self.call('initialize', protocolVersion=1, clientCapabilities={})
        if init.get('protocolVersion') != 1:
            raise Unavailable('Unsupported ACP protocol')
        session = self.call('session/new', cwd='/work', mcpServers=[])
        self.session = session['sessionId']
        options = session.get('configOptions', [])
        for category, value in [('model', BASE_MODEL), ('thought_level', 'high')]:
            option = select_option(options, category)
            if option['currentValue'] != value:
                options = self.call('session/set_config_option', sessionId=self.session,
                                    configId=option['id'], value=value)['configOptions']
        verify_config(options)
        if prompt is None:
            return 'ACP session ready: ' + MODEL
        return self.call('session/prompt', sessionId=self.session, prompt=[{'type': 'text', 'text': prompt}])


def select_option(options, category):
    for option in options:
        if option.get('category') == category or option.get('id') == category:
            return option
    raise Unavailable(f'Missing AGY ACP option: {category}')


def verify_config(options):
    if (select_option(options, 'model')['currentValue'] != BASE_MODEL or
            select_option(options, 'thought_level')['currentValue'] != 'high'):
        raise Unavailable('AGY ACP did not confirm Neon High; no fallback')


def run(prompt):
    binary = route()
    with keyring_bus() as bus, os.fdopen(os.memfd_create('agy-settings'), 'w+b') as settings:
        settings.write(json.dumps(SETTINGS).encode())
        settings.seek(0)
        cmd = isolated_command(Path.home(), binary, bus, settings.fileno())
        with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              pass_fds=(settings.fileno(),), cwd='/', text=True, encoding='utf-8') as process:
            try:
                return ACP(process).run(prompt)
            finally:
                process.stdin.close()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


if __name__ == '__main__':
    try:
        prompt = None if sys.argv[1:] == ['--check'] else sys.stdin.read(32769)
        if prompt is not None and (not prompt.strip() or len(prompt) > 32768):
            raise Unavailable('Provide a nonempty prompt of up to 32768 characters')
        print(json.dumps({'agy_answer': run(prompt), 'model': MODEL}))
    except Unavailable as exc:
        print(json.dumps({'agy_error': str(exc)}))
        sys.exit(1)
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as exc:
        print(json.dumps({'agy_error': f'Local agy transport or protocol failure ({type(exc).__name__})'}))
        sys.exit(1)
