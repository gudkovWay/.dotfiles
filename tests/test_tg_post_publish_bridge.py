"""The compatibility CLI must not invent a verified route or a successful send."""
import contextlib
import io
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "config/tern/plugins/tg-post/scripts"))
import publish_bridge as bridge


class TestTgPostPublishBridge(unittest.TestCase):
    def setUp(self):
        self.args = ["--file", "draft with spaces.tg.json"]
        self.send = self.args + ["--send", "--expected-revision", "post-a",
                                 "--expected-delivery-revision", "target-a", "--operation-id", "op-a"]
        self.receipt = dict(protocol=1, ok=True, status="sent", revision="post-a",
                            delivery_revision="target-a", operation_id="op-a", chat_id=101,
                            topic_id=42, message_id=7, url=None, structural_diff={"status": "different"})

    def run_cli(self, args, reply, status=0):
        with patch.object(bridge.subprocess, "run", return_value=subprocess.CompletedProcess(
                [], status, json.dumps(reply))) as run, contextlib.redirect_stdout(io.StringIO()) as out:
            rc = bridge.main(args)
            result = json.loads(out.getvalue())
        run.assert_called_once()
        self.assertEqual(rc, 0 if result["ok"] else 1)
        cmd = run.call_args.args[0]
        self.assertEqual(cmd, [str(run.call_args.kwargs["cwd"] / ".venv/bin/python"), "-m", "remote.rich_post_cli"])
        return json.loads(run.call_args.kwargs["input"]), result

    def test_default_dry_run_and_explicit_overrides(self):
        dry = {**self.receipt, "status": "dry-run", "destination": {"chat_id": 101}}
        req, result = self.run_cli(self.args + ["--project", "posts", "--topic-title", "Обзоры"], dry)
        self.assertEqual(req, {"protocol": 1, "op": "dry_run", "source_path": str(Path(self.args[1]).resolve()),
                               "overrides": {"project": "posts", "topic_title": "Обзоры"}})
        self.assertEqual(result, {"ok": True, "mode": "dry-run", "response": dry})

    def test_inspect_uses_the_canonical_preparer(self):
        data = dict(protocol=1, ok=True, op="prepare", meta={"silent": False}, metrics={"text_chars": 13},
                    dependencies=[{"kind": "sidecar", "path": "test.media.json"}])
        req, result = self.run_cli(self.args + ["--inspect-only"], data)
        self.assertEqual(req["op"], "prepare")
        self.assertEqual(result["sidecar"], "test.media.json")
        self.assertEqual(result["body_chars"], 13)
        self.assertFalse(result["meta"]["silent"])

    def test_each_confirmation_field_is_required_before_launch(self):
        for flag in ("--expected-revision", "--expected-delivery-revision", "--operation-id"):
            argv = self.send.copy()
            i = argv.index(flag)
            del argv[i:i + 2]
            with self.subTest(flag=flag), patch.object(bridge.subprocess, "run") as run, contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    bridge.main(argv)
                run.assert_not_called()

    def test_receipt_is_not_reclassified_when_structure_differs(self):
        req, result = self.run_cli(self.send, self.receipt)
        self.assertEqual(req["op"], "send")
        self.assertEqual(req["expected_revision"], "post-a")
        self.assertEqual(req["expected_delivery_revision"], "target-a")
        self.assertEqual(req["operation_id"], "op-a")
        self.assertNotIn("force_duplicate", req)
        self.assertEqual(result["response"], self.receipt)

    def test_no_success_or_retry_on_bad_receipt(self):
        for change in ({"operation_id": "other"}, {"delivery_revision": "new"}, {"revision": "new"},
                       {"message_id": None}, {"protocol": 2}, {"status": "dry-run"}):
            with self.subTest(change=change):
                _, result = self.run_cli(self.send, {**self.receipt, **change})
                self.assertEqual(result["code"], "DELIVERY_UNKNOWN")
        with patch.object(bridge.subprocess, "run", side_effect=subprocess.TimeoutExpired([], 205)) as run:
            self.assertEqual(bridge.invoke(bridge.request(self.send))["code"], "DELIVERY_UNKNOWN")
            run.assert_called_once()

    def test_rejections_stay_machine_readable(self):
        for code in ("ROUTE_STALE", "ALREADY_SENT", "DELIVERY_UNKNOWN", "REVISION_MISMATCH"):
            response = dict(protocol=1, ok=False, code=code, error="Check history", diagnostics=[])
            _, result = self.run_cli(self.send, response, 1)
            self.assertEqual(result, response)


if __name__ == "__main__":
    unittest.main()
