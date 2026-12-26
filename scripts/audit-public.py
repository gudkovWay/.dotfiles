#!/usr/bin/env python3
"""Fail-closed generic leak & portability audit for public dotfiles.

Loads optional private/corporate regex patterns from `--denylist <file>` or
`DOTFILES_AUDIT_DENYLIST` (one regex per line, `#` comments ignored) so private
identifiers never live inside the public repository.
"""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parent.parent

GENERIC_CHECKS = {
    "hardcoded_home": re.compile(r"/home/(?!(?:user|sandbox)\b)[a-zA-Z0-9._-]+\b"),
    "personal_email": re.compile(r"[a-zA-Z0-9._%+-]+@(?:gmail|yandex|mail|proton)\.(?:com|ru|me)", re.I),
    "secret_literal": re.compile(
        r"\b(ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{15,}|lin_api_[A-Za-z0-9]{20,}|sk-[A-Za-z0-9_-]{20,}|AIza[0-9A-Za-z_-]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----)\b"
    ),
    "private_ip": re.compile(
        r"\b(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b"
    ),
}


def load_denylist(path: Path | None) -> dict[str, re.Pattern[str]]:
    if not path or not path.is_file():
        return {}
    patterns: dict[str, re.Pattern[str]] = {}
    for i, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        patterns[f"denylist_L{i}"] = re.compile(line, re.I)
    return patterns


def iter_files() -> list[str]:
    if (ROOT / ".git").exists():
        return subprocess.check_output(["git", "-C", str(ROOT), "ls-files"], text=True).splitlines()
    out = []
    for p in ROOT.rglob("*"):
        if p.is_file() and ".git" not in p.parts:
            out.append(str(p.relative_to(ROOT)))
    return sorted(out)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--denylist", help="path to private regex denylist file")
    args = ap.parse_args()
    deny_arg = args.denylist or os.environ.get("DOTFILES_AUDIT_DENYLIST")
    deny_path = Path(deny_arg).expanduser() if deny_arg else None
    checks = {**GENERIC_CHECKS, **load_denylist(deny_path)}
    failures: list[tuple[str, str, int]] = []
    for rel in iter_files():
        p = ROOT / rel
        if p.is_symlink():
            target = os.readlink(p)
            for name, rx in checks.items():
                if rx.search(target):
                    failures.append((f"symlink:{name}", rel, 1))
            continue
        if not p.is_file():
            continue
        data = p.read_bytes()
        if b"\x00" in data[:4096]:
            continue
        text = data.decode("utf-8", errors="ignore")
        for name, rx in checks.items():
            if rel == "scripts/audit-public.py" and name in ("hardcoded_home", "personal_email"):
                continue
            hits = rx.findall(text)
            if hits:
                failures.append((name, rel, len(hits)))
    if failures:
        print("AUDIT FAILED:")
        for name, rel, cnt in failures:
            print(f"  [{name}] {rel} ({cnt} hits)")
        return 1
    extra = f" (+{len(checks) - len(GENERIC_CHECKS)} denylist rules)" if len(checks) > len(GENERIC_CHECKS) else ""
    print(f"AUDIT PASSED: {len(iter_files())} files checked{extra}, 0 violations.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
