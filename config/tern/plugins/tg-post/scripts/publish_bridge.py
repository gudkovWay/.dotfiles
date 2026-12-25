#!/usr/bin/env python3
"""Compatibility adapter for --file callers. Tern itself speaks v1 directly."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys


def request(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file", required=True, type=Path)
    parser.add_argument("--project")
    parser.add_argument("--topic-title")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--inspect-only", action="store_true")
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--send", action="store_true")
    parser.add_argument("--expected-revision")
    parser.add_argument("--expected-delivery-revision")
    parser.add_argument("--operation-id")
    args = parser.parse_args(argv)
    options = vars(args)
    req = {
        "protocol": 1,
        "op": "prepare" if args.inspect_only else "send" if args.send else "dry_run",
        "source_path": str(args.file.expanduser().resolve()),
        "overrides": {k: options[k] for k in ("project", "topic_title") if options[k] is not None},
    }
    if args.send:
        for name in ("expected_revision", "expected_delivery_revision", "operation_id"):
            if not (options[name] or "").strip():
                parser.error("--send requires both revisions and operation ID from a verified dry-run")
            req[name] = options[name]
    return req


def invoke(req):
    root = Path(os.environ.get("REMOTE_AI_MANAGE_DIR") or "~/dev/qol/workflow/remote-ai-manage").expanduser()
    try:
        proc = subprocess.run(
            [str(root / ".venv/bin/python"), "-m", "remote.rich_post_cli"],
            cwd=root, input=json.dumps(req), capture_output=True, text=True, timeout=205,
        )
        data = json.loads(proc.stdout)
        if not isinstance(data, dict) or data.get("protocol") != 1 or type(data.get("ok")) is not bool:
            raise ValueError("Invalid CLI response")
        if not data["ok"]:
            return data
        if proc.returncode or data.get("error"):
            raise ValueError("Inconsistent CLI response")
        if req["op"] == "prepare":
            if data.get("op") != "prepare" or not isinstance(data.get("meta"), dict):
                raise ValueError("Missing prepared post")
            return {**data, "body_chars": data["metrics"]["text_chars"],
                    "sidecar": next((d["path"] for d in data["dependencies"] if d["kind"] == "sidecar"), None)}
        if req["op"] == "send":
            if (data.get("status") != "sent" or not data.get("message_id") or not data.get("chat_id")
                    or data.get("operation_id") != req["operation_id"]
                    or data.get("revision") != req["expected_revision"]
                    or data.get("delivery_revision") != req["expected_delivery_revision"]):
                raise ValueError("Missing or mismatched receipt")
        elif data.get("status") != "dry-run" or not all(data.get(k) for k in (
                "revision", "delivery_revision", "operation_id", "destination")):
            raise ValueError("Unverified dry-run")
        return {"ok": True, "mode": "send" if req["op"] == "send" else "dry-run", "response": data}
    except (OSError, ValueError, TypeError, KeyError, subprocess.TimeoutExpired):
        if req["op"] == "send":
            return {"ok": False, "code": "DELIVERY_UNKNOWN", "operation_id": req["operation_id"],
                    "error": "Delivery unconfirmed. Check operation history; do not retry."}
        return {"ok": False, "code": "CLI_ERROR", "error": "Expected a remote.rich_post_cli v1 response"}


def main(argv=None):
    result = invoke(request(argv))
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
