#!/usr/bin/env python3
"""Owner widget publisher. Only the host may classify agents and decisions."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.request

HOME = Path.home()
RUNTIME_DIR = Path(os.environ.get('XDG_RUNTIME_DIR', f'/run/user/{os.getuid()}'))
OMP_CACHE_FILE = RUNTIME_DIR / 'tern-g2-omp-usage-cache.json'
OMP_CACHE_TTL = 180
AGY_URL = 'http://127.0.0.1:9897/dashboard/data'
OMP_BIN = HOME / '.cache/.bun/bin/omp'
TERN_BIN = HOME / '.local/opt/tern-fork/tern'
RECEIPT = RUNTIME_DIR / 'tern-widget-delivery.json'


def clean_title(text: str, max_chars: int = 44) -> str:
    """Strip Nerd Font PUA glyphs, emoji, variation selectors, ZWJ, control chars."""
    out = []
    for ch in str(text or ""):
        cp = ord(ch)
        if cp < 0x20 or (0x7F <= cp <= 0x9F):
            out.append(" ")
            continue
        if (
            cp > 0xFFFF
            or (0xE000 <= cp <= 0xF8FF)
            or (0x2600 <= cp <= 0x27BF)
            or (0x2300 <= cp <= 0x23FF)
            or (0xFE00 <= cp <= 0xFE0F)
            or cp in (0x200D, 0x20E3, 0xFFFC, 0xFFFD)
        ):
            continue
        out.append(ch)
    return re.sub(r"\s+", " ", "".join(out)).strip()[:max_chars]


def get_cdx_pct() -> int | None:
    now = time.time()
    data = None
    try:
        if OMP_CACHE_FILE.exists() and (now - OMP_CACHE_FILE.stat().st_mtime) < OMP_CACHE_TTL:
            data = json.loads(OMP_CACHE_FILE.read_text(encoding="utf-8"))
    except Exception:
        data = None

    if data is None:
        env = dict(os.environ)
        env.pop("OMP_PROFILE", None)
        env.pop("PI_PROFILE", None)
        env["PI_CODING_AGENT_DIR"] = str(HOME / ".omp/agent")
        try:
            res = subprocess.run(
                [OMP_BIN, "usage", "--json"],
                capture_output=True,
                text=True,
                timeout=18,
                env=env,
            )
            if res.returncode == 0 and res.stdout.strip():
                data = json.loads(res.stdout)
                OMP_CACHE_FILE.write_text(json.dumps(data), encoding="utf-8")
                os.chmod(OMP_CACHE_FILE, 0o600)
        except Exception:
            try:
                if OMP_CACHE_FILE.exists():
                    data = json.loads(OMP_CACHE_FILE.read_text(encoding="utf-8"))
            except Exception:
                data = None

    if not isinstance(data, dict):
        return None
    best = None
    for rep in data.get("reports") or []:
        if not isinstance(rep, dict):
            continue
        prov = str(rep.get("provider") or "").lower()
        if "codex" not in prov and "openai" not in prov:
            continue
        for lim in rep.get("limits") or []:
            if not isinstance(lim, dict):
                continue
            lid = str(lim.get("id") or "").lower()
            lbl = str(lim.get("label") or "").lower()
            if any(k in lid or k in lbl for k in ("7d", "week", "7 days")):
                amt = lim.get("amount") or {}
                frac = amt.get("usedFraction")
                if frac is None and amt.get("used") is not None and amt.get("limit"):
                    frac = float(amt["used"]) / float(amt["limit"])
                if frac is not None:
                    pct = max(0, min(100, round(float(frac) * 100)))
                    best = pct if best is None else max(best, pct)
    return best


def get_agy_pct() -> int | None:
    try:
        with urllib.request.urlopen(AGY_URL, timeout=3) as resp:
            data = json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None
    accounts = data.get("accounts") if isinstance(data, dict) else None
    if not isinstance(accounts, list):
        return None
    best = None
    for acc in accounts:
        if not isinstance(acc, dict):
            continue
        prot = acc.get("quotaProtection") or acc.get("protected") or {}
        if isinstance(prot, dict):
            wk = prot.get("weekly") or prot.get("week")
            if isinstance(wk, dict):
                frac = wk.get("usedFraction")
                if frac is None and wk.get("remainingFraction") is not None:
                    frac = 1.0 - float(wk["remainingFraction"])
                if frac is not None:
                    pct = max(0, min(100, round(float(frac) * 100)))
                    best = pct if best is None else max(best, pct)
    return best


def snapshot():
    result = subprocess.run([TERN_BIN, 'inspect', 'sessions', '--json'],
                            capture_output=True, timeout=12, check=True)
    data = json.loads(result.stdout)
    if not isinstance(data, dict) or data.get('version') != 1 or not isinstance(data.get('sessions'), list):
        raise ValueError('incompatible session feed')
    if not all(type(data.get(k)) is int and data[k] >= 0 for k in ('omp_count', 'agy_count')):
        raise ValueError('missing count')
    rows = []
    for row in data['sessions']:
        if not isinstance(row, dict) or row.get('origin') not in ('owner', 'unknown') or \
                row.get('status') not in ('working', 'blocked', 'waiting') or row.get('harness') not in ('OMP', 'AGY'):
            raise ValueError('invalid session')
        item = {k: row[k] for k in ('id', 'harness', 'origin', 'status', 'state', 'turnStartedAt', 'stateSince')}
        item['title'] = clean_title(row['title'])
        item['activity'] = clean_title(row['activity'], 36)
        rows.append(item)
    return {'omp_count': data['omp_count'], 'agy_count': data['agy_count'], 'sessions': rows}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def publish(payload):
    base = json.loads((HOME / '.config/tern-release.json').read_text())['relay']
    if not re.fullmatch(r'https://[a-zA-Z0-9.-]+(?::[0-9]+)?/tern-g2', base):
        raise ValueError('invalid relay')
    token = (HOME / '.secrets/tern-g2-widget-push').read_text().strip()
    req = urllib.request.Request(base + '/push-desktop', json.dumps(payload).encode(), headers={
        'Content-Type': 'application/json; charset=utf-8', 'Authorization': 'Bearer ' + token,
    })
    with urllib.request.build_opener(NoRedirect()).open(req, timeout=8) as response:
        if not 200 <= response.status < 300:
            raise ValueError('push failed')


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument('--dry-run', action='store_true')
    args = parser.parse_args(argv)
    try:
        with Path(__file__).open('rb') as source:
            build = hashlib.file_digest(source, 'sha256').hexdigest()
        cdx, agy = get_cdx_pct(), get_agy_pct()
        data = snapshot()
        if not args.dry_run:
            publish(dict(data, cdx_pct=cdx, agy_pct=agy))
            staged = RECEIPT.with_suffix('.new')
            staged.write_text(json.dumps({'sha256': build, 'accepted': time.time()}))
            staged.replace(RECEIPT)
        print('sessions=live active=' + str(len(data['sessions'])) + (' dry-run' if args.dry_run else ' relay=accepted'))
        return 0
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError, AttributeError):
        print('sessions=unverified relay=unconfirmed', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
