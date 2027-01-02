"""Personal Tern delivery. Run only from the clean, integrated primary checkout."""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
from zipfile import ZipFile

HOME = Path.home()
ROOT = HOME / 'dev/qol/workflow/tern'
G2 = ROOT / 'app/tern-g2'
HUB = G2 / 'node_modules/.bin/evenhub'
STATE = ROOT / 'target/tern-release'
VERSION_STATE = HOME / '.local/state/tern-release/android-version.json'
GUARD = HOME / '.config/worktrunk/projects/guarded-run'
BIN = HOME / '.local/opt/tern-fork/tern'
PKG = 'so.stencil.tern'
APP = PKG + '.g2'
CONFIG = HOME / '.config/tern-release.json'
SECRET = HOME / '.secrets'
COLLECTOR = HOME / '.local/bin/tern-g2-widget-push'
WIDGET = Path(__file__).resolve().with_name('tern_widget.py')
DELIVERY = Path(os.environ.get('XDG_RUNTIME_DIR', f'/run/user/{os.getuid()}')) / 'tern-widget-delivery.json'
LEGACY_COLLECTOR = '1b20f92708996881aa221f185b878311b29a3786056b50ca8c4b4d1b5d967a28'
ANDROID_MIN_VERSION_CODE = 100
OTA_KEEP_MIN = 3
OTA_KEEP_MAX = 5
OTA_KEEP_DEFAULT = 4
SCOPE_ORDER = {'gui_safe': 0, 'daemon_required': 1, 'remote_required': 2}

_REMOTE_PREFIXES = (
    'app/tern/src/daemon/remote/',
    'app/tern/src/daemon/remote.rs',
    'app/tern/src/daemon/relay.rs',
    'app/tern/src/daemon/transport/',
    'app/tern/src/daemon/transport.rs',
    'app/tern/src/daemon/wire/',
    'app/tern/src/daemon/wire.rs',
    'app/tern/src/daemon/websocket.rs',
    'app/tern/src/daemon/web/',
    'app/tern/src/daemon/web.rs',
    'app/tern/src/daemon/identity.rs',
    'app/tern/src/daemon/push/',
    'app/tern/src/daemon/push.rs',
    'app/tern/src/push/',
    'lib/net/',
    'lib/sshkey/',
    'lib/secrets/',
    'lib/login/',
    'vendor/noq-proto/',
    'vendor/mio/',
)
_REMOTE_EXACT = frozenset({'Cargo.toml', 'Cargo.lock'})

_GUI_SAFE_PREFIXES = (
    'app/tern/src/view/',
    'app/tern/src/themes/',
    'app/tern/src/themes.rs',
    'app/tern/src/widgets.rs',
    'app/tern/src/canvas/',
    'app/tern/src/layout/',
    'app/tern/src/layout.rs',
    'app/tern/src/changelog.rs',
    'app/tern/src/docs.rs',
    'app/tern/src/manual.rs',
    'app/tern/src/i18n.rs',
    'app/tern/src/firstrun.rs',
    'app/tern/src/syntaxes.rs',
    'app/tern/assets/',
    'app/tern-icons/',
    'app/tern-surface/',
    'lib/css/',
    'lib/ui/',
    'lib/ui-loaders/',
    'lib/gfx/',
    'lib/text/',
    'lib/theme-geist/',
    'lib/icons/',
    'lib/icons-build/',
    'lib/fonts-symbols/',
    'lib/color/',
    'lib/effects/',
    'lib/svg/',
    'lib/svg-gfx/',
    'lib/markdown-view/',
    'lib/diagram-view/',
    'lib/canvas/',
    'lib/editor/',
    'lib/vim/',
    'lib/highlight/',
    'lib/termview/',
    'lib/window/',
    'lib/webview/',
    'lib/kit/',
    'lib/i18n/',
    'lib/i18n-macros/',
)


def run(*args, cwd=ROOT, data=None, env=None):
    result = subprocess.run(args, cwd=cwd, input=data, capture_output=True, env=env)
    if result.returncode:
        # Hub diagnostics may include the signed download URL or relay path.
        label = args[1] if len(args) > 1 else ''
        raise RuntimeError(f'{Path(args[0]).name} {label} failed ({result.returncode})'.strip())
    return result.stdout.decode().strip()


def digest(file):
    with file.open('rb') as src:
        return hashlib.file_digest(src, 'sha256').hexdigest()


def save(file, value):
    file.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    tmp = file.with_suffix(file.suffix + '.new')
    tmp.write_text(json.dumps(value, indent=2) + '\n')
    tmp.replace(file)


def targets(paths):
    result = set()
    for p in paths:
        if p.startswith(('docs/', '.github/', 'app/tern-g2/tests/')) or p.endswith('.md'):
            continue
        if p.startswith('app/tern-g2/'):
            result.add('even')
        elif p.startswith(('tools/android/', 'lib/platform/src/android/', 'app/tern/src/view/g2/phone.rs', 'app/tern/src/view/g2_audio.rs')):
            result.add('android')
        elif p.startswith(('app/tern/src/view/g2/bridge', 'app/tern/src/view/g2/display.rs')):
            result.add('android')
        elif p.startswith(('tools/linux/', 'lib/platform/src/linux/', 'app/tern/src/daemon/server/')):
            result.add('desktop')
        else:
            result.update(('desktop', 'android'))  # unknown/shared Rust changes
    return result


def merge_activation_scope(first, second):
    a = first if first in SCOPE_ORDER else 'remote_required'
    b = second if second in SCOPE_ORDER else 'remote_required'
    return a if SCOPE_ORDER[a] >= SCOPE_ORDER[b] else b


def classify_activation_scope(paths):
    """Conservatively classify desktop activation scope from changed paths."""
    cleaned = [p for p in paths if p]
    if not cleaned:
        return 'remote_required'
    scope = None
    for p in cleaned:
        if p.startswith(('docs/', '.github/', 'app/tern-g2/', 'tools/android/', 'lib/platform/src/android/')) or p.endswith('.md'):
            continue
        if p in _REMOTE_EXACT or p.startswith(_REMOTE_PREFIXES):
            return 'remote_required'
        if p.startswith(_GUI_SAFE_PREFIXES):
            candidate = 'gui_safe'
        else:
            candidate = 'daemon_required'
        scope = candidate if scope is None else merge_activation_scope(scope, candidate)
    return scope or 'gui_safe'


def hub(*args):
    reply = json.loads(run(HUB, *args, '--json', cwd=G2))
    if not reply.get('ok'):
        raise RuntimeError(f'Even Hub: {args[0]} refused')
    return reply


def builds():
    data = hub('ls', APP)
    if data['package_id'] != APP or data['total'] != len(data['versions']):
        raise RuntimeError('incomplete Even Hub version list')
    return {row['version']: row['channels'] for row in data['versions']}


def check_testers():
    data = hub('testers', '--package-id', APP)
    if data['package_id'] != APP or data['total'] != 1 or [t['status'] for t in data['testers']] != ['Active']:
        raise RuntimeError('expected one Active owner; check Even Hub membership')
    owner = data['testers'][0]['email'].encode()
    if hashlib.sha256(owner).hexdigest() != config()['tester_sha256']:
        raise RuntimeError('Even Hub tester differs from pinned owner')


def publish(package, version):
    check_testers()
    versions = builds()
    if any(tuple(map(int, v.split('.'))) > tuple(map(int, version.split('.'))) for v in versions):
        raise RuntimeError('refusing to roll back an existing Even release')
    if version not in versions:
        hub('upload', package, '--package-id', APP, '-m', 'Tern ' + version)
    # An interrupted upload can be resumed, never accidentally promote someone
    # else's immutable build with the same number.
    with tempfile.TemporaryDirectory(dir=STATE) as tmp:
        downloaded = Path(tmp) / 'beta.ehpk'
        run(HUB, 'download', version, '--package-id', APP, '-o', downloaded, cwd=G2)
        if digest(downloaded) != digest(package):
            raise RuntimeError('immutable Even version differs: bump app/tern-g2/app.json')
    if 'beta' not in versions.get(version, []):
        hub('promote', version, '--package-id', APP, '--to', 'beta')
    if 'beta' not in builds().get(version, []):
        raise RuntimeError('Beta assignment not confirmed')


def config():
    return json.loads(CONFIG.read_text())


def ota_config():
    ota = config().get('ota')
    if not isinstance(ota, dict):
        return None
    ssh_host = ota.get('ssh_host')
    remote_dir = ota.get('remote_dir')
    if not ssh_host or not remote_dir:
        return None
    if not re.fullmatch(r'[a-zA-Z0-9._-]+', ssh_host):
        raise RuntimeError('invalid OTA ssh_host')
    if not re.fullmatch(r'/[a-zA-Z0-9/_-]+', remote_dir) or '..' in Path(remote_dir).parts:
        raise RuntimeError('invalid OTA remote_dir')
    keep = int(ota.get('keep_releases', OTA_KEEP_DEFAULT))
    keep = max(OTA_KEEP_MIN, min(OTA_KEEP_MAX, keep))
    return {'ssh_host': ssh_host, 'remote_dir': remote_dir.rstrip('/'), 'keep_releases': keep}


def relay():
    base = config()['relay']
    if not re.fullmatch(r'https://[a-zA-Z0-9.-]+(?::[0-9]+)?/tern-g2', base):
        raise RuntimeError('invalid relay origin')
    key = (SECRET / 'tern-g2-widget-path').read_text().strip()
    if not re.fullmatch(r'[a-zA-Z0-9_-]{24,128}', key):
        raise RuntimeError('invalid widget path')
    return base + '/' + key


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def check_relay():
    manifest = json.loads((G2 / 'public/widget/manifest.json').read_text())
    req = urllib.request.Request(relay() + '/widget', b'{}', {'Content-Type': 'application/json'})
    try:
        opener = urllib.request.build_opener(NoRedirect())
        with opener.open(req, timeout=15) as response:
            if response.url != req.full_url or response.status != 200:
                raise ValueError
            payload = json.loads(response.read(262145))
            if not isinstance(payload, dict) or not manifest['data']['responseMap'].keys() <= payload.keys():
                raise ValueError
    except (OSError, ValueError):
        raise RuntimeError('relay unavailable or Widget response incomplete') from None
    if run('systemctl', '--user', 'is-active', 'tern-g2-widget-push.timer') != 'active':
        raise RuntimeError('collector timer inactive')
    if run('systemctl', '--user', 'show', '--value', '-p', 'Result', 'tern-g2-widget-push.service') != 'success':
        raise RuntimeError('last collector delivery failed')
    return digest(COLLECTOR)


def collector_delivery(expected):
    try:
        data = json.loads(DELIVERY.read_text())
        if data['sha256'] == expected and 0 <= time.time() - data['accepted'] < 180:
            return 'relay accepted current collector'
    except (OSError, KeyError, TypeError, ValueError):
        pass
    return 'pending: fresh collector delivery'


def collector_status(state, allow_install):
    """Migrate only after all running host images speak the new snapshot protocol."""
    current, wanted = digest(COLLECTOR), digest(WIDGET)
    if current == wanted:
        return 'installed'
    if not allow_install:
        return 'pending: matching desktop activation'
    if current not in (LEGACY_COLLECTOR, state.get('installed_collector')):
        raise RuntimeError('widget collector changed outside release; refusing replacement')
    with tempfile.NamedTemporaryFile(dir=COLLECTOR.parent, delete=False) as temp:
        staged = Path(temp.name)
    try:
        shutil.copyfile(WIDGET, staged)
        staged.chmod(0o700)
        if digest(staged) != wanted or digest(COLLECTOR) != current:
            raise RuntimeError('collector changed during staging')
        staged.replace(COLLECTOR)
    finally:
        staged.unlink(missing_ok=True)
    state['installed_collector'] = wanted
    return 'installed'


def workspace_version():
    cargo = ROOT / 'Cargo.toml'
    if cargo.exists():
        match = re.search(r'^version\s*=\s*"([^"]+)"', cargo.read_text(), re.M)
        if match:
            return match[1].strip()
    return '0.1.0'


def reserve_android_version(source_sha, base_version=None):
    """Reserve a strictly monotonic Android versionCode (> 100), independent of release.json."""
    if not source_sha:
        raise RuntimeError('missing Android source revision')
    data = json.loads(VERSION_STATE.read_text()) if VERSION_STATE.exists() else {}
    last = max(int(data.get('last_version_code', ANDROID_MIN_VERSION_CODE)), ANDROID_MIN_VERSION_CODE)
    revisions = dict(data.get('revisions') or {})
    existing = revisions.get(source_sha)
    if isinstance(existing, dict) and int(existing.get('version_code', 0)) > ANDROID_MIN_VERSION_CODE:
        return int(existing['version_code']), str(existing['version_name'])
    code = last + 1
    version_base = (base_version or workspace_version()).split('-', 1)[0].split('+', 1)[0]
    name = f'{version_base}-fork.{code}'
    revisions[source_sha] = {'version_code': code, 'version_name': name}
    if len(revisions) > 64:
        keep_keys = list(revisions.keys())[-64:]
        revisions = {k: revisions[k] for k in keep_keys}
    save(VERSION_STATE, {'last_version_code': code, 'revisions': revisions})
    return code, name


def build_tools_dir():
    sdk = Path(os.environ.get('ANDROID_HOME', HOME / 'Android/Sdk'))
    candidates = [p.parent for p in (sdk / 'build-tools').glob('*/apksigner')]
    if not candidates:
        raise RuntimeError('Android SDK build-tools with apksigner not found')
    return max(candidates, key=lambda p: tuple(map(int, p.name.split('.'))))


def inspect_apk(apk):
    tools = build_tools_dir()
    aapt2 = tools / 'aapt2'
    if not aapt2.is_file():
        raise RuntimeError('Android SDK aapt2 not found')
    text = run(aapt2, 'dump', 'badging', apk)
    match = re.search(
        r"^package:\s+name='([^']+)'\s+versionCode='(\d+)'\s+versionName='([^']*)'",
        text,
        re.M,
    )
    if not match:
        raise RuntimeError('unable to parse APK manifest metadata')
    return {
        'package': match[1],
        'version_code': int(match[2]),
        'version_name': match[3],
        'size': apk.stat().st_size,
        'sha256': digest(apk),
    }


def certificate(apk):
    signer = build_tools_dir() / 'apksigner'
    text = run(signer, 'verify', '--print-certs', apk)
    sha = re.findall(r'Signer #\d+ certificate SHA-256 digest: ([a-f0-9]{64})', text)
    if len(sha) != 1:
        raise RuntimeError('ambiguous APK signer')
    return sha[0]


def verify_apk_offline(apk, expected_version_code=None, require_monotonic=False):
    """Verify package ID, versionCode, SHA-256, and pinned signing cert offline."""
    meta = inspect_apk(apk)
    if meta['package'] != PKG:
        raise RuntimeError(f"unexpected APK package ID: {meta['package']}")
    if meta['version_code'] <= 0:
        raise RuntimeError('invalid APK versionCode')
    if require_monotonic and meta['version_code'] <= ANDROID_MIN_VERSION_CODE:
        raise RuntimeError(
            f"APK versionCode {meta['version_code']} must be > {ANDROID_MIN_VERSION_CODE}"
        )
    if expected_version_code is not None and meta['version_code'] != expected_version_code:
        raise RuntimeError(
            f"APK versionCode {meta['version_code']} does not match expected {expected_version_code}"
        )
    expected_signer = config().get('apk_signer_sha256', '')
    if not re.fullmatch(r'[a-f0-9]{64}', str(expected_signer)):
        raise RuntimeError('missing or invalid pinned apk_signer_sha256 in config')
    actual_signer = certificate(apk)
    if actual_signer != expected_signer:
        raise RuntimeError('APK signing certificate mismatch; refusing install and OTA publish')
    return {**meta, 'signer_sha256': actual_signer}


def _parse_adb_devices(output, expected_model):
    rows = []
    for line in output.splitlines()[1:]:
        fields = line.split()
        if len(fields) < 2 or fields[1] != 'device':
            continue
        serial = fields[0]
        if serial.startswith('emulator-') or '._adb-tls-pairing._tcp' in serial:
            continue
        if 'model:' + expected_model not in fields:
            continue
        if any(f.startswith('usb:') for f in fields[2:]):
            transport = 'usb'
        elif (':' in serial or serial.endswith('._adb-tls-connect._tcp')
              or serial.endswith('._adb._tcp')):
            transport = 'wifi'
        else:
            transport = 'usb'
        rows.append((transport, serial))
    rows.sort(key=lambda item: 0 if item[0] == 'usb' else 1)
    return rows


def _parse_mdns_connect_services(output):
    services = []
    for line in output.splitlines()[1:]:
        fields = line.split()
        if len(fields) < 3 or fields[1] != '_adb-tls-connect._tcp':
            continue
        instance, addr = fields[0], fields[2]
        if not re.fullmatch(r'[a-zA-Z0-9._\[\]:-]+:\d{1,5}', addr):
            continue
        services.append((instance, addr))
    return services


def adb_candidates(allow_connect=True):
    """Discover verified pinned device candidates, strictly prioritizing USB over Wi-Fi."""
    cfg = config()
    expected_model = cfg['model']
    expected_sha = cfg['device_sha256']

    def scan_and_verify():
        raw = run('adb', 'devices', '-l')
        parsed = _parse_adb_devices(raw, expected_model)
        connected_serials = {
            line.split()[0] for line in raw.splitlines()[1:] if len(line.split()) >= 2 and line.split()[1] == 'device'
        }
        verified = []
        for transport, serial in parsed:
            device = ['adb', '-s', serial]
            try:
                serialno = run(*device, 'shell', 'getprop ro.serialno')
            except RuntimeError:
                continue
            if serialno and hashlib.sha256(serialno.encode()).hexdigest() == expected_sha:
                verified.append((transport, device))
        verified.sort(key=lambda item: 0 if item[0] == 'usb' else 1)
        return verified, connected_serials

    candidates, connected_serials = scan_and_verify()
    if any(t == 'usb' for t, _ in candidates) or not allow_connect:
        return candidates

    try:
        mdns_raw = run('adb', 'mdns', 'services')
    except (RuntimeError, OSError):
        return candidates

    attempted = False
    for instance, addr in _parse_mdns_connect_services(mdns_raw):
        tls_serial = f'{instance}._adb-tls-connect._tcp'
        if tls_serial in connected_serials or addr in connected_serials:
            continue
        attempted = True
        try:
            subprocess.run(['adb', 'connect', addr], capture_output=True, timeout=5)
        except (OSError, subprocess.SubprocessError):
            continue
    if attempted:
        candidates, _ = scan_and_verify()
    return candidates


def adb_device(allow_connect=False):
    candidates = adb_candidates(allow_connect=allow_connect)
    return candidates[0][1] if candidates else None


def identity(dump):
    def field(pattern):
        match = re.search(pattern, dump, re.M)
        if not match:
            raise RuntimeError('incomplete installed package identity')
        return match[1].strip()
    return field(r'^\s*(?:appId|userId)=(\d+)'), field(r'^\s*firstInstallTime=(.+)$')


def apk_path(device):
    path = run(*device, 'shell', 'pm path ' + PKG).removeprefix('package:')
    if not re.fullmatch(r'/data/app/[\w=~+./-]+/base.apk', path):
        raise RuntimeError('expected existing single Tern APK')
    return path


def _device_awake_unlocked(power_and_policy):
    if 'mWakefulness=Awake' not in power_and_policy:
        return 'pending: wake POCO'
    if (re.search(r'KeyguardServiceDelegate[\s\S]{0,160}\bshowing=true\b', power_and_policy)
            or 'mDreamingLockscreen=true' in power_and_policy
            or 'isStatusBarKeyguard=true' in power_and_policy):
        return 'pending: unlock POCO'
    return None


def install_android(device, apk, status_only=False):
    def shell(command):
        return run(*device, 'shell', command)
    def current():
        return shell('sha256sum ' + apk_path(device)).split()[0]
    before = identity(shell('dumpsys package ' + PKG))
    if list(before) != config()['install_identity']:
        raise RuntimeError('POCO package identity changed; refusing a fresh installation')
    wanted = digest(apk)
    old = current()
    autostart = False
    battery = False
    if old != wanted:
        if status_only:
            return 'pending: install Android'
        backup = STATE / (old + '.apk')
        if not backup.exists() or digest(backup) != old:
            run(*device, 'pull', apk_path(device), backup)
        if digest(backup) != old or certificate(backup) != certificate(apk):
            raise RuntimeError('APK signature or backup mismatch; never uninstall')
        wake_issue = _device_awake_unlocked(shell('dumpsys power; echo ---POLICY---; dumpsys window policy'))
        if wake_issue:
            return wake_issue
        autostart = '10008): allow' in shell('appops get ' + PKG + ' 10008')
        battery = ',' + PKG + ',' in shell('dumpsys deviceidle whitelist')
        result = subprocess.run([*device, 'install', '--no-incremental', '-r', str(apk)], capture_output=True)
        combined = result.stdout + result.stderr
        if b'INSTALL_FAILED_UPDATE_INCOMPATIBLE' in combined:
            raise RuntimeError('APK signature incompatible with installed app; never uninstall')
        if b'INSTALL_FAILED_USER_RESTRICTED' in combined:
            return 'pending: confirm installation on POCO'
        if result.returncode or b'Success' not in result.stdout:
            raise RuntimeError('APK installation not confirmed')
    if current() != wanted or identity(shell('dumpsys package ' + PKG)) != before:
        raise RuntimeError('APK hash or install identity mismatch')
    if '10008): allow' not in shell('appops get ' + PKG + ' 10008'):
        if not status_only and old != wanted and autostart:
            shell('appops set ' + PKG + ' 10008 allow')
        if '10008): allow' not in shell('appops get ' + PKG + ' 10008'):
            return 'pending: check HyperOS autostart'
    if ',' + PKG + ',' not in shell('dumpsys deviceidle whitelist'):
        if not status_only and old != wanted and battery:
            shell('dumpsys deviceidle whitelist +' + PKG)
        if ',' + PKG + ',' not in shell('dumpsys deviceidle whitelist'):
            return 'pending: check battery restriction'
    if not shell('pidof ' + PKG + ' || true'):
        return 'pending: open Tern on POCO'
    return 'running'


def publish_android(apk, commit_sha, expected_version_code=None):
    """Upload verified APK to Netcup DE private static OTA feed and atomically swap latest.json."""
    ota = ota_config()
    if not ota:
        raise RuntimeError('OTA publish target not configured')
    meta = verify_apk_offline(apk, expected_version_code=expected_version_code, require_monotonic=True)
    ssh_host = ota['ssh_host']
    remote_dir = ota['remote_dir']
    keep = ota['keep_releases']
    vc = meta['version_code']
    rel_dir = f'{remote_dir}/releases/{vc}'
    rel_apk = f'{rel_dir}/Tern.apk'
    ssh_cmd = ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15', ssh_host]

    def ssh_run(command, data=None):
        res = subprocess.run([*ssh_cmd, command], input=data, capture_output=True)
        if res.returncode:
            raise RuntimeError(f'OTA ssh step failed ({res.returncode})')
        return res.stdout.decode().strip()

    existing_sum = ssh_run(
        f'if [ -f {shlex.quote(rel_apk)} ]; then sha256sum {shlex.quote(rel_apk)}; fi'
    )
    if not existing_sum or existing_sum.split()[0] != meta['sha256']:
        tmp_apk = f'{rel_dir}/.Tern.apk.{os.getpid()}.tmp'
        with apk.open('rb') as src:
            upload_cmd = (
                f'set -euo pipefail; umask 022; '
                f'install -d -m 0755 {shlex.quote(rel_dir)}; '
                f'cat > {shlex.quote(tmp_apk)}; '
                f'chmod 0644 {shlex.quote(tmp_apk)}'
            )
            res = subprocess.run([*ssh_cmd, upload_cmd], stdin=src, capture_output=True)
            if res.returncode:
                raise RuntimeError(f'OTA APK upload failed ({res.returncode})')
        remote_sum = ssh_run(f'sha256sum {shlex.quote(tmp_apk)}').split()[0]
        if remote_sum != meta['sha256']:
            subprocess.run([*ssh_cmd, f'rm -f {shlex.quote(tmp_apk)}'], capture_output=True)
            raise RuntimeError('remote APK SHA-256 mismatch after upload')
        ssh_run(f'mv -f {shlex.quote(tmp_apk)} {shlex.quote(rel_apk)}')

    published_at = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    manifest = {
        'schema': 1,
        'package': PKG,
        'versionName': meta['version_name'],
        'versionCode': vc,
        'commit': commit_sha,
        'size': meta['size'],
        'sha256': meta['sha256'],
        'apkPath': f'releases/{vc}/Tern.apk',
        'publishedAt': published_at,
    }
    manifest_bytes = (json.dumps(manifest, indent=2) + '\n').encode('utf-8')
    manifest_sha = hashlib.sha256(manifest_bytes).hexdigest()
    tmp_manifest = f'{remote_dir}/.latest.json.{os.getpid()}.tmp'
    final_manifest = f'{remote_dir}/latest.json'
    ssh_run(
        f'set -euo pipefail; umask 022; cat > {shlex.quote(tmp_manifest)}; chmod 0644 {shlex.quote(tmp_manifest)}',
        data=manifest_bytes,
    )
    remote_manifest_sum = ssh_run(f'sha256sum {shlex.quote(tmp_manifest)}').split()[0]
    if remote_manifest_sum != manifest_sha:
        subprocess.run([*ssh_cmd, f'rm -f {shlex.quote(tmp_manifest)}'], capture_output=True)
        raise RuntimeError('remote latest.json SHA-256 mismatch after upload')
    ssh_run(f'mv -f {shlex.quote(tmp_manifest)} {shlex.quote(final_manifest)}')

    # Retain the newest `keep` releases (3-5), always keeping current versionCode.
    releases_root = f'{remote_dir}/releases'
    listing = ssh_run(f'ls -1 {shlex.quote(releases_root)} 2>/dev/null || true')
    numeric = sorted({int(name) for name in listing.splitlines() if name.isdigit()}, reverse=True)
    keep_set = set(numeric[:keep]) | {vc}
    prune = [v for v in numeric if v not in keep_set]
    if prune:
        targets_q = ' '.join(shlex.quote(f'{releases_root}/{v}') for v in prune)
        ssh_run(f'rm -rf -- {targets_q}')

    return {
        'transport': 'ota',
        'published': True,
        'version_code': vc,
        'version_name': meta['version_name'],
        'sha256': meta['sha256'],
        'size': meta['size'],
        'published_at': published_at,
    }


def _systemd_remote_state():
    result = subprocess.run(
        ['systemctl', '--user', 'show', 'tern-remote.service', '--property=ActiveState,MainPID'],
        capture_output=True,
        text=True,
    )
    if result.returncode:
        return 'inactive', 0
    props = {}
    for line in result.stdout.splitlines():
        if '=' in line:
            k, v = line.split('=', 1)
            props[k.strip()] = v.strip()
    active_state = props.get('ActiveState', 'inactive')
    try:
        main_pid = int(props.get('MainPID', '0'))
    except ValueError:
        main_pid = 0
    return active_state, main_pid


def _exe_matches_bin(exe, binary):
    try:
        target = str(exe.readlink())
    except OSError:
        return None
    deleted = target.endswith(' (deleted)')
    if target.removesuffix(' (deleted)') != str(binary):
        return 'other'
    try:
        same = not deleted and exe.samefile(binary)
    except OSError:
        same = False
    return 'active' if same else 'stale'


def desktop_roles(proc_root=Path('/proc')):
    """Return live status per desktop role: gui, daemon, and remote."""
    seen = {role: {'active': 0, 'stale': 0} for role in ('gui', 'daemon', 'remote')}
    for exe in proc_root.glob('[0-9]*/exe'):
        match = _exe_matches_bin(exe, BIN)
        if match not in ('active', 'stale'):
            continue
        try:
            args = (exe.parent / 'cmdline').read_bytes().split(b'\0')
        except OSError:
            continue
        if args[1:3] == [b'remote', b'serve']:
            role = 'remote'
        elif args[1:2] == [b'daemon']:
            role = 'daemon'
        elif (len(args) <= 1 or args[1] in (b'', b'window')
              or (args[1].startswith(b'-') and args[1] not in (b'-h', b'--help', b'-V', b'--version'))):
            role = 'gui'
        else:
            continue
        seen[role][match] += 1

    def resolve(role):
        if seen[role]['stale']:
            return 'stale'
        if seen[role]['active']:
            return 'active'
        return 'stopped'

    gui_state = resolve('gui')
    daemon_state = resolve('daemon')

    svc_state, main_pid = _systemd_remote_state()
    if svc_state != 'active' or main_pid <= 0:
        remote_state = 'stale' if seen['remote']['stale'] else 'stopped'
    else:
        pid_match = _exe_matches_bin(proc_root / str(main_pid) / 'exe', BIN)
        if pid_match == 'active' and not seen['remote']['stale']:
            remote_state = 'active'
        elif pid_match in ('stale', 'other') or seen['remote']['stale']:
            remote_state = 'stale'
        else:
            remote_state = 'stopped'

    return {'gui': gui_state, 'daemon': daemon_state, 'remote': remote_state}


def desktop_active(roles=None):
    actual = roles if roles is not None else desktop_roles()
    return all(state == 'active' for state in actual.values())


def _desktop_status_text(roles):
    if all(state == 'active' for state in roles.values()):
        return 'active'
    pending_roles = [f'{role} ({roles[role]})' for role in ('gui', 'daemon', 'remote') if roles[role] != 'active']
    return 'pending: activate ' + ', '.join(pending_roles)


def build(target, out, android_version=None):
    if target == 'desktop':
        subprocess.run(['tools/tern-cargo.sh', 'build-ship', '--stage', str(out)], check=True)
    elif target == 'android':
        # Elasticity belongs to the outer ship job. Nested guarded-run checks
        # the reservation and reuses its cgroup; it cannot request a ceiling.
        profile = str(config().get('android_profile', 'local-release'))
        if profile not in ('debug', 'local-release', 'release'):
            raise RuntimeError(f'unsupported android_profile: {profile}')
        cmd = [GUARD, '--need', '12G', '--tasks', '512', '--wait', '60', '--', 'bash', 'tools/android/build.sh']
        if profile == 'release':
            cmd.append('--release')
        elif profile != 'debug':
            cmd.extend(['--profile', profile])
        env = os.environ.copy()
        if android_version is not None:
            vc, vn = android_version
            env['TERN_ANDROID_VERSION_CODE'] = str(vc)
            env['TERN_VERSION'] = vn
        subprocess.run(cmd, check=True, env=env)
        apk = ROOT / 'target/android/Tern.apk'
        with ZipFile(apk) as archive:
            if any(n.startswith('assets/g2/') for n in archive.namelist()):
                raise RuntimeError('refusing preview APK')
        shutil.copyfile(apk, out)
    else:
        subprocess.run([GUARD, '--need', '2G', '--wait', '60', '--', 'bun', 'run', 'pack'], cwd=G2, check=True,
                       env={**os.environ, 'WIDGET_URL': relay(), 'EHPK_OUT': str(out)})


def release(sha, previous, status_only):
    receipt = STATE / 'release.json'
    state = json.loads(receipt.read_text()) if receipt.exists() else {}
    version = json.loads((G2 / 'app.json').read_text())['version']

    def persist():
        if not status_only:
            save(receipt, state)

    if state.get('sha') != sha:
        if status_only:
            raise RuntimeError('no receipt for this revision')
        base = state.get('sha', previous)
        diff_paths = [p for p in (run('git', 'diff', '--name-only', '-z', base, sha).split('\0') if base and base != sha else []) if p]
        selected = targets(diff_paths) if diff_paths else {'desktop', 'android', 'even'}
        carried = {k for k, v in state.get('status', {}).items() if v.startswith('pending:')} - selected
        if ('desktop' not in selected and 'desktop' in state.get('sources', {})
                and any(state.get('health', {}).get(key, '').startswith('pending:')
                        for key in ('collector', 'collector_delivery'))):
            carried.add('desktop')
        # An Even-only resume still needs its verified Android prerequisite,
        # including after an intervening unrelated release.
        android = state.get('android_baseline')
        if 'even' in selected | carried and 'android' not in selected and android:
            carried.add('android')
            state['sources']['android'], state['artifacts']['android'] = android
        sources = {k: state['sources'][k] for k in carried}
        sources.update({k: sha for k in selected})
        hashes = {k: state['artifacts'][k] for k in carried if k in state.get('artifacts', {})}
        prev_desktop_pending = state.get('status', {}).get('desktop', '').startswith('pending:')
        prev_scope = state.get('activation_scope')
        if 'desktop' in selected:
            new_scope = classify_activation_scope(diff_paths)
            activation_scope = merge_activation_scope(prev_scope, new_scope) if prev_desktop_pending and prev_scope else new_scope
        elif 'desktop' in carried:
            activation_scope = prev_scope or 'remote_required'
        else:
            activation_scope = None
        carried_delivery = state.get('android_delivery') if 'android' in carried else None
        state = {
            'sha': sha,
            'base': base,
            'version': version,
            'sources': sources,
            'android_baseline': android,
            'installed_collector': state.get('installed_collector'),
            'status': {k: 'pending: build' for k in sorted(sources)},
            'artifacts': hashes,
        }
        if activation_scope is not None:
            state['activation_scope'] = activation_scope
        if carried_delivery is not None:
            state['android_delivery'] = carried_delivery
        persist()

    stages = state['status']
    health = state['health'] = {}
    artifacts = state['artifacts']
    extensions = {'desktop': '.bin', 'android': '.apk', 'even': '.ehpk'}
    paths = {k: STATE / (state['sources'][k] + extensions[k]) for k in stages}

    if 'even' in stages and not status_only:
        subprocess.run([GUARD, '--need', '2G', '--wait', '60', '--', 'bun', 'install', '--frozen-lockfile', '--ignore-scripts', '--filter', '@stencil-hq/tern-g2'], check=True)
        check_testers()
        state['collector_sha256'] = check_relay()
        state['relay'] = 'HTTPS Widget schema verified'
        health['widget_schema'] = 'verified'
        health['collector_delivery'] = 'last service succeeded'
        persist()

    for k in stages:
        if not paths[k].exists() or artifacts.get(k) != digest(paths[k]):
            if status_only:
                raise RuntimeError(k + ' artifact missing or changed')
            state['sources'][k] = sha
            paths[k] = STATE / (sha + extensions[k])
            if k == 'android':
                android_ver = reserve_android_version(sha)
                build(k, paths[k], android_version=android_ver)
                meta = verify_apk_offline(paths[k], expected_version_code=android_ver[0], require_monotonic=True)
                state['android_delivery'] = {
                    'transport': None,
                    'published': False,
                    'version_code': meta['version_code'],
                    'version_name': meta['version_name'],
                    'sha256': meta['sha256'],
                }
            else:
                build(k, paths[k])
            artifacts[k] = digest(paths[k])
            stages[k] = 'pending: install'
            persist()

    if 'desktop' in stages:
        if not status_only and (not BIN.exists() or digest(BIN) != artifacts['desktop']):
            new = BIN.with_suffix('.new')
            shutil.copyfile(paths['desktop'], new)
            new.chmod(0o755)
            new.replace(BIN)
        if not BIN.exists() or digest(BIN) != artifacts['desktop']:
            raise RuntimeError('desktop install mismatch')
        roles = desktop_roles()
        state['desktop_roles'] = roles
        state.setdefault('activation_scope', 'remote_required')
        stages['desktop'] = _desktop_status_text(roles)
        if tuple(map(int, version.split('.'))) >= (0, 1, 9):
            health['collector'] = collector_status(state, not status_only and stages['desktop'] == 'active')
            health['collector_delivery'] = 'pending: matching collector'
            if health['collector'] == 'installed':
                state['collector_sha256'] = digest(COLLECTOR)
                state['installed_collector'] = state['collector_sha256']
                health['collector_delivery'] = collector_delivery(state['collector_sha256'])
        persist()

    candidates = adb_candidates(allow_connect=not status_only) if stages.keys() & {'android', 'even'} else []
    selected_transport, device = candidates[0] if candidates else (None, None)

    if 'android' in stages:
        delivery = dict(state.get('android_delivery') or {})
        expected_vc = delivery.get('version_code') if delivery.get('sha256') == artifacts.get('android') else None
        apk_meta = verify_apk_offline(paths['android'], expected_version_code=expected_vc)
        if delivery.get('sha256') != apk_meta['sha256']:
            delivery = {
                'transport': None,
                'published': False,
                'version_code': apk_meta['version_code'],
                'version_name': apk_meta['version_name'],
                'sha256': apk_meta['sha256'],
            }
        fallback_trigger = None
        if not device:
            fallback_trigger = 'pending: connect POCO'
        else:
            # Never switch ADB transport mid-install: use only the single top-priority candidate.
            android_status = install_android(device, paths['android'], status_only)
            if android_status in ('pending: wake POCO', 'pending: unlock POCO', 'pending: confirm installation on POCO'):
                fallback_trigger = android_status
            elif status_only and android_status == 'pending: install Android' and delivery.get('published') and delivery.get('sha256') == apk_meta['sha256']:
                stages['android'] = 'pending: install in Tern Mobile'
            else:
                stages['android'] = android_status
                if android_status in ('running', 'pending: open Tern on POCO',
                                      'pending: check HyperOS autostart', 'pending: check battery restriction'):
                    delivery['transport'] = selected_transport
                    delivery['version_code'] = apk_meta['version_code']
                    delivery['version_name'] = apk_meta['version_name']
                    delivery['sha256'] = apk_meta['sha256']
                    delivery.pop('fallback_reason', None)
                if android_status in ('running', 'pending: open Tern on POCO'):
                    state['android_baseline'] = [state['sources']['android'], artifacts['android']]
        if fallback_trigger is not None:
            if not status_only and ota_config() is not None:
                published = publish_android(
                    paths['android'],
                    state['sources']['android'],
                    expected_version_code=apk_meta['version_code'],
                )
                delivery = {
                    'transport': 'ota',
                    'published': True,
                    'version_code': published['version_code'],
                    'version_name': published['version_name'],
                    'sha256': published['sha256'],
                    'fallback_reason': fallback_trigger,
                }
                stages['android'] = 'pending: install in Tern Mobile'
            elif delivery.get('published') and delivery.get('sha256') == apk_meta['sha256']:
                stages['android'] = 'pending: install in Tern Mobile'
            else:
                stages['android'] = fallback_trigger
        state['android_delivery'] = delivery
        persist()

    if 'even' in stages:
        # Server OTA publish never unlocks Even G2B Beta promotion: only verified on-device install does.
        if 'android' in stages and stages['android'] not in ('running', 'pending: open Tern on POCO'):
            stages['even'] = 'pending: Android activation before promotion'
        else:
            if not status_only:
                state.pop('verified_beta', None)
                persist()
                publish(paths['even'], version)
                state['verified_beta'] = artifacts['even']
                persist()
            if state.get('verified_beta') != artifacts['even']:
                raise RuntimeError('no confirmed upload for this artifact')
            if 'beta' not in builds().get(version, []):
                raise RuntimeError('expected Beta not published; resume with --prod --deploy-only')
            stages['even'] = 'pending: Update / Open Tern in Even App'
            if device:
                stages['even'] = plugin_status(device, version, not status_only and stages.get('android') == 'running', health)
        persist()

    print(json.dumps(state, ensure_ascii=False))
    if 'android' in stages:
        android_installed = stages['android'] in ('running', 'pending: open Tern on POCO')
        android_ota_published = (
            stages['android'] == 'pending: install in Tern Mobile'
            and bool(state.get('android_delivery', {}).get('published'))
        )
        if not android_installed and not android_ota_published:
            return 4
    pending = any(str(v).startswith('pending:') for v in (*stages.values(), *health.values()))
    return 3 if status_only and pending else 0


def plugin_status(device, version, restore, health=None):
    if health is None:
        health = {}
    health.update(plugin_render='unverified', phone_relay='unverified')
    pending = 'pending: Update / Open Tern in Even App'
    pid = run(*device, 'shell', 'pidof ' + PKG + ' || true')
    if not pid.isdigit():
        return 'pending: open Tern on POCO'
    rows = run(*device, 'logcat', '-d', '-v', 'epoch', '--pid', pid, '-s', 'TernRelease:I')
    now = int(run(*device, 'shell', 'date +%s'))
    for line in reversed(rows.splitlines()):
        match = re.match(r'^\s*(\d+\.\d+)\s+.*TernRelease\s*:\s*g2=(\S+) protocol=1 ready (?:rendered=(\d+) )?relay=(ok|missing|waiting)$', line)
        if not match:
            continue
        if not 0 <= now - float(match[1]) < 15 or match[2] != version:
            return pending
        health['phone_relay'] = match[4]
        rendered = int(match[3] or 0)
        if tuple(map(int, version.split('.'))) >= (0, 1, 9) and not rendered:
            return 'pending: rendered revision not acknowledged'
        health['plugin_render'] = rendered or 'legacy acknowledgement'
        if match[4] == 'ok':
            return 'active'
        if match[4] == 'missing' and restore:
            # Only on authenticated, recently acknowledged frames on the pinned
            # device with the exact installed APK. Never put credentials in argv.
            path = '/sdcard/Android/data/so.stencil.tern/files/g2-widget-relay.json'
            token = (SECRET / 'tern-g2-widget-push').read_text().strip()
            if not re.fullmatch(r'[a-zA-Z0-9_-]{32,128}', token):
                raise RuntimeError('invalid relay push token')
            data = json.dumps({'url': config()['relay'] + '/push-notices', 'token': token}).encode()
            run(*device, 'shell', '-T', f'umask 077; set -C; cat > {path}.new && mv -n {path}.new {path}', data=data)
        return 'pending: waiting for confirmed phone relay delivery'
    return pending


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--status', action='store_true')
    args = parser.parse_args()
    if Path.cwd() != ROOT or run('git', 'branch', '--show-current') != 'main' or run('git', 'status', '--porcelain'):
        raise RuntimeError('requires clean Tern primary@main')
    sha = run('git', 'rev-parse', 'HEAD')
    if sha != os.environ.get('WT_DEPLOY_FULL_SHA', sha) or sha != run('git', 'rev-parse', 'origin/main'):
        raise RuntimeError('integrated SHA mismatch')
    os.umask(0o077)
    if args.status:
        lock_file = STATE / 'lock'
        if lock_file.exists():
            with lock_file.open('r') as lock:
                fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
                return release(sha, os.environ.get('WT_PREV_SHA', sha), True)
        return release(sha, os.environ.get('WT_PREV_SHA', sha), True)
    STATE.mkdir(mode=0o700, exist_ok=True)
    with (STATE / 'lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return release(sha, os.environ.get('WT_PREV_SHA', sha), False)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (RuntimeError, OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
