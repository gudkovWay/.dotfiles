import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('tern_release', Path(__file__).resolve().parents[1] / 'tern_release.py')
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.state = Path(directory.name)
        self.enterContext(patch.object(r, 'STATE', self.state))
        self.package = self.state / 'app.ehpk'
        self.package.write_bytes(b'build')
        self.enterContext(patch.object(r, 'G2', self.state))
        r.save(self.state / 'app.json', {'version': '0.1.6'})

    def test_android_build_keeps_guard_without_nested_expansion(self):
        apk = self.state / 'target/android/Tern.apk'
        apk.parent.mkdir(parents=True)
        with r.ZipFile(apk, 'w') as out:
            out.writestr('AndroidManifest.xml', 'fixture')
        with patch.object(r, 'ROOT', self.state), patch.object(subprocess, 'run') as build:
            target = self.state / 'release.apk'
            r.build('android', target)
            build.assert_called_once_with([r.GUARD, '--need', '12G', '--tasks', '512',
                                           '--wait', '60', '--', 'bash', 'tools/android/build.sh'], check=True)
            self.assertEqual(r.digest(target), r.digest(apk))

    def test_status_cannot_promote_an_unverified_receipt(self):
        artifact = self.state / 'abc.ehpk'
        artifact.write_bytes(b'new')
        r.save(self.state / 'release.json', {'sha': 'abc', 'sources': {'even': 'abc'},
               'status': {'even': 'pending: install'}, 'artifacts': {'even': r.digest(artifact)}})
        with patch.object(r, 'adb_device', return_value=['adb']), patch.object(r, 'builds', return_value={'0.1.6': ['beta']}), \
                patch.object(r, 'plugin_status', return_value='active'):
            with self.assertRaisesRegex(RuntimeError, 'no confirmed upload'):
                r.release('abc', 'abc', True)

    def test_unavailable_phone_is_not_an_install(self):
        artifact = self.state / 'abc.apk'
        artifact.write_bytes(b'new')
        r.save(self.state / 'release.json', {'sha': 'abc', 'sources': {'android': 'abc'},
               'status': {'android': 'pending: install'}, 'artifacts': {'android': r.digest(artifact)}})
        with patch.object(r, 'adb_device', return_value=None), patch.object(r, 'build') as build:
            self.assertEqual(r.release('abc', 'abc', False), 4)
            build.assert_not_called()

    def test_intervening_change_carries_android_prerequisite_and_reuses_bytes(self):
        apk, package = self.state / 'abc.apk', self.state / 'abc.ehpk'
        apk.write_bytes(b'android')
        package.write_bytes(b'even')
        r.save(self.state / 'release.json', {'sha': 'abc', 'sources': {'android': 'abc', 'even': 'abc'},
               'android_baseline': ['abc', r.digest(apk)],
               'status': {'android': 'running', 'even': 'pending: Update'},
               'artifacts': {'android': r.digest(apk), 'even': r.digest(package)}})
        with patch.object(r, 'run', return_value='docs/note.md'), patch.object(subprocess, 'run'), \
                patch.object(r, 'check_testers'), patch.object(r, 'check_relay', return_value='ok'), \
                patch.object(r, 'publish'), patch.object(r, 'builds', return_value={'0.1.6': ['beta']}), \
                patch.object(r, 'adb_device', return_value=['adb']), patch.object(r, 'install_android', return_value='running') as install, \
                patch.object(r, 'plugin_status', return_value='active') as plugin, patch.object(r, 'build') as build:
            self.assertEqual(r.release('def', 'abc', False), 0)
            install.assert_called_once_with(['adb'], apk, False)
            plugin.assert_called_once_with(['adb'], '0.1.6', True, {
                'widget_schema': 'verified', 'collector_delivery': 'last service succeeded'})
            build.assert_not_called()

    def test_scope(self):
        self.assertEqual(r.targets(['app/tern-g2/src/lens.ts']), {'even'})
        self.assertEqual(r.targets(['app/tern/src/view/g2/phone.rs']), {'android'})
        self.assertEqual(r.targets(['app/tern/src/daemon/server/pane.rs']), {'desktop'})
        self.assertEqual(r.targets(['lib/shared.rs']), {'desktop', 'android'})
        self.assertFalse(r.targets(['app/tern-g2/tests/pack.test.ts']))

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
            self.assertIsNone(r.adb_device())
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
        with (patch.object(r, 'run', return_value='docs/note.md'), patch.object(r, 'BIN', binary),
              patch.object(r, 'desktop_active', return_value=True), patch.object(r, 'COLLECTOR', r.WIDGET),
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
