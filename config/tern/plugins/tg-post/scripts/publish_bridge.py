#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Bridge between Tern's `tg-post` plugin and `remote-ai-manage` (`remote publish`).

Parses YAML frontmatter + optional `<file>.media.json` sidecar, strips frontmatter into
a clean temporary payload file, and invokes `remote publish` (default `--dry-run`;
`--send` ONLY when explicitly passed).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

REMOTE_AI_DIR = Path(
    os.environ.get("REMOTE_AI_MANAGE_DIR", str(Path.home() / "dev/qol/workflow/remote-ai-manage"))
).expanduser()


def _unquote(val: str) -> str:
    s = val.strip()
    if len(s) >= 2 and s[0] == s[-1] and s[0] in ("'", '"'):
        return s[1:-1]
    return s


def parse_frontmatter(raw: str, path: Path) -> tuple[dict[str, Any], str]:
    """Extract lightweight YAML frontmatter and return `(meta, clean_body)`."""
    meta: dict[str, Any] = {
        "project": "posts",
        "format": "html" if path.suffix.lower() in (".html", ".htm") else "markdown",
        "silent": True,
        "create_topic": False,
        "topic_title": None,
        "title": None,
        "media": {},
        "documents": {},
    }
    normalized = raw.replace("\r\n", "\n").replace("\r", "\n")
    if not normalized.startswith("---\n"):
        return meta, normalized

    lines = normalized.split("\n")
    close_idx = None
    for idx in range(1, len(lines)):
        if lines[idx] in ("---", "..."):
            close_idx = idx
            break
    if close_idx is None:
        return meta, normalized

    section: str | None = None
    for line in lines[1:close_idx]:
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(line) - len(line.lstrip(" \t"))
        if indent >= 2 and section:
            item = re.sub(r"^-\s+", "", stripped)
            m = re.match(r"^([A-Za-z0-9_-]+)\s*:\s*(.*)$", item)
            if m and m.group(2).strip():
                val = _unquote(re.sub(r"\s+#.*$", "", m.group(2)))
                if section in ("media", "photos", "tg_media"):
                    meta["media"][m.group(1)] = val
                elif section in ("documents", "docs"):
                    meta["documents"][m.group(1)] = val
        else:
            section = None
            m = re.match(r"^([A-Za-z0-9_-]+)\s*:\s*(.*)$", stripped)
            if not m:
                continue
            key = m.group(1).lower()
            val_raw = re.sub(r"\s+#.*$", "", m.group(2)).strip()
            if not val_raw:
                section = key
                continue
            val = _unquote(val_raw)
            if key == "project":
                meta["project"] = val
            elif key == "format":
                meta["format"] = "html" if val.lower() in ("html", "rich-html") else "markdown"
            elif key == "topic_title":
                meta["topic_title"] = val
            elif key == "title":
                meta["title"] = val
            elif key == "silent":
                meta["silent"] = val.lower() not in ("false", "0", "no")
            elif key == "create_topic":
                meta["create_topic"] = val.lower() in ("true", "1", "yes")

    body = "\n".join(lines[close_idx + 1 :]).lstrip("\n")
    return meta, body


def sidecar_candidates(path: Path) -> list[Path]:
    """Candidate sidecar media JSON paths next to a post file."""
    cands = [Path(str(path) + ".media.json")]
    stem = path.name
    for suffix in (".tg.md", ".tg.html", ".md", ".html"):
        if stem.endswith(suffix):
            base = stem[: -len(suffix)]
            cands.append(path.with_name(base + ".media.json"))
            break
    return cands


def merge_sidecar(meta: dict[str, Any], path: Path) -> Path | None:
    for cand in sidecar_candidates(path):
        if not cand.is_file():
            continue
        try:
            data = json.loads(cand.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if isinstance(data, list):
            for item in data:
                if isinstance(item, dict) and isinstance(item.get("id"), str) and isinstance(item.get("path"), str):
                    bucket = "documents" if str(item.get("type", "photo")).lower() == "document" else "media"
                    meta[bucket].setdefault(item["id"], item["path"])
        elif isinstance(data, dict):
            if isinstance(data.get("media"), dict):
                for k, v in data["media"].items():
                    if isinstance(k, str) and isinstance(v, str):
                        meta["media"].setdefault(k, v)
            if isinstance(data.get("documents"), dict):
                for k, v in data["documents"].items():
                    if isinstance(k, str) and isinstance(v, str):
                        meta["documents"].setdefault(k, v)
            for k, v in data.items():
                if isinstance(k, str) and isinstance(v, str):
                    meta["media"].setdefault(k, v)
        return cand
    return None


def resolve_media_path(base_dir: Path, raw_path: str) -> Path:
    p = Path(raw_path).expanduser()
    if not p.is_absolute():
        p = base_dir / p
    return p.resolve()


def build_publish_argv(
    source_path: Path,
    clean_file: Path,
    meta: dict[str, Any],
    *,
    send: bool = False,
    project_override: str | None = None,
    topic_title_override: str | None = None,
) -> list[str]:
    project = (project_override or meta.get("project") or "posts").strip()
    base_dir = source_path.parent
    argv = [
        "uv",
        "--directory",
        str(REMOTE_AI_DIR),
        "run",
        "python",
        "-m",
        "remote",
        "publish",
        "--project",
        project,
        "--file",
        str(clean_file),
    ]
    if meta.get("format") == "html":
        argv.append("--html")
    for mid, mpath in sorted(meta.get("media", {}).items()):
        resolved = resolve_media_path(base_dir, mpath)
        argv.extend(["--media", f"{mid}={resolved}"])
    for did, dpath in sorted(meta.get("documents", {}).items()):
        resolved = resolve_media_path(base_dir, dpath)
        argv.extend(["--document", f"{did}={resolved}"])
    if meta.get("create_topic"):
        argv.append("--create-topic")
    topic_title = topic_title_override or meta.get("topic_title")
    if topic_title:
        argv.extend(["--topic-title", str(topic_title)])
    if not meta.get("silent", True):
        argv.append("--notify")
    argv.append("--send" if send else "--dry-run")
    return argv


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Strip frontmatter & invoke remote publish")
    parser.add_argument("--file", required=True, type=Path)
    parser.add_argument("--project", default=None)
    parser.add_argument("--topic-title", default=None)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--send", action="store_true")
    parser.add_argument("--inspect-only", action="store_true", help="Return parsed metadata/stats without calling daemon")
    args = parser.parse_args(argv)

    source_path = args.file.expanduser().resolve()
    if not source_path.is_file():
        print(json.dumps({"ok": False, "error": f"Файл не найден: {source_path}"}, ensure_ascii=False))
        return 1

    raw = source_path.read_text(encoding="utf-8")
    meta, body = parse_frontmatter(raw, source_path)
    sidecar = merge_sidecar(meta, source_path)

    if args.inspect_only:
        print(
            json.dumps(
                {
                    "ok": True,
                    "meta": meta,
                    "sidecar": str(sidecar) if sidecar else None,
                    "body_chars": len(body),
                },
                ensure_ascii=False,
            )
        )
        return 0

    suffix = ".html" if meta.get("format") == "html" else ".md"
    digest = hashlib.sha256(body.encode("utf-8")).hexdigest()[:12]
    tmp_dir = Path(tempfile.gettempdir())
    clean_file = tmp_dir / f"tg-post-{digest}{suffix}"
    clean_file.write_text(body, encoding="utf-8")

    try:
        cmd = build_publish_argv(
            source_path,
            clean_file,
            meta,
            send=bool(args.send),
            project_override=args.project,
            topic_title_override=args.topic_title,
        )
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=185)
        raw_out = (proc.stdout or "").strip()
        raw_err = (proc.stderr or "").strip()
        parsed_resp: Any = None
        for blob in (raw_out, raw_err):
            if blob.startswith("{"):
                try:
                    parsed_resp = json.loads(blob)
                    break
                except ValueError:
                    pass

        if proc.returncode == 0:
            print(
                json.dumps(
                    {
                        "ok": True,
                        "mode": "send" if args.send else "dry-run",
                        "response": parsed_resp if parsed_resp is not None else raw_out,
                    },
                    ensure_ascii=False,
                )
            )
            return 0

        err_msg = None
        if isinstance(parsed_resp, dict) and parsed_resp.get("error"):
            err_msg = str(parsed_resp["error"])
        else:
            err_msg = raw_err or raw_out or f"exit {proc.returncode}"
        print(
            json.dumps(
                {
                    "ok": False,
                    "mode": "send" if args.send else "dry-run",
                    "error": err_msg,
                    "response": parsed_resp,
                },
                ensure_ascii=False,
            )
        )
        return 1
    finally:
        try:
            clean_file.unlink(missing_ok=True)
        except OSError:
            pass


if __name__ == "__main__":
    raise SystemExit(main())
