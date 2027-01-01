"""Personal Tern delivery. Run only from the clean, integrated primary checkout."""
from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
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


def run(*args, cwd=ROOT, data=None, env=None):
    result = subprocess.run(args, cwd=cwd, input=data, capture_output=True, env=env)
    if result.returncode:
        # Hub diagnostics may include the signed download URL or relay path.
        raise RuntimeError(f'{Path(args[0]).name} {args[1]} failed ({result.returncode})')
    return result.stdout.decode().strip()


def digest(file):
    with file.open('rb') as src:
        return hashlib.file_digest(src, 'sha256').hexdigest()


def save(file, value):
    tmp = file.with_suffix('.new')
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


def adb_device():
    devices = []
    for row in run('adb', 'devices', '-l').splitlines()[1:]:
        fields = row.split()
        if len(fields) < 2 or fields[1] != 'device' or 'model:' + config()['model'] not in fields:
            continue
        serial = fields[0]
        if ':' in serial or serial.startswith('emulator-'):
            continue
        device = ['adb', '-s', serial]
        identity = run(*device, 'shell', 'getprop ro.serialno')
        if identity and hashlib.sha256(identity.encode()).hexdigest() == config()['device_sha256']:
            devices.append(device)
    return devices[0] if devices else None


def identity(dump):
    def field(pattern):
        match = re.search(pattern, dump, re.M)
        if not match:
            raise RuntimeError('incomplete installed package identity')
        return match[1].strip()
    return field(r'^\s*(?:appId|userId)=(\d+)'), field(r'^\s*firstInstallTime=(.+)$')


def certificate(apk):
    sdk = Path(os.environ.get('ANDROID_HOME', HOME / 'Android/Sdk'))
    signer = max((sdk / 'build-tools').glob('*/apksigner'), key=lambda p: tuple(map(int, p.parent.name.split('.'))))
    text = run(signer, 'verify', '--print-certs', apk)
    sha = re.findall(r'Signer #\d+ certificate SHA-256 digest: ([a-f0-9]{64})', text)
    if len(sha) != 1:
        raise RuntimeError('ambiguous APK signer')
    return sha[0]


def apk_path(device):
    path = run(*device, 'shell', 'pm path ' + PKG).removeprefix('package:')
    if not re.fullmatch(r'/data/app/[\w=~+./-]+/base.apk', path):
        raise RuntimeError('expected existing single Tern APK')
    return path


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
    if old != wanted:
        if status_only:
            return 'pending: install Android'
        backup = STATE / (old + '.apk')
        if not backup.exists() or digest(backup) != old:
            run(*device, 'pull', apk_path(device), backup)
        if digest(backup) != old or certificate(backup) != certificate(apk):
            raise RuntimeError('APK signature or backup mismatch; never uninstall')
        if 'mWakefulness=Awake' not in shell('dumpsys power'):
            return 'pending: wake POCO'
        autostart = '10008): allow' in shell('appops get ' + PKG + ' 10008')
        battery = ',' + PKG + ',' in shell('dumpsys deviceidle whitelist')
        result = subprocess.run([*device, 'install', '--no-incremental', '-r', str(apk)], capture_output=True)
        if b'INSTALL_FAILED_USER_RESTRICTED' in result.stdout + result.stderr:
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


def desktop_active():
    roles = set()
    for exe in Path('/proc').glob('[0-9]*/exe'):
        try:
            if str(exe.readlink()).removesuffix(' (deleted)') != str(BIN):
                continue
            if not exe.samefile(BIN):
                return False
            args = (exe.parent / 'cmdline').read_bytes().split(b'\0')
            if args[1:3] == [b'remote', b'serve']:
                roles.add('remote')
            elif args[1:2] == [b'daemon']:
                roles.add('daemon')
            elif args[1:2] in ([b''], [b'window']):
                roles.add('gui')
        except OSError:
            continue
    return roles == {'gui', 'daemon', 'remote'} and run('systemctl', '--user', 'is-active', 'tern-remote.service') == 'active'


def build(target, out):
    if target == 'desktop':
        subprocess.run(['tools/tern-cargo.sh', 'build-ship', '--stage', str(out)], check=True)
    elif target == 'android':
        # Elasticity belongs to the outer ship job. Nested guarded-run checks
        # the reservation and reuses its cgroup; it cannot request a ceiling.
        subprocess.run([GUARD, '--need', '12G', '--tasks', '512', '--wait', '60', '--', 'bash', 'tools/android/build.sh'], check=True)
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
    if state.get('sha') != sha:
        if status_only:
            raise RuntimeError('no receipt for this revision')
        base = state.get('sha', previous)
        paths = run('git', 'diff', '--name-only', '-z', base, sha).split('\0') if base and base != sha else []
        selected = targets(filter(None, paths)) if paths else {'desktop', 'android', 'even'}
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
        state = {'sha': sha, 'base': base, 'version': version, 'sources': sources, 'android_baseline': android,
                 'installed_collector': state.get('installed_collector'),
                 'status': {k: 'pending: build' for k in sorted(sources)}, 'artifacts': hashes}
        save(receipt, state)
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
        save(receipt, state)
    for k in stages:
        if not paths[k].exists() or artifacts.get(k) != digest(paths[k]):
            if status_only:
                raise RuntimeError(k + ' artifact missing or changed')
            state['sources'][k] = sha
            paths[k] = STATE / (sha + extensions[k])
            build(k, paths[k])
            artifacts[k] = digest(paths[k])
            stages[k] = 'pending: install'
            save(receipt, state)
    if 'desktop' in stages:
        if not status_only and (not BIN.exists() or digest(BIN) != artifacts['desktop']):
            new = BIN.with_suffix('.new')
            shutil.copyfile(paths['desktop'], new)
            new.chmod(0o755)
            new.replace(BIN)
        if not BIN.exists() or digest(BIN) != artifacts['desktop']:
            raise RuntimeError('desktop install mismatch')
        stages['desktop'] = 'active' if desktop_active() else 'pending: activate Tern and remote service'
        if tuple(map(int, version.split('.'))) >= (0, 1, 9):
            health['collector'] = collector_status(state, not status_only and stages['desktop'] == 'active')
            health['collector_delivery'] = 'pending: matching collector'
            if health['collector'] == 'installed':
                state['collector_sha256'] = digest(COLLECTOR)
                state['installed_collector'] = state['collector_sha256']
                health['collector_delivery'] = collector_delivery(state['collector_sha256'])
        save(receipt, state)
    device = adb_device() if stages.keys() & {'android', 'even'} else None
    if 'android' in stages:
        if not device:
            stages['android'] = 'pending: connect POCO'
        else:
            stages['android'] = install_android(device, paths['android'], status_only)
            if stages['android'] in ('running', 'pending: open Tern on POCO'):
                state['android_baseline'] = [state['sources']['android'], artifacts['android']]
        save(receipt, state)
    if 'even' in stages:
        if 'android' in stages and stages['android'] not in ('running', 'pending: open Tern on POCO'):
            stages['even'] = 'pending: Android activation before promotion'
        else:
            if not status_only:
                state.pop('verified_beta', None)
                save(receipt, state)
                publish(paths['even'], version)
                state['verified_beta'] = artifacts['even']
                save(receipt, state)
            if state.get('verified_beta') != artifacts['even']:
                raise RuntimeError('no confirmed upload for this artifact')
            if 'beta' not in builds().get(version, []):
                raise RuntimeError('expected Beta not published; resume with --prod --deploy-only')
            stages['even'] = 'pending: Update / Open Tern in Even App'
            if device:
                stages['even'] = plugin_status(device, version, not status_only and stages.get('android') == 'running', health)
        save(receipt, state)
    print(json.dumps(state, ensure_ascii=False))
    if 'android' in stages and stages['android'] not in ('running', 'pending: open Tern on POCO'):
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
    STATE.mkdir(mode=0o700, exist_ok=True)
    with (STATE / 'lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return release(sha, os.environ.get('WT_PREV_SHA', sha), args.status)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (RuntimeError, OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
