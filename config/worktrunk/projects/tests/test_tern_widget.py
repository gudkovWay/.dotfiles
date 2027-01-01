import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('tern_widget', Path(__file__).resolve().parents[1] / 'tern_widget.py')
w = importlib.util.module_from_spec(spec)
spec.loader.exec_module(w)


class WidgetTests(unittest.TestCase):
    def setUp(self):
        self.receipt = Path(self.enterContext(tempfile.TemporaryDirectory())) / 'delivery.json'
        self.enterContext(patch.object(w, 'RECEIPT', self.receipt))
        self.run = self.enterContext(patch.object(subprocess, 'run'))
        self.publish = self.enterContext(patch.object(w, 'publish'))
        self.enterContext(patch.object(w, 'get_cdx_pct', return_value=11))
        self.enterContext(patch.object(w, 'get_agy_pct', return_value=22))

    def test_outage_timeout_legacy_and_malformed_feeds_do_not_clear_the_widget(self):
        for fault in (subprocess.CalledProcessError(1, 'tern'), subprocess.TimeoutExpired('tern', 12)):
            self.run.side_effect = fault
            self.assertEqual(w.main([]), 1)
        self.run.side_effect = None
        for invalid in (b'bad', b'{}', b'{"version":1,"sessions":[]}',
                        b'{"version":1,"omp_count":0,"agy_count":0,"sessions":[{}]}'):
            self.run.return_value.stdout = invalid
            self.assertEqual(w.main([]), 1)
        self.publish.assert_not_called()
        self.assertFalse(self.receipt.exists())

    def test_live_idle_snapshot_can_clear_previous_rows(self):
        self.run.return_value.stdout = json.dumps(dict(version=1, sessions=[], omp_count=2, agy_count=0))
        self.assertEqual(w.main([]), 0)
        self.publish.assert_called_once_with(dict(sessions=[], omp_count=2, agy_count=0, cdx_pct=11, agy_pct=22))
        self.assertEqual(len(json.loads(self.receipt.read_text())['sha256']), 64)

    def test_only_the_public_projection_leaves_the_host(self):
        row = dict(id='1:2', status='waiting', state='waiting', harness='OMP', origin='owner',
                   turnStartedAt=12, stateSince=14, title='one\ntwo', activity='waiting', prompt='private')
        self.run.return_value.stdout = json.dumps(dict(version=1, sessions=[row], omp_count=1, agy_count=0))
        self.assertEqual(w.main([]), 0)
        actual = self.publish.call_args.args[0]['sessions'][0]
        self.assertNotIn('prompt', actual)
        self.assertEqual(actual['title'], 'one two')
        self.assertEqual(actual['turnStartedAt'], 12)
