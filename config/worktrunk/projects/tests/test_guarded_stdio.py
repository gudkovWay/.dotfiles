import json
from pathlib import Path
import signal
import subprocess
import sys
import unittest


ADAPTER = Path.home() / '.local/share/omp/mcp-servers/firefox-devtools/0.10.7/guarded-stdio.py'


class GuardedStdioTests(unittest.TestCase):
    def run_child(self, code, data=''):
        return subprocess.run([sys.executable, str(ADAPTER), sys.executable, '-c', code],
                              input=data, text=True, capture_output=True, timeout=10)

    def test_guard_diagnostics_move_to_stderr_without_changing_rpc_or_exit(self):
        rpc = {'jsonrpc': '2.0', 'id': 1, 'result': {'tools': []}}
        code = """import json,sys
request=json.loads(sys.stdin.readline())
print('guarded-run: cgroup caps verified; omp-heavy-job-fixture.scope',flush=True)
print(json.dumps({'event':'admitted','job_id':'omp-heavy-job-fixture.scope'}),flush=True)
print(json.dumps({'jsonrpc':'2.0','id':request['id'],'result':{'tools':[]}}),flush=True)
print('native server diagnostic',file=sys.stderr,flush=True)
sys.exit(7)
"""
        result = self.run_child(code, json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'}) + '\n')
        self.assertEqual(result.returncode, 7)
        self.assertEqual(json.loads(result.stdout), rpc)
        self.assertIn('guarded-run: cgroup caps verified', result.stderr)
        self.assertIn('"event": "admitted"', result.stderr)
        self.assertIn('native server diagnostic', result.stderr)

    def test_malformed_server_output_is_not_hidden(self):
        result = self.run_child("print('not JSON from server')")
        self.assertEqual(result.stdout, 'not JSON from server\n')
        self.assertEqual(result.stderr, '')

    def test_rpc_and_unrecognized_events_are_not_misclassified(self):
        rows = [{'jsonrpc': '2.0', 'method': 'notifications/message', 'event': 'admitted',
                 'job_id': 'omp-heavy-job-fixture.scope'},
                {'event': 'admitted', 'job_id': 'not-the-guard'},
                {'event': 'unrecognized', 'job_id': 'omp-heavy-job-fixture.scope'},
                {'event': [], 'job_id': 'omp-heavy-job-fixture.scope'}]
        result = self.run_child('import sys;sys.stdout.write(sys.stdin.read())',
                                ''.join(json.dumps(row) + '\n' for row in rows))
        self.assertEqual([json.loads(line) for line in result.stdout.splitlines()], rows)
        self.assertEqual(result.stderr, '')

    def test_sigterm_reaches_child_and_preserves_its_status(self):
        code = """import signal,sys
signal.signal(signal.SIGTERM,lambda *_:sys.exit(23))
print('READY',flush=True)
signal.pause()
"""
        process = subprocess.Popen([sys.executable, str(ADAPTER), sys.executable, '-c', code],
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   text=True)
        try:
            self.assertEqual(process.stdout.readline(), 'READY\n')
            process.send_signal(signal.SIGTERM)
            process.communicate(timeout=10)
            self.assertEqual(process.returncode, 23)
        finally:
            if process.poll() is None:
                process.terminate()
                process.communicate(timeout=10)


if __name__ == '__main__':
    unittest.main()
