#!/usr/bin/env python3
"""On-demand CLI wrapper for the local Refero MCP proxy server.

Zero external dependencies; works identically from AGY, OMP, or a plain shell
without keeping a global Refero MCP server resident in every session.

Server discovery (AST-inspected, never mtime-based):
  1. $REFERO_MCP_SERVER (explicit path override; invalid override fails with exit 2)
  2. $HOME/.local/share/omp/mcp-servers/refero/*/refero_mcp_server.py
     Prefers SERVER_VERSION 2.2.1 over 2.2.0 with deterministic path tie-break.
     Under REFERO_OFFLINE=1, server 2.2.0 is rejected (fail-closed, exit 2).
"""
from __future__ import annotations

import argparse
import ast
import importlib.util
import json
import os
from pathlib import Path
import re
import sqlite3
import sys
from typing import Any

SUPPORTED_VERSIONS: tuple[str, ...] = ("2.2.1", "2.2.0")
OFFLINE_CAPABLE_VERSIONS: frozenset[str] = frozenset({"2.2.1"})
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9_-]+$")
NUMERIC_ID_RE = re.compile(r"^\d+$")

# Windows-1252 printable mappings for bytes 0x80..0x9F (used only in surgical mojibake repair).
_CP1252_CHAR_TO_BYTE: dict[str, int] = {
    "\u20ac": 0x80,
    "\u201a": 0x82,
    "\u0192": 0x83,
    "\u201e": 0x84,
    "\u2026": 0x85,
    "\u2020": 0x86,
    "\u2021": 0x87,
    "\u02c6": 0x88,
    "\u2030": 0x89,
    "\u0160": 0x8A,
    "\u2039": 0x8B,
    "\u0152": 0x8C,
    "\u017d": 0x8E,
    "\u2018": 0x91,
    "\u2019": 0x92,
    "\u201c": 0x93,
    "\u201d": 0x94,
    "\u2022": 0x95,
    "\u2013": 0x96,
    "\u2014": 0x97,
    "\u02dc": 0x98,
    "\u2122": 0x99,
    "\u0161": 0x9A,
    "\u203a": 0x9B,
    "\u0153": 0x9C,
    "\u017e": 0x9E,
    "\u0178": 0x9F,
}


class ReferoConfigError(Exception):
    """Invalid configuration, arguments, or incompatible proxy (exit 2)."""


def is_offline_requested() -> bool:
    return os.environ.get("REFERO_OFFLINE", "").strip().lower() in ("1", "true", "yes")


def default_server_root() -> Path:
    return Path.home() / ".local" / "share" / "omp" / "mcp-servers" / "refero"


def read_server_version_ast(path: Path) -> str | None:
    """Read literal top-level SERVER_VERSION via AST without executing the module."""
    try:
        source = path.read_text(encoding="utf-8")
        tree = ast.parse(source, filename=str(path))
    except (OSError, UnicodeDecodeError, SyntaxError):
        return None
    for node in tree.body:
        if isinstance(node, ast.Assign):
            for target in node.targets:
                if isinstance(target, ast.Name) and target.id == "SERVER_VERSION":
                    if isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
                        return node.value.value
        elif isinstance(node, ast.AnnAssign):
            if isinstance(node.target, ast.Name) and node.target.id == "SERVER_VERSION":
                if isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
                    return node.value.value
    return None


def locate_server_module(
    *,
    offline_requested: bool | None = None,
    search_root: Path | None = None,
) -> tuple[Path, str]:
    if offline_requested is None:
        offline_requested = is_offline_requested()

    override = os.environ.get("REFERO_MCP_SERVER", "").strip()
    if override:
        p = Path(override).expanduser().resolve()
        if not p.is_file():
            raise ReferoConfigError(f"REFERO_MCP_SERVER not found: {p}")
        version = read_server_version_ast(p)
        if version not in SUPPORTED_VERSIONS:
            raise ReferoConfigError(
                f"REFERO_MCP_SERVER {p} has unsupported or unreadable SERVER_VERSION={version!r} "
                f"(supported: {', '.join(SUPPORTED_VERSIONS)})"
            )
        if offline_requested and version not in OFFLINE_CAPABLE_VERSIONS:
            raise ReferoConfigError(
                f"REFERO_OFFLINE=1 is incompatible with Refero proxy version {version} at {p} "
                "(requires 2.2.1)"
            )
        return p, version

    root = search_root if search_root is not None else default_server_root()
    candidates: list[tuple[int, str, Path, str]] = []
    for cand in sorted(root.glob("*/refero_mcp_server.py"), key=lambda x: str(x.resolve())):
        if not cand.is_file():
            continue
        ver = read_server_version_ast(cand)
        if ver in SUPPORTED_VERSIONS:
            rank = SUPPORTED_VERSIONS.index(ver)
            resolved = cand.resolve()
            candidates.append((rank, str(resolved), resolved, ver))

    if not candidates:
        raise ReferoConfigError(
            f"No compatible refero_mcp_server.py ({', '.join(SUPPORTED_VERSIONS)}) found under {root}. "
            "Set REFERO_MCP_SERVER=/path/to/refero_mcp_server.py."
        )

    candidates.sort(key=lambda item: (item[0], item[1]))
    _, _, chosen_path, chosen_ver = candidates[0]

    if offline_requested and chosen_ver not in OFFLINE_CAPABLE_VERSIONS:
        raise ReferoConfigError(
            f"REFERO_OFFLINE=1 requires an offline-capable Refero proxy (2.2.1), "
            f"but only {chosen_ver} was found at {chosen_path}"
        )

    return chosen_path, chosen_ver


def load_refero(path: Path) -> Any:
    spec = importlib.util.spec_from_file_location("refero_mcp_server", path)
    if spec is None or spec.loader is None:
        raise ReferoConfigError(f"Failed to load module spec from {path}")
    mod = importlib.util.module_from_spec(spec)
    try:
        spec.loader.exec_module(mod)
    except Exception as exc:
        raise ReferoConfigError(f"Failed to import {path}: {exc}") from exc
    return mod


def require_callables(mod: Any, names: tuple[str, ...]) -> None:
    missing = [n for n in names if not callable(getattr(mod, n, None))]
    if missing:
        raise ReferoConfigError(
            f"Refero server module is missing required callable(s): {', '.join(missing)}"
        )


def _char_to_single_byte(ch: str) -> int | None:
    code = ord(ch)
    if 0x80 <= code <= 0xFF:
        return code
    return _CP1252_CHAR_TO_BYTE.get(ch)


def _utf8_seq_length(lead: int) -> int:
    if 0xC2 <= lead <= 0xDF:
        return 2
    if 0xE0 <= lead <= 0xEF:
        return 3
    if 0xF0 <= lead <= 0xF4:
        return 4
    return 0


_UNICODE_ESC_RE = re.compile(r"\\u([0-9a-fA-F]{4})")


def _repair_escaped_mojibake(text: str) -> str:
    """Repair literal \\uXXXX runs representing UTF-8-as-Latin-1/CP1252 mojibake.

    E.g. '\\u00e2\\u0080\\u0094' -> '—' inside JSON strings emitted with ensure_ascii=True.
    Valid single escapes (\\u00e9, \\u2014) and double-escaped sequences (\\\\u00e2) are preserved.
    """
    if "\\u" not in text:
        return text
    out: list[str] = []
    n = len(text)
    i = 0
    while i < n:
        if i + 6 <= n and text[i : i + 2] == "\\u":
            # Ensure the leading backslash is not itself escaped
            bs = 0
            k = i - 1
            while k >= 0 and text[k] == "\\":
                bs += 1
                k -= 1
            if bs % 2 == 0:
                m0 = _UNICODE_ESC_RE.match(text, i)
                if m0:
                    ch0 = chr(int(m0.group(1), 16))
                    lead_b = _char_to_single_byte(ch0)
                    seq_len = _utf8_seq_length(lead_b) if lead_b is not None else 0
                    if seq_len and i + 6 * seq_len <= n:
                        raw = bytearray([lead_b])  # type: ignore[list-item]
                        ok = True
                        for j in range(1, seq_len):
                            mj = _UNICODE_ESC_RE.match(text, i + 6 * j)
                            if not mj:
                                ok = False
                                break
                            cont_b = _char_to_single_byte(chr(int(mj.group(1), 16)))
                            if cont_b is None or not (0x80 <= cont_b <= 0xBF):
                                ok = False
                                break
                            raw.append(cont_b)
                        if ok:
                            try:
                                decoded = bytes(raw).decode("utf-8", errors="strict")
                            except UnicodeDecodeError:
                                decoded = ""
                            if (
                                len(decoded) == 1
                                and ord(decoded) >= 0x80
                                and decoded != "\ufffd"
                                and decoded.encode("utf-8") == bytes(raw)
                                and (seq_len >= 3 or lead_b in (0xC2, 0xC3, 0xD0, 0xD1) or raw[1] < 0xA0)
                            ):
                                out.append(decoded)
                                i += 6 * seq_len
                                continue
        out.append(text[i])
        i += 1
    return "".join(out)


def repair_mojibake_text(text: str) -> str:
    """Surgically repair reversible UTF-8-as-Latin-1/CP1252 mojibake sequences.

    Handles both raw mojibake characters and literal \\uXXXX escape runs emitted by
    ensure_ascii=True JSON blocks. Leaves valid ASCII, valid Cyrillic, valid emoji,
    and genuine Western European diacritics untouched. Never uses errors='ignore'.
    """
    if not text:
        return text
    text = _repair_escaped_mojibake(text)
    out: list[str] = []
    n = len(text)
    i = 0
    while i < n:
        lead_b = _char_to_single_byte(text[i])
        seq_len = _utf8_seq_length(lead_b) if lead_b is not None else 0
        if seq_len and i + seq_len <= n:
            raw = bytearray([lead_b])  # type: ignore[list-item]
            ok = True
            for j in range(1, seq_len):
                cont_b = _char_to_single_byte(text[i + j])
                if cont_b is None or not (0x80 <= cont_b <= 0xBF):
                    ok = False
                    break
                raw.append(cont_b)
            if ok:
                try:
                    decoded = bytes(raw).decode("utf-8", errors="strict")
                except UnicodeDecodeError:
                    decoded = ""
                if len(decoded) == 1 and ord(decoded) >= 0x80 and decoded != "\ufffd":
                    # Confirm exact roundtrip reversibility to the candidate bytes
                    if decoded.encode("utf-8") == bytes(raw):
                        # Extra guard for 2-byte sequences: require either a C1/CP1252
                        # byte OR known mojibake lead (Â=0xC2, Ã=0xC3, Ð=0xD0, Ñ=0xD1)
                        # so genuine rare Latin-1 pairs remain untouched.
                        if seq_len >= 3 or lead_b in (0xC2, 0xC3, 0xD0, 0xD1) or (raw[1] < 0xA0):
                            out.append(decoded)
                            i += seq_len
                            continue
        out.append(text[i])
        i += 1
    return "".join(out)


def repair_style_payload(obj: Any) -> Any:
    if isinstance(obj, str):
        return repair_mojibake_text(obj)
    if isinstance(obj, list):
        return [repair_style_payload(x) for x in obj]
    if isinstance(obj, dict):
        repaired = {k: repair_style_payload(v) for k, v in obj.items()}
        if "design_spec_length" in repaired and isinstance(repaired.get("design_spec"), str):
            repaired["design_spec_length"] = len(repaired["design_spec"])
        return repaired
    return obj


def _numeric_id_hint(item_id: Any, message: str) -> str:
    if item_id is not None and NUMERIC_ID_RE.fullmatch(str(item_id)):
        low = message.lower()
        if "not found" in low or "failed" in low:
            return (
                f"{message} (Hint: numeric screen IDs require a warm session cache; "
                "run 'refero-query.py search-screens' and pass the screen UUID instead.)"
            )
    return message


def validate_payload_shape(cmd: str, data: Any) -> list[str]:
    """Fail-closed shape validation for malformed or empty upstream payloads."""
    if data is None:
        return [f"Malformed {cmd} response: got None"]
    if isinstance(data, dict) and data.get("error"):
        return []
    if isinstance(data, str) and data.lstrip().startswith("# ERROR:"):
        return []

    if cmd in ("search-screens", "search-flows", "similar-screens", "search-site", "search-app"):
        if not isinstance(data, dict) or not isinstance(data.get("records"), list):
            return [f"Malformed {cmd} response: expected object with list 'records'"]
        return []
    if cmd == "search-styles":
        if not isinstance(data, dict) or not isinstance(data.get("styles"), list):
            return ["Malformed search-styles response: expected object with list 'styles'"]
        total_cached = data.get("total_cached")
        if isinstance(total_cached, int) and total_cached == 0:
            return ["Styles catalog fetch returned 0 entries; cannot verify search-styles matches"]
        return []
    if cmd == "catalog":
        if not isinstance(data, dict) or not isinstance(data.get("results"), list):
            return ["Malformed catalog response: expected object with list 'results'"]
        return []
    if cmd == "download-screen":
        if not isinstance(data, dict) or not any(k in data for k in ("status", "files", "total_downloaded")):
            return ["Malformed download-screen response: empty or missing download fields"]
        return []
    if cmd in ("get-screen", "get-flow"):
        items = data if isinstance(data, list) else [data]
        if not items:
            return [f"Malformed {cmd} response: empty list"]
        for it in items:
            if not isinstance(it, dict) or not it:
                return [f"Malformed {cmd} response: empty or non-object item"]
            if "error" not in it and not any(
                k in it for k in ("id", "uuid", "screen_id", "flow_id", "screenshots", "site", "page_url", "direct_image_url")
            ):
                return [f"Malformed {cmd} response: missing expected metadata keys"]
        return []
    if cmd == "get-style":
        items = data if isinstance(data, list) else [data]
        if not items:
            return ["Malformed get-style response: empty list"]
        for it in items:
            if isinstance(it, str):
                if not it.strip():
                    return ["Malformed get-style response: empty string"]
            elif isinstance(it, dict):
                if not it or ("error" not in it and "design_spec" not in it and "parsed_result" not in it):
                    return ["Malformed get-style response: empty or missing design_spec"]
            else:
                return [f"Malformed get-style response: unexpected item type {type(it).__name__}"]
        return []
    return []


def collect_errors(data: Any, *, cmd: str | None = None) -> list[str]:
    """Recursively detect full or partial errors across proxy return payloads."""
    errors: list[str] = []
    if cmd is not None:
        errors.extend(validate_payload_shape(cmd, data))
    if isinstance(data, str):
        if data.lstrip().startswith("# ERROR:"):
            errors.append(data.lstrip().splitlines()[0])
    elif isinstance(data, dict):
        if "error" in data and data["error"]:
            status = data.get("status_code")
            msg = _numeric_id_hint(data.get("screen_id"), str(data["error"]))
            if status in (401, 403):
                errors.append(
                    f"{msg} (HTTP {status} — set REFERO_TOKEN in env if authenticated access is required)"
                )
            elif status:
                errors.append(f"{msg} (HTTP {status})")
            else:
                errors.append(msg)
        if isinstance(data.get("total_failed"), int) and data["total_failed"] > 0:
            failures = data.get("failures") or []
            if isinstance(failures, list) and failures:
                for f in failures:
                    if isinstance(f, dict):
                        sid = f.get("screen_id", "?")
                        ferr = _numeric_id_hint(sid, str(f.get("error", "download failed")))
                        errors.append(f"screen {sid}: {ferr}")
                    else:
                        errors.append(str(f))
            else:
                errors.append(f"{data['total_failed']} item(s) failed")
        for key in ("records", "results", "styles", "screenshots", "files"):
            if key in data and isinstance(data[key], list):
                for item in data[key]:
                    if isinstance(item, (dict, str)):
                        errors.extend(collect_errors(item))
    elif isinstance(data, list):
        for item in data:
            errors.extend(collect_errors(item))
    else:
        errors.append(f"Malformed proxy response of type {type(data).__name__}")
    return errors


def _has_useful_results(data: Any) -> bool:
    if isinstance(data, str):
        return bool(data.strip()) and not data.lstrip().startswith("# ERROR:")
    if isinstance(data, list):
        return any(_has_useful_results(x) for x in data)
    if isinstance(data, dict):
        if "error" in data and len(data) <= 3:
            return False
        if data.get("total_downloaded"):
            return True
        for key in ("records", "results", "styles", "screenshots", "files"):
            val = data.get(key)
            if isinstance(val, list) and any(_has_useful_results(x) for x in val):
                return True
        return "error" not in data
    return False


def _format_id_pair(uuid: Any, numeric_id: Any) -> str:
    u = str(uuid).strip() if uuid else ""
    n = str(numeric_id).strip() if numeric_id is not None and str(numeric_id).strip() else ""
    if u and n and u != n:
        return f"`{u}` (id:`{n}`)"
    if u:
        return f"`{u}`"
    if n:
        return f"`{n}`"
    return "`?`"


def _extract_total_count(data: dict[str, Any]) -> int | None:
    for key in ("total_count", "total_records"):
        val = data.get(key)
        if isinstance(val, int):
            return val
    pag = data.get("pagination")
    if isinstance(pag, dict) and isinstance(pag.get("count"), int):
        return pag["count"]
    return None


def fmt_screens_md(data: dict[str, Any]) -> str:
    records = data.get("records") or []
    total = _extract_total_count(data)
    lines = [
        f"# Refero Screens ({len(records)} shown"
        + (f" / {total} total" if total is not None else "")
        + ")"
    ]
    source = data.get("source")
    if source:
        lines.append(f"> Source: `{source}`")
    for r in records:
        if not isinstance(r, dict):
            lines.append(f"- {r}")
            continue
        if "error" in r:
            lines.append(f"- ERROR: {r['error']}")
            continue
        sid = r.get("id")
        uuid = r.get("uuid")
        site = r.get("site")
        name = (
            (site.get("name") if isinstance(site, dict) else None)
            or r.get("domain")
            or f"Screen {uuid or sid or '?'}"
        ).strip()
        title = (r.get("page_title") or "").strip()
        img = r.get("direct_image_url") or ""
        meta = _format_id_pair(uuid, sid)
        lines.append(f"- **{name}** {meta}" + (f" — {title}" if title else ""))
        if img:
            lines.append(f"  - image: {img}")
    return "\n".join(lines)


def fmt_similar_screens_md(data: dict[str, Any]) -> str:
    records = data.get("records") or []
    source = data.get("source") or "remote_api"
    lines = [f"# Refero Similar Screens ({len(records)} shown)"]
    lines.append(f"> Source: `{source}`")
    if source == "local_offline_db":
        lines.append(
            "> Note: Local offline fallback returns same-domain/local records; "
            "this is NOT proven visual similarity."
        )
    for r in records:
        if not isinstance(r, dict):
            continue
        sid = r.get("id")
        uuid = r.get("uuid")
        site = r.get("site")
        name = (
            (site.get("name") if isinstance(site, dict) else None)
            or r.get("domain")
            or f"Screen {uuid or sid or '?'}"
        ).strip()
        title = (r.get("page_title") or "").strip()
        img = r.get("direct_image_url") or ""
        meta = _format_id_pair(uuid, sid)
        lines.append(f"- **{name}** {meta}" + (f" — {title}" if title else ""))
        if img:
            lines.append(f"  - image: {img}")
    return "\n".join(lines)


def fmt_styles_md(data: dict[str, Any]) -> str:
    styles = data.get("styles") or []
    lines = [
        f"# Refero Styles ({data.get('count', len(styles))} / {data.get('total_cached', '?')} in discovered catalog)"
    ]
    for s in styles:
        if not isinstance(s, dict):
            continue
        lines.append(f"- **{s.get('siteName', 'Unknown')}** · `{s.get('id', '')}` · {s.get('url', '')}")
    return "\n".join(lines)


def fmt_flows_md(data: dict[str, Any]) -> str:
    records = data.get("records") or []
    lines = [f"# Refero Flows ({len(records)} shown)"]
    if data.get("source"):
        lines.append(f"> Source: `{data['source']}`")
    for r in records:
        if not isinstance(r, dict):
            continue
        fid = r.get("id", "?")
        title = r.get("title") or r.get("name") or f"Flow {fid}"
        site = r.get("site")
        sname = (
            (site.get("name") if isinstance(site, dict) else None)
            or r.get("site_name")
            or r.get("domain")
            or ""
        )
        steps = r.get("step_count") or len(r.get("screenshots") or [])
        lines.append(
            f"- **{title}** (`{fid}`)"
            + (f" · {sname}" if sname else "")
            + (f" · {steps} steps" if steps else "")
        )
    return "\n".join(lines)


def fmt_flow_detail_md(item: Any) -> str:
    if isinstance(item, list):
        return "\n\n---\n\n".join(fmt_flow_detail_md(x) for x in item)
    if not isinstance(item, dict):
        return str(item)
    if "error" in item:
        return f"ERROR (flow `{item.get('flow_id', '?')}`): {item['error']}"
    fid = item.get("id", item.get("flow_id", "?"))
    title = item.get("title") or item.get("name") or f"Flow {fid}"
    site = item.get("site")
    sname = (
        (site.get("name") if isinstance(site, dict) else None)
        or item.get("site_name")
        or item.get("domain")
        or ""
    )
    screenshots = item.get("screenshots") or []
    step_count = item.get("step_count") or len(screenshots)
    lines = [f"## {title} (`{fid}`)" + (f" · {sname}" if sname else "") + f" · {step_count} steps"]
    if item.get("description"):
        lines.append(f"- description: {item['description']}")
    for idx, scr in enumerate(screenshots, 1):
        if not isinstance(scr, dict):
            lines.append(f"{idx}. {scr}")
            continue
        meta = _format_id_pair(scr.get("uuid"), scr.get("id"))
        stitle = (scr.get("page_title") or scr.get("title") or "").strip()
        img = scr.get("direct_image_url") or ""
        if not img:
            raw_url = scr.get("url")
            if isinstance(raw_url, list) and raw_url:
                img = str(raw_url[0])
            elif isinstance(raw_url, str):
                img = raw_url
        step_line = f"{idx}. {meta}" + (f" — {stitle}" if stitle else "")
        lines.append(step_line)
        if img:
            lines.append(f"   - image: {img}")
    return "\n".join(lines)


def fmt_sites_or_apps_md(data: dict[str, Any], kind: str) -> str:
    records = data.get("records") or []
    total = _extract_total_count(data)
    entries: list[tuple[str, str, str, str]] = []
    unique_names: set[str] = set()
    for item in records:
        if not isinstance(item, dict):
            continue
        site = item.get("site") if isinstance(item.get("site"), dict) else None
        app = item.get("app") if isinstance(item.get("app"), dict) else None
        name = (
            item.get("name")
            or item.get("title")
            or (app.get("name") if app else None)
            or (site.get("name") if site else None)
            or item.get("domain")
            or "Unknown"
        )
        if name != "Unknown":
            unique_names.add(str(name))
        raw_domain = (
            item.get("domain")
            or (app.get("store_url") or app.get("domain") or app.get("url") if app else None)
            or (site.get("domain") or site.get("url") if site else None)
            or item.get("url")
            or ""
        )
        domain = raw_domain if isinstance(raw_domain, str) else ""
        desc = (
            item.get("description")
            or item.get("page_title")
            or (app.get("description") if app else None)
            or (site.get("description") if site else None)
            or ""
        ).strip().replace("\n", " ")
        if len(desc) > 120:
            desc = desc[:117] + "..."
        uid_part = (
            f" {_format_id_pair(item.get('uuid'), item.get('id'))}"
            if (item.get("uuid") or item.get("id") is not None)
            else ""
        )
        entries.append((str(name), uid_part, domain, desc))

    shown_label = f"{len(entries)} records shown" if unique_names and len(unique_names) != len(entries) else f"{len(entries)} shown"
    if unique_names and len(unique_names) != len(entries):
        unit = "app" if kind.lower() == "apps" else "site"
        plural = "" if len(unique_names) == 1 else "s"
        shown_label += f" ({len(unique_names)} unique {unit}{plural})"
    total_part = f" / {total} total" if total is not None else ""
    lines = [f"# Refero {kind} ({shown_label}{total_part})"]
    if data.get("source"):
        lines.append(f"> Source: `{data['source']}`")
    for name, uid_part, domain, desc in entries:
        extra = f" ({domain})" if domain else ""
        lines.append(f"- **{name}**{uid_part}{extra}" + (f" — {desc}" if desc else ""))
    return "\n".join(lines)


def fmt_catalog_md(data: dict[str, Any]) -> str:
    items = data.get("results") or []
    lines = [
        f"# Refero Catalog: {data.get('catalog_type', 'sites')} "
        f"({len(items)} shown / {data.get('total_in_catalog', len(items))} matching)"
    ]
    for item in items:
        if not isinstance(item, dict):
            continue
        name = item.get("name") or item.get("title") or "Unknown"
        domain = item.get("domain") or item.get("url") or ""
        desc = (item.get("description") or "").strip().replace("\n", " ")
        if len(desc) > 110:
            desc = desc[:107] + "..."
        extra = f" ({domain})" if domain else ""
        lines.append(f"- **{name}**{extra}" + (f" — {desc}" if desc else ""))
    return "\n".join(lines)


def _fmt_item_names(values: Any) -> list[str]:
    if not isinstance(values, list):
        return []
    out: list[str] = []
    for v in values:
        if v is None:
            continue
        if isinstance(v, dict):
            name = v.get("display_name") or v.get("name") or v.get("title") or v.get("label")
            if name:
                out.append(str(name))
        else:
            s = str(v).strip()
            if s:
                out.append(s)
    return out


def _fmt_palette(colors: Any) -> list[str]:
    if not isinstance(colors, list):
        return []
    out: list[str] = []
    for c in colors:
        if c is None:
            continue
        if isinstance(c, dict):
            if "hex" in c and c["hex"]:
                out.append(str(c["hex"]))
            elif all(k in c for k in ("r", "g", "b")):
                out.append(f"rgb({c['r']}, {c['g']}, {c['b']})")
            elif "rgb" in c:
                out.append(str(c["rgb"]))
            elif "name" in c:
                out.append(str(c["name"]))
            else:
                out.append(json.dumps(c, ensure_ascii=False))
        elif isinstance(c, (list, tuple)) and len(c) == 3:
            out.append(f"rgb({c[0]}, {c[1]}, {c[2]})")
        else:
            s = str(c).strip()
            if s:
                out.append(s)
    return out


def fmt_single_screen_md(item: Any) -> str:
    if isinstance(item, list):
        return "\n\n".join(fmt_single_screen_md(x) for x in item)
    if not isinstance(item, dict):
        return str(item)
    if "error" in item:
        sid = item.get("screen_id", "?")
        msg = _numeric_id_hint(sid, str(item["error"]))
        return f"ERROR (`{sid}`): {msg}"

    site = item.get("site")
    name = (
        (site.get("name") if isinstance(site, dict) else None)
        or item.get("domain")
        or f"Screen {item.get('uuid') or item.get('id') or item.get('screen_id') or '?'}"
    )
    meta = _format_id_pair(item.get("uuid"), item.get("id", item.get("screen_id")))
    lines = [f"## {name} {meta}"]

    if item.get("page_url"):
        lines.append(f"- page: {item['page_url']}")
    if item.get("direct_image_url"):
        lines.append(f"- image: {item['direct_image_url']}")

    dims = item.get("dimensions")
    if isinstance(dims, dict):
        w, h = dims.get("width"), dims.get("height")
        if w is not None and h is not None:
            lines.append(f"- dimensions: {w} × {h}")
    elif item.get("width") is not None and item.get("height") is not None:
        lines.append(f"- dimensions: {item['width']} × {item['height']}")

    palette = _fmt_palette(item.get("colors_palette_rgb") if "colors_palette_rgb" in item else item.get("colors"))
    if palette:
        lines.append(f"- palette: {', '.join(palette)}")

    fonts = _fmt_item_names(item.get("fonts"))
    if fonts:
        lines.append(f"- fonts: {', '.join(fonts)}")

    pats = _fmt_item_names(item.get("design_patterns"))
    if pats:
        lines.append(f"- patterns: {', '.join(pats)}")

    elems = _fmt_item_names(item.get("page_elements"))
    if elems:
        lines.append(f"- elements: {', '.join(elems)}")

    ptypes = _fmt_item_names(item.get("page_types"))
    if ptypes:
        lines.append(f"- page types: {', '.join(ptypes)}")

    flows = item.get("flow_ids")
    if isinstance(flows, list) and flows:
        flow_strs = [str(f.get("id") if isinstance(f, dict) else f) for f in flows if f is not None]
        if flow_strs:
            lines.append(f"- flows: {', '.join(flow_strs)}")

    return "\n".join(lines)


def fmt_download_md(data: dict[str, Any]) -> str:
    lines = [
        f"# Refero Download: {data.get('status', 'unknown')} "
        f"({data.get('total_downloaded', 0)} saved, {data.get('total_failed', 0)} failed)"
    ]
    lines.append(f"- output_dir: `{data.get('output_directory', '')}`")
    for f in data.get("files") or []:
        path = f.get("saved_to") or f.get("local_path") or ""
        lines.append(f"- saved `{f.get('screen_id')}` -> `{path}` ({f.get('file_size_kb', '?')} KB)")
    for fail in data.get("failures") or []:
        sid = fail.get("screen_id")
        err = _numeric_id_hint(sid, str(fail.get("error", "")))
        lines.append(f"- FAILED `{sid}`: {err}")
    return "\n".join(lines)


def _check_sqlite_valid(db_path: Path) -> bool:
    if not db_path.is_file():
        return False
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        try:
            conn.execute("SELECT name FROM sqlite_master LIMIT 1").fetchall()
            return True
        finally:
            conn.close()
    except sqlite3.Error:
        return False


def _check_json_list_valid(path: Path) -> bool:
    if not path.is_file():
        return False
    try:
        parsed = json.loads(path.read_text(encoding="utf-8"))
        return isinstance(parsed, list)
    except (OSError, ValueError):
        return False


def run_doctor(*, search_root: Path | None = None) -> dict[str, Any]:
    offline_req = is_offline_requested()
    server_path, server_version = locate_server_module(
        offline_requested=offline_req,
        search_root=search_root,
    )
    data_dir = server_path.parent / "data"
    db_path = data_dir / "refero_local.db"
    styles_index = data_dir / "styles" / "index.json"
    catalogs_dir = data_dir / "catalogs"
    catalog_files = [
        catalogs_dir / "sites.json",
        catalogs_dir / "apps.json",
        catalogs_dir / "sites_full.json",
    ]
    media_dir = data_dir / "media"

    db_present = db_path.is_file()
    styles_present = styles_index.is_file()
    catalogs_present = any(p.is_file() for p in catalog_files)
    media_present = media_dir.is_dir() and any(media_dir.iterdir())

    db_valid = _check_sqlite_valid(db_path) if db_present else False
    styles_valid = _check_json_list_valid(styles_index) if styles_present else False
    catalogs_valid = any(_check_json_list_valid(p) for p in catalog_files) if catalogs_present else False
    media_valid = media_present and any(p.is_file() for p in media_dir.rglob("*"))

    return {
        "server_version": server_version,
        "server_path": str(server_path),
        "offline_requested": offline_req,
        "offline_supported": server_version in OFFLINE_CAPABLE_VERSIONS,
        "mirror": {
            "database": db_present,
            "styles": styles_present,
            "catalogs": catalogs_present,
            "media": media_present,
        },
        "mirror_valid": {
            "database": db_valid,
            "styles": styles_valid,
            "catalogs": catalogs_valid,
            "media": media_valid,
        },
        "token_configured": bool(os.environ.get("REFERO_TOKEN", "").strip()),
    }


def fmt_doctor_md(data: dict[str, Any]) -> str:
    m = data["mirror"]
    mv = data["mirror_valid"]
    lines = [
        "# Refero CLI Doctor",
        f"- server_version: `{data['server_version']}`",
        f"- server_path: `{data['server_path']}`",
        f"- offline_requested: `{data['offline_requested']}`",
        f"- offline_supported: `{data['offline_supported']}`",
        f"- token_configured: `{data['token_configured']}`",
        (
            "- mirror (present / valid): "
            f"database={m['database']}/{mv['database']}, "
            f"styles={m['styles']}/{mv['styles']}, "
            f"catalogs={m['catalogs']}/{mv['catalogs']}, "
            f"media={m['media']}/{mv['media']}"
        ),
    ]
    return "\n".join(lines)


def _positive_int(name: str, value: int) -> int:
    if value < 1:
        raise ReferoConfigError(f"--{name} must be a positive integer (got {value})")
    return value


def _validate_ids(kind: str, ids: list[str]) -> list[str]:
    cleaned: list[str] = []
    for raw in ids:
        s = raw.strip()
        if not s or "/" in s or "\\" in s or ".." in s or not SAFE_ID_RE.fullmatch(s):
            raise ReferoConfigError(
                f"Invalid {kind} ID {raw!r}: must match [A-Za-z0-9_-]+ with no path separators"
            )
        cleaned.append(s)
    return cleaned


def _search_styles_single_pass(refero: Any, query: str, limit: int) -> dict[str, Any]:
    """Single-pass featured catalog load + honest matching across siteName/url/description/tags."""
    load_fn = getattr(refero, "load_styles_catalog", None)
    style_cache = getattr(refero, "STYLE_CACHE", None)
    if callable(load_fn) and isinstance(style_cache, dict):
        if not style_cache:
            try:
                load_fn(max_pages=1)
            except TypeError:
                load_fn()
        if not style_cache:
            if is_offline_requested():
                return {"error": "Styles catalog not found in local offline mirror"}
            return {"error": "Failed to fetch styles catalog from styles.refero.design (0 styles discovered)"}
        q_lower = query.lower().strip()
        matches: list[dict[str, Any]] = []
        for info in style_cache.values():
            if not isinstance(info, dict):
                continue
            haystack_parts = [
                str(info.get("siteName") or ""),
                str(info.get("url") or ""),
                str(info.get("description") or ""),
            ]
            tags = info.get("tags")
            if isinstance(tags, list):
                haystack_parts.extend(str(t) for t in tags)
            elif isinstance(tags, str):
                haystack_parts.append(tags)
            haystack = " ".join(haystack_parts).lower()
            if not q_lower or q_lower in haystack:
                matches.append(info)
                if len(matches) >= limit:
                    break
        return {
            "query": query,
            "count": len(matches),
            "total_cached": len(style_cache),
            "styles": matches,
        }

    require_callables(refero, ("refero_search_styles",))
    return refero.refero_search_styles(query, limit=limit)


def _preload_styles_once(refero: Any) -> None:
    load_fn = getattr(refero, "load_styles_catalog", None)
    style_cache = getattr(refero, "STYLE_CACHE", None)
    if callable(load_fn) and isinstance(style_cache, dict) and not style_cache:
        try:
            load_fn(max_pages=1)
        except TypeError:
            load_fn()


def build_parser() -> argparse.ArgumentParser:
    fmt_parent = argparse.ArgumentParser(add_help=False)
    fmt_parent.add_argument(
        "--format",
        choices=("md", "json"),
        default=argparse.SUPPRESS,
        help="Output format: compact markdown (default) or JSON.",
    )

    p = argparse.ArgumentParser(
        prog="refero-query.py",
        description="On-demand CLI for Refero UI/UX screens, design systems, flows, and catalogs.",
    )
    p.add_argument(
        "--format",
        choices=("md", "json"),
        default="md",
        help="Output format: compact markdown (default) or JSON.",
    )
    sub = p.add_subparsers(dest="cmd", required=True)

    s_scr = sub.add_parser("search-screens", parents=[fmt_parent], help="Search real Web/iOS product screens.")
    s_scr.add_argument("query", help="Search keyword (product, pattern, element, state).")
    s_scr.add_argument("--platform", choices=("web", "ios"), default="web")
    s_scr.add_argument("--order", choices=("trending", "latest", "oldest"), default="trending")
    s_scr.add_argument("--page", type=int, default=1)
    s_scr.add_argument("--per-page", type=int, default=10)

    s_sty = sub.add_parser(
        "search-styles",
        parents=[fmt_parent],
        help=(
            "List or filter styles in the discovered styles.refero.design featured catalog "
            "(matches siteName/URL/tags/description; e.g. 'search-styles --limit 20' or 'search-styles Raycast')."
        ),
    )
    s_sty.add_argument("query", nargs="?", default="", help="Optional filter (brand/site name or URL).")
    s_sty.add_argument("--limit", type=int, default=20)

    g_sty = sub.add_parser(
        "get-style",
        parents=[fmt_parent],
        help="Fetch DESIGN.md / JSON spec for style ID(s) or brand name(s) (e.g. 'get-style Raycast').",
    )
    g_sty.add_argument("style_ids", nargs="+", help="One or more style UUIDs or catalog brand names.")

    s_flw = sub.add_parser("search-flows", parents=[fmt_parent], help="Search multi-step user journey flows.")
    s_flw.add_argument("query", help="Journey topic (e.g. onboarding, checkout).")
    s_flw.add_argument("--platform", choices=("web", "ios"), default="web")
    s_flw.add_argument("--page", type=int, default=1)

    g_flw = sub.add_parser("get-flow", parents=[fmt_parent], help="Fetch full step sequence and screen UUIDs for flow ID(s).")
    g_flw.add_argument("flow_ids", nargs="+", help="One or more flow IDs (e.g. 8717).")

    g_scr = sub.add_parser(
        "get-screen",
        parents=[fmt_parent],
        help="Fetch metadata, CDN URLs, or --content palette/dimensions for screen UUID(s) (UUID-first).",
    )
    g_scr.add_argument("screen_ids", nargs="+", help="One or more screen UUIDs (legacy numeric IDs also accepted).")
    g_scr.add_argument("--content", action="store_true", help="Extract dimensions, RGB palette, fonts, patterns, elements, page types, flow IDs.")

    sim = sub.add_parser(
        "similar-screens",
        parents=[fmt_parent],
        help="Fetch visually/functionally similar screens for a screen UUID.",
    )
    sim.add_argument("screen_id", help="Target screen UUID (legacy numeric ID also accepted).")
    sim.add_argument("--platform", choices=("web", "ios"), default="web")
    sim.add_argument("--limit", type=int, default=10)

    d_scr = sub.add_parser(
        "download-screen",
        parents=[fmt_parent],
        help="Download full-resolution screenshot JPG(s) to an explicit --output-dir.",
    )
    d_scr.add_argument("screen_ids", nargs="+", help="One or more screen UUIDs (legacy numeric IDs also accepted).")
    d_scr.add_argument(
        "--output-dir",
        required=True,
        help="Explicit destination directory (required; never defaults to cwd).",
    )
    d_scr.add_argument("--all-slices", action="store_true", help="Download all vertical slices.")
    d_scr.add_argument("--stitch", action="store_true", help="Stitch vertical slices (requires Pillow).")

    s_site = sub.add_parser("search-site", parents=[fmt_parent], help="Search web sites and design collections.")
    s_site.add_argument("query", help="Site/domain keyword (e.g. linear).")
    s_site.add_argument("--page", type=int, default=1)
    s_site.add_argument("--per-page", type=int, default=10)

    s_app = sub.add_parser("search-app", parents=[fmt_parent], help="Search iOS applications and collections.")
    s_app.add_argument("query", help="App keyword (e.g. wallet).")
    s_app.add_argument("--page", type=int, default=1)
    s_app.add_argument("--per-page", type=int, default=10)

    cat = sub.add_parser("catalog", parents=[fmt_parent], help="Query static Refero sites/apps catalog (zero auth).")
    cat.add_argument("--type", dest="catalog_type", choices=("sites", "apps"), default="sites")
    cat.add_argument("--search", default="", help="Optional substring filter.")
    cat.add_argument("--limit", type=int, default=20)

    sub.add_parser("doctor", parents=[fmt_parent], help="Run local zero-network server & offline-mirror diagnostics.")

    return p


def _emit_error(fmt: str, cmd: str, message: str) -> None:
    if fmt == "json":
        print(json.dumps({"error": message, "command": cmd}, ensure_ascii=False, indent=2))
    else:
        print(f"refero-query: {message}", file=sys.stderr)


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    cmd = args.cmd
    fmt = args.format

    if cmd == "doctor":
        try:
            data = run_doctor()
        except ReferoConfigError as exc:
            _emit_error(fmt, cmd, str(exc))
            return 2
        if fmt == "json":
            print(json.dumps(data, ensure_ascii=False, indent=2))
        else:
            print(fmt_doctor_md(data))
        return 0

    try:
        # Validate CLI parameters before importing/calling proxy
        if cmd == "search-screens":
            _positive_int("page", args.page)
            _positive_int("per-page", args.per_page)
        elif cmd == "search-styles":
            _positive_int("limit", args.limit)
        elif cmd == "search-flows":
            _positive_int("page", args.page)
        elif cmd == "get-flow":
            args.flow_ids = _validate_ids("flow", args.flow_ids)
        elif cmd == "get-screen":
            args.screen_ids = _validate_ids("screen", args.screen_ids)
        elif cmd == "similar-screens":
            args.screen_id = _validate_ids("screen", [args.screen_id])[0]
            _positive_int("limit", args.limit)
        elif cmd == "download-screen":
            args.screen_ids = _validate_ids("screen", args.screen_ids)
            if not str(args.output_dir).strip():
                raise ReferoConfigError("--output-dir must be a non-empty directory path")
        elif cmd in ("search-site", "search-app"):
            _positive_int("page", args.page)
            _positive_int("per-page", args.per_page)
        elif cmd == "catalog":
            _positive_int("limit", args.limit)

        server_path, _server_ver = locate_server_module()
        refero = load_refero(server_path)
    except ReferoConfigError as exc:
        _emit_error(fmt, cmd, str(exc))
        return 2

    try:
        if cmd == "search-screens":
            require_callables(refero, ("refero_search_screens",))
            data = refero.refero_search_screens(
                args.query, platform=args.platform, order=args.order, page=args.page, per_page=args.per_page
            )
            if isinstance(data, dict) and isinstance(data.get("records"), list) and len(data["records"]) > args.per_page:
                data["records"] = data["records"][: args.per_page]
            render_md = fmt_screens_md
        elif cmd == "search-styles":
            data = _search_styles_single_pass(refero, args.query, args.limit)
            data = repair_style_payload(data)
            render_md = fmt_styles_md
        elif cmd == "get-style":
            require_callables(refero, ("refero_get_style",))
            _preload_styles_once(refero)
            ids = args.style_ids
            data = refero.refero_get_style(
                style_id=ids[0] if len(ids) == 1 else None,
                style_ids=ids if len(ids) > 1 else None,
                response_format=fmt,
            )
            data = repair_style_payload(data)
            render_md = lambda d: "\n\n---\n\n".join(str(x) for x in d) if isinstance(d, list) else str(d)
        elif cmd == "search-flows":
            require_callables(refero, ("refero_search_flows",))
            data = refero.refero_search_flows(args.query, platform=args.platform, page=args.page)
            render_md = fmt_flows_md
        elif cmd == "get-flow":
            require_callables(refero, ("refero_get_flow",))
            ids = args.flow_ids
            data = refero.refero_get_flow(
                flow_id=ids[0] if len(ids) == 1 else None,
                flow_ids=ids if len(ids) > 1 else None,
            )
            render_md = fmt_flow_detail_md
        elif cmd == "get-screen":
            ids = args.screen_ids
            if args.content:
                require_callables(refero, ("refero_get_screen_content",))
                data = (
                    refero.refero_get_screen_content(ids[0])
                    if len(ids) == 1
                    else [refero.refero_get_screen_content(i) for i in ids]
                )
            else:
                require_callables(refero, ("refero_get_screen",))
                data = refero.refero_get_screen(
                    screen_id=ids[0] if len(ids) == 1 else None,
                    screen_ids=ids if len(ids) > 1 else None,
                )
            render_md = fmt_single_screen_md
        elif cmd == "similar-screens":
            require_callables(refero, ("refero_get_similar_screens",))
            data = refero.refero_get_similar_screens(
                args.screen_id, limit=args.limit, platform=args.platform
            )
            render_md = fmt_similar_screens_md
        elif cmd == "download-screen":
            require_callables(refero, ("refero_download_screen",))
            ids = args.screen_ids
            out_dir = str(Path(args.output_dir).expanduser())
            data = refero.refero_download_screen(
                screen_id=ids[0] if len(ids) == 1 else None,
                screen_ids=ids if len(ids) > 1 else None,
                output_dir=out_dir,
                all_slices=args.all_slices,
                stitch=args.stitch,
            )
            render_md = fmt_download_md
        elif cmd == "search-site":
            require_callables(refero, ("refero_search_site",))
            data = refero.refero_search_site(args.query, page=args.page, per_page=args.per_page)
            if isinstance(data, dict) and isinstance(data.get("records"), list) and len(data["records"]) > args.per_page:
                data["records"] = data["records"][: args.per_page]
            render_md = lambda d: fmt_sites_or_apps_md(d, "Sites")
        elif cmd == "search-app":
            require_callables(refero, ("refero_search_app",))
            data = refero.refero_search_app(args.query, page=args.page, per_page=args.per_page)
            if isinstance(data, dict) and isinstance(data.get("records"), list) and len(data["records"]) > args.per_page:
                data["records"] = data["records"][: args.per_page]
            render_md = lambda d: fmt_sites_or_apps_md(d, "Apps")
        elif cmd == "catalog":
            require_callables(refero, ("refero_get_catalog",))
            data = refero.refero_get_catalog(args.catalog_type, search=args.search, limit=args.limit)
            render_md = fmt_catalog_md
        else:
            parser.error(f"Unknown command: {cmd}")
            return 2
    except ReferoConfigError as exc:
        _emit_error(fmt, cmd, str(exc))
        return 2
    except Exception as exc:
        _emit_error(fmt, cmd, f"Runtime error: {exc}")
        return 1

    errors = collect_errors(data, cmd=cmd)
    try:
        if fmt == "json":
            print(json.dumps(data, ensure_ascii=False, indent=2))
        else:
            if errors:
                if _has_useful_results(data):
                    print(render_md(data))
                for err in errors:
                    print(f"ERROR: {err}", file=sys.stderr)
            else:
                print(render_md(data))
    except Exception as exc:
        _emit_error(fmt, cmd, f"Formatting error: {exc}")
        return 1

    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
