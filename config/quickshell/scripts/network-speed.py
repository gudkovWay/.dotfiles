#!/usr/bin/env python3
"""Measure internet throughput with Speedtest or Yandex Internetometer."""

import json
import os
import shutil
import subprocess
import sys


def curl(args, payload=None, allow_timeout=False):
    result = subprocess.run(
        ["curl", "--silent", "--show-error", "--fail", "--location",
         "--connect-timeout", "10", "--max-time", "30"] + args,
        input=payload, capture_output=True,
    )
    if result.returncode and not (allow_timeout and result.returncode == 28):
        raise subprocess.CalledProcessError(result.returncode, result.args, result.stdout, result.stderr)
    return result.stdout


def measure(url, direction, payload=None):
    args = ["--output", "/dev/null", "--write-out", "%{speed_" + direction + "}"]
    if payload is not None:
        args += ["--data-binary", "@-"]
    speed = float(curl(args + [url], payload, allow_timeout=direction == "download")) * 8 / 1_000_000
    if speed <= 0:
        raise ValueError("No data transferred")
    return speed


try:
    provider = sys.argv[1] if len(sys.argv) > 1 else "speedtest"
    if provider == "speedtest":
        try:
            executable = shutil.which("speedtest-cli") or os.path.expanduser("~/.local/bin/speedtest-cli")
            result = subprocess.run([executable, "--secure", "--json"],
                                    capture_output=True, text=True, timeout=120, check=True)
        except FileNotFoundError:
            print(json.dumps({"error": "Install speedtest-cli"}))
            sys.exit(0)
        data = json.loads(result.stdout)
        print(json.dumps({"download": data["download"] / 1_000_000,
                          "upload": data["upload"] / 1_000_000}))
        sys.exit(0)
    if provider != "internetometer":
        raise ValueError("Unknown speed test service")
    probes = json.loads(curl(["https://yandex.ru/internet/api/v0/get-probes"]))
    download_url = next(p["url"] for p in probes["download"]["probes"] if "/50mb?" in p["url"])
    upload_url = next(p["postUrl"] for p in probes["upload"]["probes"] if p.get("postUrl") and not p.get("timeout"))
    download = measure(download_url, "download")
    upload = measure(upload_url, "upload", bytes(5_000_000))
    print(json.dumps({"download": download, "upload": upload}))
except (OSError, ValueError, KeyError, StopIteration, subprocess.SubprocessError) as error:
    print(str(error), file=sys.stderr)
    sys.exit(1)
