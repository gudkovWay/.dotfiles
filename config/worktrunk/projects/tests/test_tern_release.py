import hashlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('tern_release', Path(__file__).resolve().parents[1] / 'tern_release.py')
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)

SIGNER_A = 'a' * 64
SIGNER_B = 'b' * 64
DEVICE_SERIAL = 'SERIAL123'
DEVICE_SHA = hashlib.sha256(DEVICE_SERIAL.encode()).hexdigest()


def make_meta(apk, version_code=101, version_name=None, package='so.stencil.tern', signer=SIGNER_A):
    return {
        'package': package,
        'version_code': version_code,
        'version_name': version_name or f'0.1.0-fork.{version_code}',
        'size': apk.stat().st_size,
        'sha256': r.digest(apk),
        'signer_sha256': signer,
    }


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.state = Path(directory.name)
        self.enterContext(patch.object(r, 'STATE', self.state))
        self.version_state = self.state / 'android-version.json'
        self.enterContext(patch.object(r, 'VERSION_STATE', self.version_state))
        self.package = self.state / 'app.ehpk'
        self.package.write_bytes(b'build')
        self.enterContext(patch.object(r, 'G2', self.state))
        r.save(self.state / 'app.json', {'version': '0.1.6'})

    def _base_config(self, **extra):
        cfg = {
            'model': 'TESTMODEL',
            'device_sha256': DEVICE_SHA,
            'tester_sha256': 'c' * 64,
            'install_identity': ['10420', '2026-12-20 10:00:00'],
            'apk_signer_sha256': SIGNER_A,
            'relay': 'https://example.invalid:8443/tern-g2',
        }
        cfg.update(extra)
        return cfg

    def test_android_build_keeps_guard_without_nested_expansion_and_passes_version_env(self):
        apk = self.state / 'target/android/Tern.apk'
        apk.parent.mkdir(parents=True)
        with r.ZipFile(apk, 'w') as out:
            out.writestr('AndroidManifest.xml', 'fixture')
        with patch.object(r, 'ROOT', self.state), \
                patch.object(r, 'config', return_value=self._base_config()), \
                patch.object(subprocess, 'run') as build:
            target = self.state / 'release.apk'
            r.build('android', target, android_version=(105, '0.1.0-fork.105'))
            build.assert_called_once()
            cmd = build.call_args.args[0]
            env = build.call_args.kwargs['env']
            self.assertEqual(
                cmd,
                [r.GUARD, '--need', '12G', '--tasks', '512', '--wait', '60', '--',
                 'bash', 'tools/android/build.sh', '--profile', 'local-release'],
            )
            self.assertEqual(env['TERN_ANDROID_VERSION_CODE'], '105')
            self.assertEqual(env['TERN_VERSION'], '0.1.0-fork.105')
            self.assertEqual(r.digest(target), r.digest(apk))

    def test_reserve_android_version_is_monotonic_independent_and_reused_for_same_sha(self):
        with patch.object(r, 'workspace_version', return_value='0.1.0'):
            vc1, vn1 = r.reserve_android_version('sha111')
            self.assertEqual((vc1, vn1), (101, '0.1.0-fork.101'))
            # Reused on retry / --deploy-only for the exact same revision
            self.assertEqual(r.reserve_android_version('sha111'), (101, '0.1.0-fork.101'))
            # Strictly increments for a new revision even if release.json is absent
            vc2, vn2 = r.reserve_android_version('sha222')
            self.assertEqual((vc2, vn2), (102, '0.1.0-fork.102'))
            self.assertTrue(self.version_state.exists())

    def test_verify_apk_offline_enforces_package_version_and_pinned_signer(self):
        apk = self.state / 'Tern.apk'
        apk.write_bytes(b'apk-bytes')
        badging = "package: name='so.stencil.tern' versionCode='105' versionName='0.1.0-fork.105'\n"
        with patch.object(r, 'config', return_value=self._base_config()), \
                patch.object(r, 'build_tools_dir', return_value=self.state):
            (self.state / 'aapt2').write_text('')
            with patch.object(r, 'run', return_value=badging), patch.object(r, 'certificate', return_value=SIGNER_A):
                meta = r.verify_apk_offline(apk, expected_version_code=105, require_monotonic=True)
                self.assertEqual(meta['version_code'], 105)
                self.assertEqual(meta['signer_sha256'], SIGNER_A)
                with self.assertRaisesRegex(RuntimeError, 'does not match expected'):
                    r.verify_apk_offline(apk, expected_version_code=106)
            with patch.object(r, 'run', return_value=badging), patch.object(r, 'certificate', return_value=SIGNER_B):
                with self.assertRaisesRegex(RuntimeError, 'signing certificate mismatch'):
                    r.verify_apk_offline(apk, expected_version_code=105)
            wrong_pkg = "package: name='com.evil.app' versionCode='105' versionName='0.1.0'\n"
            with patch.object(r, 'run', return_value=wrong_pkg), patch.object(r, 'certificate', return_value=SIGNER_A):
                with self.assertRaisesRegex(RuntimeError, 'unexpected APK package ID'):
                    r.verify_apk_offline(apk, expected_version_code=105)

    def test_adb_candidates_prioritizes_usb_over_wifi_and_never_auto_pairs(self):
        devices_out = '\n'.join([
            'List of devices attached',
            'emulator-5554 device product:sdk model:TESTMODEL',
            'adb-deadbeef._adb-tls-pairing._tcp device model:TESTMODEL',
            '198.51.100.42:35617 device product:test_prod model:TESTMODEL transport_id:3',
            'adb-abcd1234-xyz9._adb-tls-connect._tcp device product:test_prod model:TESTMODEL transport_id:2',
            'abcd1234 device usb:3-4 product:test_prod model:TESTMODEL transport_id:1',
        ])
        with patch.object(r, 'config', return_value=self._base_config()), \
                patch.object(r, 'run', side_effect=[devices_out, DEVICE_SERIAL, DEVICE_SERIAL, DEVICE_SERIAL]) as mock_run:
            candidates = r.adb_candidates(allow_connect=True)
            self.assertEqual(
                candidates,
                [
                    ('usb', ['adb', '-s', 'abcd1234']),
                    ('wifi', ['adb', '-s', '198.51.100.42:35617']),
                    ('wifi', ['adb', '-s', 'adb-abcd1234-xyz9._adb-tls-connect._tcp']),
                ],
            )
            # USB found -> mdns services never even queried
            self.assertFalse(any('mdns' in call.args for call in mock_run.call_args_list))

    def test_adb_candidates_mdns_connects_only_tls_connect_and_respects_read_only(self):
        empty_devices = 'List of devices attached\n'
        after_connect = (
            'List of devices attached\n'
            '198.51.100.42:35617 device product:test_prod model:TESTMODEL transport_id:4\n'
        )
        mdns_out = '\n'.join([
            'List of discovered mdns services',
            'adb-pair-1\t_adb-tls-pairing._tcp\t198.51.100.42:40001',
            'adb-conn-1\t_adb-tls-connect._tcp\t198.51.100.42:35617',
        ])
        with patch.object(r, 'config', return_value=self._base_config()), \
                patch.object(r, 'run', side_effect=[empty_devices, mdns_out, after_connect, DEVICE_SERIAL]), \
                patch.object(subprocess, 'run') as sub_run:
            candidates = r.adb_candidates(allow_connect=True)
            self.assertEqual(candidates, [('wifi', ['adb', '-s', '198.51.100.42:35617'])])
            sub_run.assert_called_once_with(['adb', 'connect', '198.51.100.42:35617'], capture_output=True, timeout=5)

        # Read-only mode (allow_connect=False) never calls adb connect or mdns
        with patch.object(r, 'config', return_value=self._base_config()), \
                patch.object(r, 'run', return_value=empty_devices), \
                patch.object(subprocess, 'run') as sub_run:
            self.assertEqual(r.adb_candidates(allow_connect=False), [])
            sub_run.assert_not_called()

    def test_status_cannot_promote_an_unverified_receipt(self):
        artifact = self.state / 'abc.ehpk'
        artifact.write_bytes(b'new')
        r.save(self.state / 'release.json', {'sha': 'abc', 'sources': {'even': 'abc'},
               'status': {'even': 'pending: install'}, 'artifacts': {'even': r.digest(artifact)}})
        with patch.object(r, 'adb_candidates', return_value=[('usb', ['adb'])]), \
                patch.object(r, 'builds', return_value={'0.1.6': ['beta']}), \
                patch.object(r, 'plugin_status', return_value='active'):
            with self.assertRaisesRegex(RuntimeError, 'no confirmed upload'):
                r.release('abc', 'abc', True)

    def test_unavailable_phone_without_ota_is_not_an_install(self):
        artifact = self.state / 'abc.apk'
        artifact.write_bytes(b'new')
        r.save(self.state / 'release.json', {'sha': 'abc', 'sources': {'android': 'abc'},
               'status': {'android': 'pending: install'}, 'artifacts': {'android': r.digest(artifact)}})
        with patch.object(r, 'config', return_value=self._base_config()), \
                patch.object(r, 'verify_apk_offline', return_value=make_meta(artifact)), \
                patch.object(r, 'adb_candidates', return_value=[]), \
                patch.object(r, 'build') as build:
            self.assertEqual(r.release('abc', 'abc', False), 4)
            build.assert_not_called()

    def test_ota_fallback_publishes_on_unavailable_sleeping_or_declined_and_blocks_even(self):
        apk = self.state / 'abc.apk'
        ehpk = self.state / 'abc.ehpk'
        apk.write_bytes(b'apk-new')
        ehpk.write_bytes(b'ehpk-new')
        ota_cfg = {'ssh_host': 'ota-host', 'remote_dir': '/var/www/tern-apk', 'keep_releases': 4}
        for scenario, candidates, install_ret in [
            ('unreachable', [], None),
            ('sleeping', [('wifi', ['adb', '-s', 'wifi:1'])], 'pending: wake POCO'),
            ('locked', [('wifi', ['adb', '-s', 'wifi:1'])], 'pending: unlock POCO'),
            ('declined', [('usb', ['adb', '-s', 'usb1'])], 'pending: confirm installation on POCO'),
        ]:
            with self.subTest(scenario=scenario):
                r.save(self.state / 'release.json', {
                    'sha': 'abc',
                    'sources': {'android': 'abc', 'even': 'abc'},
                    'status': {'android': 'pending: install', 'even': 'pending: install'},
                    'artifacts': {'android': r.digest(apk), 'even': r.digest(ehpk)},
                })
                pub_result = {
                    'transport': 'ota',
                    'published': True,
                    'version_code': 105,
                    'version_name': '0.1.0-fork.105',
                    'sha256': r.digest(apk),
                    'size': apk.stat().st_size,
                    'published_at': '2027-01-02T17:00:00Z',
                }
                with patch.object(r, 'config', return_value=self._base_config(ota=ota_cfg)), \
                        patch.object(r, 'verify_apk_offline', return_value=make_meta(apk, version_code=105)), \
                        patch.object(r, 'adb_candidates', return_value=candidates), \
                        patch.object(r, 'install_android', return_value=install_ret), \
                        patch.object(r, 'publish_android', return_value=pub_result) as pub_android, \
                        patch.object(r, 'publish') as pub_even, \
                        patch.object(r, 'check_testers'), \
                        patch.object(r, 'check_relay', return_value='ok'), \
                        patch.object(subprocess, 'run'):
                    self.assertEqual(r.release('abc', 'abc', False), 0)
                    pub_android.assert_called_once_with(apk, 'abc', expected_version_code=105)
                    pub_even.assert_not_called()
                    saved = json.loads((self.state / 'release.json').read_text())
                    self.assertEqual(saved['status']['android'], 'pending: install in Tern Mobile')
                    self.assertEqual(saved['status']['even'], 'pending: Android activation before promotion')
                    self.assertEqual(saved['android_delivery']['transport'], 'ota')
                    self.assertTrue(saved['android_delivery']['published'])
                    self.assertEqual(saved['android_delivery']['version_code'], 105)
                    # --status stays read-only and returns 3 (pending activation)
                    before_bytes = (self.state / 'release.json').read_bytes()
                    pub_android.reset_mock()
                    self.assertEqual(r.release('abc', 'abc', True), 3)
                    pub_android.assert_not_called()
                    self.assertEqual((self.state / 'release.json').read_bytes(), before_bytes)
                # Once installed on device, fallback_reason is cleared from android_delivery
                with patch.object(r, 'config', return_value=self._base_config(ota=ota_cfg)), \
                        patch.object(r, 'verify_apk_offline', return_value=make_meta(apk, version_code=105)), \
                        patch.object(r, 'adb_candidates', return_value=[('usb', ['adb', '-s', 'usb1'])]), \
                        patch.object(r, 'install_android', return_value='running'), \
                        patch.object(r, 'publish'), \
                        patch.object(r, 'builds', return_value={'0.1.6': ['beta']}), \
                        patch.object(r, 'plugin_status', return_value='active'), \
                        patch.object(r, 'check_testers'), \
                        patch.object(r, 'check_relay', return_value='ok'), \
                        patch.object(subprocess, 'run'):
                    self.assertEqual(r.release('abc', 'abc', False), 0)
                    saved_after = json.loads((self.state / 'release.json').read_text())
                    self.assertEqual(saved_after['android_delivery']['transport'], 'usb')
                    self.assertNotIn('fallback_reason', saved_after['android_delivery'])

    def test_signer_mismatch_stops_hard_and_never_falls_back_to_ota(self):
        apk = self.state / 'abc.apk'
        apk.write_bytes(b'tampered-apk')
        ota_cfg = {'ssh_host': 'ota-host', 'remote_dir': '/var/www/tern-apk', 'keep_releases': 4}
        r.save(self.state / 'release.json', {
            'sha': 'abc',
            'sources': {'android': 'abc'},
            'status': {'android': 'pending: install'},
            'artifacts': {'android': r.digest(apk)},
        })
        with patch.object(r, 'config', return_value=self._base_config(ota=ota_cfg)), \
                patch.object(r, 'inspect_apk', return_value=make_meta(apk, version_code=105)), \
                patch.object(r, 'certificate', return_value=SIGNER_B), \
                patch.object(r, 'adb_candidates', return_value=[]), \
                patch.object(r, 'publish_android') as pub_android:
            with self.assertRaisesRegex(RuntimeError, 'signing certificate mismatch'):
                r.release('abc', 'abc', False)
            pub_android.assert_not_called()

    def test_publish_android_verifies_remote_sha_atomically_swaps_and_prunes(self):
        apk = self.state / 'Tern.apk'
        apk.write_bytes(b'signed-apk-content')
        apk_sha = r.digest(apk)
        ota_cfg = {'ssh_host': 'ota-host', 'remote_dir': '/var/www/tern-apk', 'keep_releases': 3}
        calls = []
        uploaded_manifest = {}

        def fake_subproc(cmd, input=None, stdin=None, capture_output=True):
            remote_cmd = cmd[-1]
            calls.append(remote_cmd)
            if remote_cmd.startswith('if [ -f'):
                return subprocess.CompletedProcess(cmd, 0, b'', b'')
            if 'cat >' in remote_cmd and '.Tern.apk.' in remote_cmd:
                self.assertEqual(stdin.read(), b'signed-apk-content')
                return subprocess.CompletedProcess(cmd, 0, b'', b'')
            if remote_cmd.startswith('sha256sum') and '.Tern.apk.' in remote_cmd:
                return subprocess.CompletedProcess(cmd, 0, f'{apk_sha}  /var/www/tern-apk/tmp\n'.encode(), b'')
            if 'cat >' in remote_cmd and '.latest.json.' in remote_cmd:
                uploaded_manifest['raw'] = input
                uploaded_manifest['data'] = json.loads(input.decode())
                return subprocess.CompletedProcess(cmd, 0, b'', b'')
            if remote_cmd.startswith('sha256sum') and '.latest.json.' in remote_cmd:
                msha = hashlib.sha256(uploaded_manifest['raw']).hexdigest()
                return subprocess.CompletedProcess(cmd, 0, f'{msha}  /var/www/tern-apk/tmp\n'.encode(), b'')
            if remote_cmd.startswith('ls -1'):
                return subprocess.CompletedProcess(cmd, 0, b'101\n102\n103\n104\n105\nREADME\n', b'')
            return subprocess.CompletedProcess(cmd, 0, b'', b'')

        with patch.object(r, 'config', return_value=self._base_config(ota=ota_cfg)), \
                patch.object(r, 'verify_apk_offline', return_value=make_meta(apk, version_code=105)), \
                patch.object(subprocess, 'run', side_effect=fake_subproc):
            res = r.publish_android(apk, 'deadbeef' * 5, expected_version_code=105)

        self.assertEqual(res['transport'], 'ota')
        self.assertTrue(res['published'])
        self.assertEqual(res['version_code'], 105)
        m = uploaded_manifest['data']
        self.assertEqual(m['schema'], 1)
        self.assertEqual(m['package'], 'so.stencil.tern')
        self.assertEqual(m['versionCode'], 105)
        self.assertEqual(m['versionName'], '0.1.0-fork.105')
        self.assertEqual(m['commit'], 'deadbeef' * 5)
        self.assertEqual(m['size'], len(b'signed-apk-content'))
        self.assertEqual(m['sha256'], apk_sha)
        self.assertEqual(m['apkPath'], 'releases/105/Tern.apk')
        self.assertTrue(m['publishedAt'].endswith('Z'))
        # Verified atomic swaps and pruning of 101 & 102 (keeping 3 newest: 105, 104, 103)
        self.assertTrue(any('mv -f' in c and '/releases/105/Tern.apk' in c for c in calls))
        self.assertTrue(any('mv -f' in c and '/latest.json' in c for c in calls))
        prune_cmds = [c for c in calls if c.startswith('rm -rf --')]
        self.assertEqual(len(prune_cmds), 1)
        self.assertIn('/releases/101', prune_cmds[0])
        self.assertIn('/releases/102', prune_cmds[0])
        self.assertNotIn('/releases/103', prune_cmds[0])
        self.assertNotIn('README', prune_cmds[0])

    def test_publish_android_aborts_on_remote_sha_mismatch(self):
        apk = self.state / 'Tern.apk'
        apk.write_bytes(b'signed-apk-content')
        ota_cfg = {'ssh_host': 'ota-host', 'remote_dir': '/var/www/tern-apk', 'keep_releases': 4}
        calls = []

        def fake_subproc(cmd, input=None, stdin=None, capture_output=True):
            remote_cmd = cmd[-1]
            calls.append(remote_cmd)
            if remote_cmd.startswith('if [ -f'):
                return subprocess.CompletedProcess(cmd, 0, b'', b'')
            if remote_cmd.startswith('sha256sum'):
                return subprocess.CompletedProcess(cmd, 0, f'{"0" * 64}  tmp\n'.encode(), b'')
            return subprocess.CompletedProcess(cmd, 0, b'', b'')

        with patch.object(r, 'config', return_value=self._base_config(ota=ota_cfg)), \
                patch.object(r, 'verify_apk_offline', return_value=make_meta(apk, version_code=105)), \
                patch.object(subprocess, 'run', side_effect=fake_subproc):
            with self.assertRaisesRegex(RuntimeError, 'remote APK SHA-256 mismatch'):
                r.publish_android(apk, 'deadbeef' * 5, expected_version_code=105)
        self.assertTrue(any(c.startswith('rm -f') for c in calls))
        self.assertFalse(any('/latest.json' in c for c in calls))

    def test_intervening_change_carries_android_prerequisite_and_reuses_bytes(self):
        apk, package = self.state / 'abc.apk', self.state / 'abc.ehpk'
        apk.write_bytes(b'android')
        package.write_bytes(b'even')
        r.save(self.state / 'release.json', {'sha': 'abc', 'sources': {'android': 'abc', 'even': 'abc'},
               'android_baseline': ['abc', r.digest(apk)],
               'status': {'android': 'running', 'even': 'pending: Update'},
               'artifacts': {'android': r.digest(apk), 'even': r.digest(package)}})
        with patch.object(r, 'config', return_value=self._base_config()), \
                patch.object(r, 'verify_apk_offline', return_value=make_meta(apk, version_code=101)), \
                patch.object(r, 'run', return_value='docs/note.md'), patch.object(subprocess, 'run'), \
                patch.object(r, 'check_testers'), patch.object(r, 'check_relay', return_value='ok'), \
                patch.object(r, 'publish'), patch.object(r, 'builds', return_value={'0.1.6': ['beta']}), \
                patch.object(r, 'adb_candidates', return_value=[('usb', ['adb'])]), \
                patch.object(r, 'install_android', return_value='running') as install, \
                patch.object(r, 'plugin_status', return_value='active') as plugin, \
                patch.object(r, 'build') as build:
            self.assertEqual(r.release('def', 'abc', False), 0)
            install.assert_called_once_with(['adb'], apk, False)
            plugin.assert_called_once_with(['adb'], '0.1.6', True, {
                'widget_schema': 'verified', 'collector_delivery': 'last service succeeded'})
            build.assert_not_called()

    def test_scope_and_activation_scope_classification(self):
        self.assertEqual(r.targets(['app/tern-g2/src/lens.ts']), {'even'})
        self.assertEqual(r.targets(['app/tern/src/view/g2/phone.rs']), {'android'})
        self.assertEqual(r.targets(['app/tern/src/daemon/server/pane.rs']), {'desktop'})
        self.assertEqual(r.targets(['lib/shared.rs']), {'desktop', 'android'})
        self.assertFalse(r.targets(['app/tern-g2/tests/pack.test.ts']))

        self.assertEqual(r.classify_activation_scope(['app/tern/src/view/chat.rs', 'lib/css/src/lib.rs']), 'gui_safe')
        self.assertEqual(r.classify_activation_scope(['app/tern/src/daemon/server/pane.rs']), 'daemon_required')
        self.assertEqual(r.classify_activation_scope(['app/tern/src/view/chat.rs', 'app/tern/src/session.rs']), 'daemon_required')
        self.assertEqual(r.classify_activation_scope(['app/tern/src/daemon/remote/serve.rs']), 'remote_required')
        self.assertEqual(r.classify_activation_scope(['app/tern/src/daemon/wire/frame.rs']), 'remote_required')
        self.assertEqual(r.classify_activation_scope(['Cargo.lock']), 'remote_required')
        self.assertEqual(r.classify_activation_scope([]), 'remote_required')

    def test_desktop_roles_separates_gui_daemon_and_remote(self):
        proc = self.state / 'proc'
        bin_path = self.state / 'tern'
        bin_path.write_bytes(b'new-bin')
        old_bin = self.state / 'tern (deleted)'
        old_bin.write_bytes(b'old-bin')

        def add_proc(pid, target, argv):
            pdir = proc / str(pid)
            pdir.mkdir(parents=True)
            (pdir / 'exe').symlink_to(target)
            (pdir / 'cmdline').write_bytes(b'\0'.join(a.encode() for a in argv) + b'\0')

        add_proc(100, bin_path, [str(bin_path)])
        add_proc(101, bin_path, [str(bin_path), 'daemon', '--socket'])
        add_proc(102, old_bin, [str(bin_path), 'remote', 'serve'])

        with patch.object(r, 'BIN', bin_path), \
                patch.object(r, '_systemd_remote_state', return_value=('active', 102)):
            roles = r.desktop_roles(proc_root=proc)
            self.assertEqual(roles, {'gui': 'active', 'daemon': 'active', 'remote': 'stale'})
            self.assertFalse(r.desktop_active(roles))
            self.assertEqual(r._desktop_status_text(roles), 'pending: activate remote (stale)')

        # Update remote to current binary
        (proc / '102/exe').unlink()
        (proc / '102/exe').symlink_to(bin_path)
        with patch.object(r, 'BIN', bin_path), \
                patch.object(r, '_systemd_remote_state', return_value=('active', 102)):
            roles = r.desktop_roles(proc_root=proc)
            self.assertEqual(roles, {'gui': 'active', 'daemon': 'active', 'remote': 'active'})
            self.assertTrue(r.desktop_active(roles))
            self.assertEqual(r._desktop_status_text(roles), 'active')

        # Flag-launched GUI (e.g. --dir /tmp or --after <pid>) counts as gui; acp/--version ignored
        proc_flags = self.state / 'proc_flags'
        def add_flag_proc(pid, target, argv):
            pdir = proc_flags / str(pid)
            pdir.mkdir(parents=True)
            (pdir / 'exe').symlink_to(target)
            (pdir / 'cmdline').write_bytes(b'\0'.join(a.encode() for a in argv) + b'\0')

        add_flag_proc(200, old_bin, [str(bin_path), '--dir', '/tmp'])
        add_flag_proc(201, bin_path, [str(bin_path), '--after', '99'])
        add_flag_proc(202, old_bin, [str(bin_path), 'acp', '--typed=agy'])
        add_flag_proc(203, old_bin, [str(bin_path), '--version'])
        add_flag_proc(204, bin_path, [str(bin_path), 'daemon'])
        add_flag_proc(205, bin_path, [str(bin_path), 'remote', 'serve'])

        with patch.object(r, 'BIN', bin_path), \
                patch.object(r, '_systemd_remote_state', return_value=('active', 205)):
            roles = r.desktop_roles(proc_root=proc_flags)
            self.assertEqual(roles, {'gui': 'stale', 'daemon': 'active', 'remote': 'active'})
        # Removing stale --dir GUI leaves active --after GUI (stale acp & --version stay ignored)
        (proc_flags / '200/exe').unlink()
        with patch.object(r, 'BIN', bin_path), \
                patch.object(r, '_systemd_remote_state', return_value=('active', 205)):
            roles = r.desktop_roles(proc_root=proc_flags)
            self.assertEqual(roles, {'gui': 'active', 'daemon': 'active', 'remote': 'active'})

    def test_pending_desktop_merges_activation_scope_monotonically(self):
        r.save(self.state / 'release.json', {
            'sha': 'abc',
            'sources': {'desktop': 'abc'},
            'artifacts': {'desktop': 'oldhash'},
            'status': {'desktop': 'pending: activate daemon (stale)'},
            'activation_scope': 'daemon_required',
        })
        def fake_build(k, out, **kw):
            out.write_bytes(b'desktop-v2' if k == 'desktop' else b'apk-v2')

        with patch.object(r, 'config', return_value=self._base_config()), \
                patch.object(r, 'run', return_value='app/tern/src/view/pane.rs'), \
                patch.object(r, 'BIN', self.state / 'live-tern'), \
                patch.object(r, 'build', side_effect=fake_build), \
                patch.object(r, 'verify_apk_offline', side_effect=lambda p, **kw: make_meta(p, version_code=101)), \
                patch.object(r, 'adb_candidates', return_value=[('usb', ['adb'])]), \
                patch.object(r, 'install_android', return_value='running'), \
                patch.object(r, 'desktop_roles', return_value={'gui': 'active', 'daemon': 'stale', 'remote': 'active'}):
            self.assertEqual(r.release('def', 'abc', False), 0)
            saved = json.loads((self.state / 'release.json').read_text())
            # Must stay daemon_required because daemon was still pending from previous release!
            self.assertEqual(saved['activation_scope'], 'daemon_required')
            self.assertEqual(saved['desktop_roles'], {'gui': 'active', 'daemon': 'stale', 'remote': 'active'})

        # Once desktop was active, a fresh GUI-only change resets activation_scope to gui_safe
        r.save(self.state / 'release.json', {
            'sha': 'def',
            'sources': {'desktop': 'def'},
            'artifacts': {'desktop': 'oldhash'},
            'status': {'desktop': 'active'},
            'activation_scope': 'daemon_required',
        })
        with patch.object(r, 'config', return_value=self._base_config()), \
                patch.object(r, 'run', return_value='app/tern/src/view/pane.rs'), \
                patch.object(r, 'BIN', self.state / 'live-tern'), \
                patch.object(r, 'build', side_effect=fake_build), \
                patch.object(r, 'verify_apk_offline', side_effect=lambda p, **kw: make_meta(p, version_code=102)), \
                patch.object(r, 'adb_candidates', return_value=[('usb', ['adb'])]), \
                patch.object(r, 'install_android', return_value='running'), \
                patch.object(r, 'desktop_roles', return_value={'gui': 'stale', 'daemon': 'active', 'remote': 'active'}):
            self.assertEqual(r.release('ghi', 'def', False), 0)
            saved = json.loads((self.state / 'release.json').read_text())
            self.assertEqual(saved['activation_scope'], 'gui_safe')
            self.assertEqual(saved['status']['desktop'], 'pending: activate gui (stale)')

    def test_resume_never_promotes_mismatched_package(self):
        with patch.object(r, 'check_testers'), patch.object(r, 'builds', return_value={'0.1.6': []}), \
                patch.object(r, 'run', side_effect=lambda *args, **kw: args[-1].write_bytes(b'other')), \
                patch.object(r, 'hub') as hub:
            with self.assertRaisesRegex(RuntimeError, 'immutable'):
                r.publish(self.package, '0.1.6')
            hub.assert_not_called()

    def test_resume_rechecks_already_promoted_bytes(self):
        with patch.object(r, 'check_testers'), patch.object(r, 'builds', return_value={'0.1.6': ['beta']}), \
                patch.object(r, 'run', side_effect=lambda *args, **kw: args[-1].write_bytes(b'build')), \
                patch.object(r, 'hub') as hub:
            r.publish(self.package, '0.1.6')
            hub.assert_not_called()

    def test_wrong_device_or_foreign_tester_is_not_a_target(self):
        with patch.object(r, 'config', return_value={'model': 'abc', 'device_sha256': 'wrong', 'tester_sha256': 'wrong'}), \
                patch.object(r, 'run', side_effect=['List of devices attached\nusb device model:abc', 'wrong']), \
                patch.object(r, 'hub', return_value={'package_id': r.APP, 'total': 1, 'testers': [{'email': 'other', 'status': 'Active'}]}):
            self.assertIsNone(r.adb_device(allow_connect=False))
            with self.assertRaisesRegex(RuntimeError, 'pinned owner'):
                r.check_testers()

    def test_activated_only_for_live_ack_of_target_and_relay(self):
        for ts, version, relay, active in [(99, '0.1.6', 'ok', True), (99, '0.1.5', 'ok', False),
                                           (99, '0.1.6', 'waiting', False), (75, '0.1.6', 'ok', False)]:
            with patch.object(r, 'run', side_effect=['42', f'{ts}.0 42 I TernRelease: g2={version} protocol=1 ready relay={relay}', '100']):
                self.assertEqual(r.plugin_status(['adb'], '0.1.6', False) == 'active', active)

    def test_pending_collector_delivery_survives_an_unrelated_revision(self):
        binary = self.state / 'abc.bin'
        binary.write_bytes(b'desktop')
        r.save(self.state / 'app.json', {'version': '0.1.9'})
        r.save(self.state / 'release.json', {
            'sha': 'abc', 'sources': {'desktop': 'abc'}, 'artifacts': {'desktop': r.digest(binary)},
            'status': {'desktop': 'active'}, 'health': {'collector_delivery': 'pending: fresh collector delivery'}})
        delivery = self.state / 'delivery.json'
        all_active = {'gui': 'active', 'daemon': 'active', 'remote': 'active'}
        with (patch.object(r, 'run', return_value='docs/note.md'), patch.object(r, 'BIN', binary),
              patch.object(r, 'desktop_roles', return_value=all_active), patch.object(r, 'COLLECTOR', r.WIDGET),
              patch.object(r, 'DELIVERY', delivery)):
            self.assertEqual(r.release('def', 'abc', False), 0)
            self.assertEqual(r.release('def', 'abc', True), 3)
            r.save(delivery, {'sha256': r.digest(r.WIDGET), 'accepted': r.time.time()})
            self.assertEqual(r.release('def', 'abc', True), 0)

    def test_collector_delivery_requires_fresh_matching_bytes(self):
        path = self.state / 'delivery.json'
        with patch.object(r, 'DELIVERY', path), patch.object(r.time, 'time', return_value=200):
            self.assertTrue(r.collector_delivery('abc').startswith('pending:'))
            for build, timestamp in [('old', 199), ('abc', 201), ('abc', 10)]:
                r.save(path, {'sha256': build, 'accepted': timestamp})
                self.assertTrue(r.collector_delivery('abc').startswith('pending:'))
            r.save(path, {'sha256': 'abc', 'accepted': 199})
            self.assertEqual(r.collector_delivery('abc'), 'relay accepted current collector')

    def test_render_and_relay_are_independent_observations(self):
        for rev, relay, active in [(0, 'ok', False), (3, 'waiting', False), (7, 'ok', True)]:
            evidence = {}
            row = f'99.0 42 I TernRelease: g2=0.1.9 protocol=1 ready rendered={rev} relay={relay}'
            with patch.object(r, 'run', side_effect=['42', row, '100']):
                self.assertEqual(r.plugin_status(['adb'], '0.1.9', False, evidence) == 'active', active)
            self.assertEqual(evidence['phone_relay'], relay)
            self.assertEqual(evidence['plugin_render'], rev or 'unverified')

    def test_collector_replacement_requires_activation_and_known_bytes(self):
        collector = self.state / 'collector'
        collector.write_bytes(b'original')
        state = {'installed_collector': r.digest(collector)}
        with patch.object(r, 'COLLECTOR', collector):
            self.assertTrue(r.collector_status(state, False).startswith('pending:'))
            self.assertEqual(collector.read_bytes(), b'original')
            self.assertEqual(r.collector_status(state, True), 'installed')
            self.assertEqual(r.digest(collector), r.digest(r.WIDGET))
            collector.write_bytes(b'owner change')
            with self.assertRaisesRegex(RuntimeError, 'outside release'):
                r.collector_status(state, True)
            self.assertEqual(collector.read_bytes(), b'owner change')

    def test_signer_mismatch_stops_before_install(self):
        old = self.state / 'previous'
        old.write_bytes(b'old')
        sha = r.digest(old)
        old.rename(self.state / (sha + '.apk'))
        with patch.object(r, 'config', return_value={'install_identity': ['1', 'date']}), \
                patch.object(r, 'run', side_effect=['appId=1\nfirstInstallTime=date', 'package:/data/app/id/base.apk', sha]), \
                patch.object(r, 'certificate', side_effect=['old', 'new']), patch.object(subprocess, 'run') as install:
            with self.assertRaisesRegex(RuntimeError, 'signature'):
                r.install_android(['adb'], self.package)
            install.assert_not_called()

    def test_locked_screen_returns_pending_unlock_without_installing(self):
        old = self.state / 'previous'
        old.write_bytes(b'old')
        sha = r.digest(old)
        old.rename(self.state / (sha + '.apk'))
        locked_dump = 'mWakefulness=Awake\n---POLICY---\n  KeyguardServiceDelegate\n    showing=true\n'
        with patch.object(r, 'config', return_value={'install_identity': ['1', 'date']}), \
                patch.object(r, 'run', side_effect=['appId=1\nfirstInstallTime=date', 'package:/data/app/id/base.apk', sha, locked_dump]), \
                patch.object(r, 'certificate', return_value='same'), patch.object(subprocess, 'run') as install:
            self.assertEqual(r.install_android(['adb'], self.package), 'pending: unlock POCO')
            install.assert_not_called()

    def test_only_in_place_install_and_no_retry_on_restriction(self):
        old = self.state / 'previous'
        old.write_bytes(b'old')
        sha = r.digest(old)
        old.rename(self.state / (sha + '.apk'))
        with patch.object(r, 'config', return_value={'install_identity': ['1', 'date']}), \
                patch.object(r, 'run', side_effect=['appId=1\nfirstInstallTime=date', 'package:/data/app/id/base.apk', sha, 'mWakefulness=Awake', '', '']), \
                patch.object(r, 'certificate', return_value='same'), patch.object(subprocess, 'run') as install:
            install.return_value = subprocess.CompletedProcess([], 1, b'', b'INSTALL_FAILED_USER_RESTRICTED')
            self.assertIn('pending', r.install_android(['adb'], self.package))
            install.assert_called_once_with(['adb', 'install', '--no-incremental', '-r', str(self.package)], capture_output=True)
