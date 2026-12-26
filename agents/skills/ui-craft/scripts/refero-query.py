#!/usr/bin/env python3
"""On-demand CLI wrapper for the local Refero dataset, private Google Drive CAS, and proxy server.

Zero external dependencies; works identically from AGY, OMP, or a plain shell
without keeping a global Refero MCP server resident in every session.

Server discovery (AST + SHA-256 inspected, never mtime-based):
  1. $REFERO_MCP_SERVER (explicit path override; invalid override fails closed with exit 2)
  2. $HOME/.local/share/omp/mcp-servers/refero/*/refero_mcp_server.py
     Prefers pinned MIT revision 348a042 (verified SHA-256), then newer capability-set 2.2.1,
     then legacy 2.2.1, then 2.2.0. Under offline mode, 2.2.0 is rejected without importing (exit 2).

Local-first / Zero-Refero-API mode:
  When a local dataset exists at $REFERO_DATA_DIR or ~/storage/projects/design/refero
  (and REFERO_REMOTE is not set to 1), search/metadata/flows/styles resolve strictly locally
  via fast SQLite/JSON indexes, and download-screen resolves via local CAS cache -> private
  Google Drive OAuth ZIP64 HTTP Range fetch (zero calls to official Refero API or CDN).
"""
from __future__ import annotations

import argparse
import ast
import configparser
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
from typing import Any
import urllib.error
import urllib.request
import zlib

SUPPORTED_VERSIONS: tuple[str, ...] = ("2.2.1", "2.2.0")
OFFLINE_CAPABLE_VERSIONS: frozenset[str] = frozenset({"2.2.1"})
PINNED_REVISION = "348a0429b9381a9f4c9270148872974ca0a0aa2c"
PINNED_SERVER_SHA256 = "d96d124d46ac884885cfa81489598fab73600caa3814be7d1738500ceea4b48d"

SAFE_ID_RE = re.compile(r"^[A-Za-z0-9_-]+$")
NUMERIC_ID_RE = re.compile(r"^\d+$")
UUID_RE = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
NON_SCREEN_URL_RE = re.compile(r"/(?:backgrounds|favicon|favicons|icons|logo|logos)/", re.I)

LOCAL_SIMILARITY_SOURCES: frozenset[str] = frozenset(
    {"local_offline_db", "local_offline_catalog", "local_dataset_index"}
)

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


def _env_bool(name: str) -> bool | None:
    raw = os.environ.get(name)
    if raw is None or not raw.strip():
        return None
    val = raw.strip().lower()
    if val in ("1", "true", "yes", "on"):
        return True
    if val in ("0", "false", "no", "off"):
        return False
    raise ReferoConfigError(f"Invalid boolean value for {name}={raw!r} (expected 0/1/true/false)")


def default_server_root() -> Path:
    return Path.home() / ".local" / "share" / "omp" / "mcp-servers" / "refero"


def default_dataset_dir() -> Path:
    return Path.home() / "storage" / "projects" / "design" / "refero"


def _has_dataset_markers(path: Path) -> bool:
    if not path.is_dir():
        return False
    markers = (
        "styles",
        "fleet",
        "_catalogs",
        "local_search_index.sqlite",
        "zip_cas_index.sqlite",
    )
    return any((path / m).exists() for m in markers)


def resolve_data_dir(*, strict: bool = True) -> Path | None:
    """Resolve explicit REFERO_DATA_DIR (fail-closed) or auto-detect ~/storage/projects/design/refero."""
    env_raw = os.environ.get("REFERO_DATA_DIR", "").strip()
    if env_raw:
        p = Path(env_raw).expanduser().resolve()
        if not p.is_dir():
            if strict:
                raise ReferoConfigError(f"REFERO_DATA_DIR does not exist or is not a directory: {p}")
            return None
        return p
    default_dir = default_dataset_dir()
    if _has_dataset_markers(default_dir):
        return default_dir.resolve()
    return None


def is_offline_requested(*, data_dir: Path | None = None) -> bool:
    """Determine whether offline/local-first mode is active.

    Explicit REFERO_OFFLINE always wins. Otherwise, if REFERO_REMOTE=1 is not set,
    an installed local dataset defaults to local-only mode (zero official Refero calls)
    unless an explicit REFERO_MCP_SERVER override without REFERO_DATA_DIR is used.
    """
    explicit_off = _env_bool("REFERO_OFFLINE")
    if explicit_off is not None:
        return explicit_off
    if _env_bool("REFERO_REMOTE") is True:
        return False
    if data_dir is None:
        data_dir = resolve_data_dir(strict=False)
    if data_dir is not None and _has_dataset_markers(data_dir):
        if os.environ.get("REFERO_MCP_SERVER", "").strip() and not os.environ.get("REFERO_DATA_DIR", "").strip():
            return False
        return True
    return False


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def inspect_server_ast(path: Path) -> tuple[str | None, set[str]]:
    """Inspect top-level SERVER_VERSION and defined function names via AST without importing."""
    try:
        source = path.read_text(encoding="utf-8")
        tree = ast.parse(source, filename=str(path))
    except (OSError, UnicodeDecodeError, SyntaxError):
        return None, set()
    version: str | None = None
    funcs: set[str] = set()
    for node in tree.body:
        if isinstance(node, ast.FunctionDef):
            funcs.add(node.name)
        elif isinstance(node, ast.Assign):
            for target in node.targets:
                if isinstance(target, ast.Name) and target.id == "SERVER_VERSION":
                    if isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
                        version = node.value.value
        elif isinstance(node, ast.AnnAssign):
            if isinstance(node.target, ast.Name) and node.target.id == "SERVER_VERSION":
                if isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
                    version = node.value.value
    return version, funcs


def read_server_version_ast(path: Path) -> str | None:
    version, _ = inspect_server_ast(path)
    return version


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
    candidates: list[tuple[int, int, int, str, Path, str]] = []
    for cand in sorted(root.glob("*/refero_mcp_server.py"), key=lambda x: str(x.resolve())):
        if not cand.is_file():
            continue
        ver, funcs = inspect_server_ast(cand)
        if ver not in SUPPORTED_VERSIONS:
            continue
        resolved = cand.resolve()
        ver_rank = SUPPORTED_VERSIONS.index(ver)
        try:
            digest = _sha256_file(resolved)
        except OSError:
            digest = ""
        # 0 = verified pinned MIT 348a042 hash, 1 = other verified candidate
        pin_rank = 0 if (digest == PINNED_SERVER_SHA256) else 1
        # 0 = newer dataset/CAS-capable 2.2.1, 1 = legacy 2.2.1/2.2.0
        has_dataset_caps = "get_refero_data_dir" in funcs and "load_all_links_catalog" in funcs
        cap_rank = 0 if has_dataset_caps else 1
        candidates.append((ver_rank, pin_rank, cap_rank, str(resolved), resolved, ver))

    if not candidates:
        raise ReferoConfigError(
            f"No compatible refero_mcp_server.py ({', '.join(SUPPORTED_VERSIONS)}) found under {root}. "
            "Set REFERO_MCP_SERVER=/path/to/refero_mcp_server.py."
        )

    candidates.sort(key=lambda item: (item[0], item[1], item[2], item[3]))
    _, _, _, _, chosen_path, chosen_ver = candidates[0]

    if offline_requested and chosen_ver not in OFFLINE_CAPABLE_VERSIONS:
        raise ReferoConfigError(
            f"REFERO_OFFLINE=1 requires an offline-capable Refero proxy (2.2.1), "
            f"but only {chosen_ver} was found at {chosen_path}"
        )

    return chosen_path, chosen_ver


def load_refero(path: Path, *, data_dir: Path | None = None, offline: bool | None = None) -> Any:
    if data_dir is not None:
        os.environ["REFERO_DATA_DIR"] = str(data_dir)
    if offline is not None:
        os.environ["REFERO_OFFLINE"] = "1" if offline else "0"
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


# =====================================================================
# Fast Local SQLite Index & Private Google Drive ZIP64 Range Backend
# =====================================================================


def _open_ro_sqlite(path: Path) -> sqlite3.Connection | None:
    if not path.is_file():
        return None
    try:
        return sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    except sqlite3.Error:
        return None


def _local_search_index_path(data_dir: Path | None) -> Path | None:
    if data_dir is None:
        return None
    p = data_dir / "local_search_index.sqlite"
    return p if p.is_file() else None


def _zip_cas_index_path(data_dir: Path | None) -> Path | None:
    if data_dir is None:
        return None
    p = data_dir / "zip_cas_index.sqlite"
    return p if p.is_file() else None


def _gdrive_shards_path(data_dir: Path | None) -> Path | None:
    env_p = os.environ.get("REFERO_GDRIVE_SHARDS", "").strip()
    if env_p:
        p = Path(env_p).expanduser().resolve()
        return p if p.is_file() else None
    if data_dir is None:
        return None
    p = data_dir / "gdrive_shards.json"
    return p if p.is_file() else None


def _local_index_search_screens(
    data_dir: Path,
    query: str,
    *,
    platform: str = "web",
    page: int = 1,
    per_page: int = 10,
) -> dict[str, Any] | None:
    db_path = _local_search_index_path(data_dir)
    conn = _open_ro_sqlite(db_path) if db_path else None
    if conn is None:
        return None
    try:
        terms = [t for t in query.lower().strip().split() if t]
        where = ["platform = ?"]
        params: list[Any] = [platform]
        for term in terms:
            where.append("search_text LIKE ?")
            params.append(f"%{term}%")
        where_sql = " AND ".join(where)
        total = conn.execute(f"SELECT COUNT(*) FROM screens WHERE {where_sql}", params).fetchone()[0]
        offset = (page - 1) * per_page
        rows = conn.execute(
            f"""
            SELECT raw_json FROM screens
            WHERE {where_sql}
            ORDER BY in_cas DESC,
                     CASE metadata_level WHEN 'full' THEN 0 WHEN 'catalog' THEN 1 ELSE 2 END,
                     uuid ASC
            LIMIT ? OFFSET ?
            """,
            [*params, per_page, offset],
        ).fetchall()
        records = [json.loads(r[0]) for r in rows]
        return {
            "source": "local_dataset_index",
            "query": query,
            "platform": platform,
            "page": page,
            "per_page": per_page,
            "total_records": total,
            "records": records,
        }
    except sqlite3.Error:
        return None
    finally:
        conn.close()


def _local_index_get_screen(data_dir: Path, screen_id: str) -> dict[str, Any] | None:
    db_path = _local_search_index_path(data_dir)
    conn = _open_ro_sqlite(db_path) if db_path else None
    if conn is None:
        return None
    try:
        sid = str(screen_id).strip()
        row = conn.execute(
            "SELECT raw_json FROM screens WHERE uuid = ? OR screen_id = ? LIMIT 1",
            (sid.lower(), sid),
        ).fetchone()
        if not row:
            return None
        rec = json.loads(row[0])
        rec.setdefault("source", "local_dataset_index")
        return rec
    except sqlite3.Error:
        return None
    finally:
        conn.close()


def _local_index_similar_screens(
    data_dir: Path,
    screen_id: str,
    *,
    platform: str = "web",
    limit: int = 10,
) -> dict[str, Any] | None:
    db_path = _local_search_index_path(data_dir)
    conn = _open_ro_sqlite(db_path) if db_path else None
    if conn is None:
        return None
    try:
        sid = str(screen_id).strip()
        target = conn.execute(
            "SELECT uuid, screen_id, domain, platform FROM screens WHERE uuid = ? OR screen_id = ? LIMIT 1",
            (sid.lower(), sid),
        ).fetchone()
        if not target:
            return None
        t_uuid, t_sid, t_dom, t_plat = target
        plat = platform or t_plat
        rows = []
        sim_kind = "same_domain"
        if t_dom:
            rows = conn.execute(
                """
                SELECT raw_json FROM screens
                WHERE platform = ? AND domain = ? AND uuid != ? AND screen_id != ?
                ORDER BY in_cas DESC, uuid ASC
                LIMIT ?
                """,
                (plat, t_dom, t_uuid, t_sid, limit),
            ).fetchall()
        if not rows:
            sim_kind = "local_other"
            rows = conn.execute(
                """
                SELECT raw_json FROM screens
                WHERE platform = ? AND uuid != ? AND screen_id != ?
                ORDER BY in_cas DESC, uuid ASC
                LIMIT ?
                """,
                (plat, t_uuid, t_sid, limit),
            ).fetchall()
        return {
            "source": "local_dataset_index",
            "similarity_kind": sim_kind,
            "screen_id": screen_id,
            "platform": plat,
            "count": len(rows),
            "records": [json.loads(r[0]) for r in rows],
        }
    except sqlite3.Error:
        return None
    finally:
        conn.close()


def _local_index_search_flows(
    data_dir: Path,
    query: str,
    *,
    platform: str = "web",
    page: int = 1,
    per_page: int = 10,
) -> dict[str, Any] | None:
    db_path = _local_search_index_path(data_dir)
    conn = _open_ro_sqlite(db_path) if db_path else None
    if conn is None:
        return None
    try:
        terms = [t for t in query.lower().strip().split() if t]
        where = ["platform = ?"]
        params: list[Any] = [platform]
        for term in terms:
            where.append("search_text LIKE ?")
            params.append(f"%{term}%")
        where_sql = " AND ".join(where)
        total = conn.execute(f"SELECT COUNT(*) FROM flows WHERE {where_sql}", params).fetchone()[0]
        offset = (page - 1) * per_page
        rows = conn.execute(
            f"""
            SELECT flow_id, title, site_name, domain, description, step_count, platform
            FROM flows
            WHERE {where_sql}
            ORDER BY step_count DESC, flow_id ASC
            LIMIT ? OFFSET ?
            """,
            [*params, per_page, offset],
        ).fetchall()
        records = []
        for fid, title, sname, dom, desc, steps, plat in rows:
            rec: dict[str, Any] = {
                "id": int(fid) if fid.isdigit() else fid,
                "title": title,
                "description": desc,
                "step_count": steps,
                "platform": plat,
            }
            if plat == "ios":
                rec["app"] = {"name": sname, "store_url": dom}
            else:
                rec["site"] = {"name": sname, "domain": dom}
                rec["domain"] = dom
            records.append(rec)
        return {
            "source": "local_dataset_index",
            "query": query,
            "platform": platform,
            "page": page,
            "per_page": per_page,
            "total_records": total,
            "records": records,
        }
    except sqlite3.Error:
        return None
    finally:
        conn.close()


def _extract_image_url_from_record(rec: dict[str, Any]) -> str | None:
    for key in ("direct_image_url",):
        v = rec.get(key)
        if isinstance(v, str) and v.startswith("http"):
            return v
    u = rec.get("url")
    if isinstance(u, list) and u and isinstance(u[0], str) and u[0].startswith("http"):
        return u[0]
    if isinstance(u, str) and u.startswith("http"):
        return u
    return None


def _is_valid_image_bytes(data: bytes) -> bool:
    if len(data) < 16:
        return False
    if data[:3] == b"\xff\xd8\xff":  # JPEG
        return True
    if data[:8] == b"\x89PNG\r\n\x1a\n":  # PNG
        return True
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":  # WebP
        return True
    if data[:6] in (b"GIF87a", b"GIF89a"):  # GIF
        return True
    return False


def _atomic_write_bytes(dest: Path, data: bytes) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{dest.name}.", suffix=".tmp", dir=str(dest.parent))
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        tmp_path.replace(dest)
    except Exception:
        tmp_path.unlink(missing_ok=True)
        raise


def _parse_iso_expiry(expiry_str: str) -> datetime | None:
    if not expiry_str:
        return None
    s = expiry_str.strip()
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    # Trim nanoseconds (>6 fractional digits) for Python <3.11 / strict parsers
    m = re.match(r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d+))?([+-]\d{2}:\d{2})?$", s)
    if m:
        base, frac, tz = m.groups()
        frac_part = f".{frac[:6]}" if frac else ""
        s = f"{base}{frac_part}{tz or '+00:00'}"
    try:
        dt = datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt
    except ValueError:
        return None


def _read_rclone_drive_token(rclone_cfg: Path, remote_name: str) -> tuple[str | None, bool]:
    """Read OAuth access_token from rclone config without ever logging/printing it.

    Returns (access_token, needs_refresh).
    """
    if not rclone_cfg.is_file():
        return None, False
    cp = configparser.ConfigParser(interpolation=None)
    cp.read(str(rclone_cfg), encoding="utf-8")
    if not cp.has_section(remote_name) or not cp.has_option(remote_name, "token"):
        return None, False
    try:
        tok = json.loads(cp.get(remote_name, "token"))
    except ValueError:
        return None, False
    access_token = str(tok.get("access_token") or "").strip()
    expiry_dt = _parse_iso_expiry(str(tok.get("expiry") or ""))
    now = datetime.now(timezone.utc)
    needs_refresh = (not access_token) or (expiry_dt is None) or ((expiry_dt - now).total_seconds() < 90)
    return access_token or None, needs_refresh


def _find_rclone_bin() -> str | None:
    local_rc = Path.home() / ".local" / "bin" / "rclone"
    if local_rc.is_file() and os.access(local_rc, os.X_OK):
        return str(local_rc)
    return shutil.which("rclone")


def _get_fresh_gdrive_token(rclone_cfg: Path, remote_name: str) -> str:
    token, needs_refresh = _read_rclone_drive_token(rclone_cfg, remote_name)
    if token and not needs_refresh:
        return token
    rclone_bin = _find_rclone_bin()
    if not rclone_bin:
        if token:
            return token
        raise RuntimeError(f"rclone binary not found to refresh OAuth token for remote {remote_name!r}")
    proc = subprocess.run(
        [rclone_bin, "--config", str(rclone_cfg), "about", f"{remote_name}:", "--json"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        timeout=30,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"Failed to refresh Google Drive OAuth token via rclone (exit {proc.returncode})")
    refreshed, _ = _read_rclone_drive_token(rclone_cfg, remote_name)
    if not refreshed:
        raise RuntimeError(f"No valid access_token in {rclone_cfg} after rclone refresh")
    return refreshed


def extract_zip_member_from_range_blob(
    blob: bytes,
    *,
    comp_size: int,
    method: int,
    expected_crc32: int,
) -> bytes:
    """Parse ZIP Local File Header + extract & verify CRC32 from a single Range blob."""
    if len(blob) < 30 or blob[:4] != b"PK\x03\x04":
        raise RuntimeError("Invalid ZIP Local File Header magic in Range response")
    lh_name_len, lh_extra_len = struct.unpack("<HH", blob[26:30])
    data_start = 30 + lh_name_len + lh_extra_len
    data_end = data_start + comp_size
    if len(blob) < data_end:
        raise RuntimeError(f"Truncated Range payload: got {len(blob)} bytes, need {data_end}")
    raw = blob[data_start:data_end]
    if method == 0:
        payload = raw
    elif method == 8:
        payload = zlib.decompress(raw, -15)
    else:
        raise RuntimeError(f"Unsupported ZIP compression method: {method}")
    actual_crc = zlib.crc32(payload) & 0xFFFFFFFF
    if actual_crc != (expected_crc32 & 0xFFFFFFFF):
        raise RuntimeError(f"CRC32 mismatch on extracted asset (got {actual_crc:#x}, expected {expected_crc32:#x})")
    if not _is_valid_image_bytes(payload):
        raise RuntimeError("Extracted ZIP payload is not a valid image (failed magic header check)")
    return payload


def _fetch_cas_from_remote(
    data_dir: Path,
    sha256_hex: str,
) -> tuple[bytes, str] | None:
    """Fetch a single CAS screenshot from configured remote backend (Google Drive Range or SSH CAS)."""
    shards_cfg_path = _gdrive_shards_path(data_dir)
    if not shards_cfg_path:
        return None
    cfg = json.loads(shards_cfg_path.read_text(encoding="utf-8"))
    mode = str(cfg.get("mode") or "oauth").strip().lower()

    if mode == "ssh_cas":
        ssh_host = str(cfg.get("ssh_host") or "").strip()
        remote_root = str(cfg.get("remote_root") or "").strip().rstrip("/")
        if not ssh_host or not remote_root or not re.fullmatch(r"[A-Za-z0-9._@-]+", ssh_host):
            raise RuntimeError(f"Invalid ssh_cas config in {shards_cfg_path}")
        if not re.fullmatch(r"[0-9a-f]{64}", sha256_hex.lower()):
            raise RuntimeError(f"Invalid sha256 key: {sha256_hex!r}")
        remote_file = f"{remote_root}/{sha256_hex[:2].lower()}/{sha256_hex.lower()}.jpg"
        proc = subprocess.run(
            ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", ssh_host, "--", "cat", remote_file],
            capture_output=True,
            timeout=30,
            check=False,
        )
        if proc.returncode != 0 or not proc.stdout:
            return None
        if not _is_valid_image_bytes(proc.stdout):
            raise RuntimeError(f"Invalid image payload from ssh_cas {ssh_host}:{remote_file}")
        return proc.stdout, "ssh_cas"

    zip_db = _zip_cas_index_path(data_dir)
    if not zip_db:
        return None

    conn = _open_ro_sqlite(zip_db)
    if conn is None:
        return None
    try:
        row = conn.execute(
            "SELECT shard_key, loc_off, comp_size, method, crc32, name_len FROM entries WHERE sha256 = ? LIMIT 1",
            (sha256_hex.lower(),),
        ).fetchone()
    finally:
        conn.close()
    if not row:
        return None

    shard_key, loc_off, comp_size, method, crc32_val, name_len = row
    shards_map = cfg.get("shards") or {}
    file_id = str(shards_map.get(shard_key) or "").strip()
    if not file_id:
        raise RuntimeError(f"Shard {shard_key!r} is not configured in {shards_cfg_path}")

    headers = {"User-Agent": "refero-query/1.0"}
    # Local header = 30 + name_len + extra_len (ZIP64 extra <= 32 bytes; pad 256 bytes safely)
    range_end = loc_off + 30 + int(name_len) + 256 + int(comp_size) - 1
    headers["Range"] = f"bytes={loc_off}-{range_end}"

    if mode == "oauth":
        remote_name = str(cfg.get("remote_name") or "refero-gdrive")
        rclone_cfg = Path(str(cfg.get("rclone_config") or "~/.secrets/rclone-refero.conf")).expanduser()
        token = _get_fresh_gdrive_token(rclone_cfg, remote_name)
        url = f"https://www.googleapis.com/drive/v3/files/{file_id}?alt=media"
        headers["Authorization"] = f"Bearer {token}"
        storage_tag = "gdrive_oauth_range"
    elif mode == "public_link":
        url = f"https://drive.usercontent.google.com/download?id={file_id}&export=download&confirm=t"
        storage_tag = "gdrive_link_range"
    else:
        raise RuntimeError(f"Unsupported gdrive_shards mode: {mode!r}")

    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=45) as resp:
            blob = resp.read()
    except urllib.error.HTTPError as exc:
        raise RuntimeError(f"Google Drive Range fetch failed for shard {shard_key}: HTTP {exc.code}") from exc

    payload = extract_zip_member_from_range_blob(
        blob,
        comp_size=int(comp_size),
        method=int(method),
        expected_crc32=int(crc32_val),
    )
    return payload, storage_tag


def _local_and_gdrive_download_screens(
    data_dir: Path,
    screen_ids: list[str],
    output_dir: Path,
    *,
    refero_mod: Any | None = None,
    allow_remote_fallback: bool = False,
) -> dict[str, Any]:
    """Resolve screen UUIDs locally and fetch full-res JPGs from local CAS or private Google Drive Range."""
    output_dir.mkdir(parents=True, exist_ok=True)
    files: list[dict[str, Any]] = []
    failures: list[dict[str, Any]] = []

    for sid in screen_ids:
        rec = _local_index_get_screen(data_dir, sid)
        if rec is None and refero_mod is not None and callable(getattr(refero_mod, "refero_get_screen", None)):
            maybe = refero_mod.refero_get_screen(screen_id=sid)
            if isinstance(maybe, dict) and not maybe.get("error"):
                rec = maybe
        if rec is None:
            failures.append({"screen_id": sid, "error": "Screen not found in local dataset index"})
            continue

        img_url = _extract_image_url_from_record(rec)
        if not img_url:
            failures.append({"screen_id": sid, "error": "Screen record has no image URL"})
            continue

        sha = hashlib.sha256(img_url.encode("utf-8")).hexdigest()
        cas_path = data_dir / "fleet" / "images" / sha[:2] / f"{sha}.jpg"
        uid = str(rec.get("uuid") or sid)
        out_file = output_dir / f"screen_{uid}.jpg"

        try:
            if cas_path.is_file() and cas_path.stat().st_size > 0:
                data = cas_path.read_bytes()
                _atomic_write_bytes(out_file, data)
                files.append(
                    {
                        "screen_id": sid,
                        "uuid": uid,
                        "saved_to": str(out_file),
                        "file_size_kb": round(len(data) / 1024, 2),
                        "storage": "local_cas",
                    }
                )
                continue

            fetched = _fetch_cas_from_remote(data_dir, sha)
            if fetched is not None:
                data, storage_tag = fetched
                # Cache locally into CAS so subsequent fetches are 0 ms offline
                _atomic_write_bytes(cas_path, data)
                _atomic_write_bytes(out_file, data)
                files.append(
                    {
                        "screen_id": sid,
                        "uuid": uid,
                        "saved_to": str(out_file),
                        "file_size_kb": round(len(data) / 1024, 2),
                        "storage": storage_tag,
                    }
                )
                continue

            if allow_remote_fallback and refero_mod is not None and callable(getattr(refero_mod, "refero_download_screen", None)):
                res = refero_mod.refero_download_screen(screen_id=sid, output_dir=str(output_dir))
                if isinstance(res, dict) and res.get("files"):
                    files.extend(res["files"])
                    continue

            failures.append(
                {
                    "screen_id": sid,
                    "error": (
                        "Image not found in local CAS or Google Drive ZIP index "
                        f"(sha256={sha[:12]}...; check 'refero-query.py doctor')"
                    ),
                }
            )
        except Exception as exc:
            failures.append({"screen_id": sid, "error": str(exc)})

    status = "completed" if not failures else ("partial" if files else "failed")
    return {
        "status": status,
        "output_directory": str(output_dir),
        "total_downloaded": len(files),
        "total_failed": len(failures),
        "files": files,
        "failures": failures,
    }


def _filter_non_screen_records(data: Any) -> Any:
    """Filter decorative /backgrounds/ and /favicon/ entries leaked by upstream all_links fallback."""
    if not isinstance(data, dict) or not isinstance(data.get("records"), list):
        return data
    if data.get("source") != "local_offline_catalog":
        return data
    filtered = []
    for r in data["records"]:
        if isinstance(r, dict):
            url = _extract_image_url_from_record(r) or ""
            if url and NON_SCREEN_URL_RE.search(url):
                continue
        filtered.append(r)
    out = dict(data)
    out["records"] = filtered
    return out


# =====================================================================
# Surgical Mojibake Repair
# =====================================================================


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
    """Repair literal \\uXXXX runs representing UTF-8-as-Latin-1/CP1252 mojibake."""
    if "\\u" not in text:
        return text
    out: list[str] = []
    n = len(text)
    i = 0
    while i < n:
        if i + 6 <= n and text[i : i + 2] == "\\u":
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
    """Surgically repair reversible UTF-8-as-Latin-1/CP1252 mojibake sequences."""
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
                    if decoded.encode("utf-8") == bytes(raw):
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


# =====================================================================
# Payload Validation & Formatting
# =====================================================================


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
                k in it for k in ("id", "uuid", "screen_id", "flow_id", "screenshots", "site", "app", "page_url", "direct_image_url")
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


def _record_display_name(r: dict[str, Any]) -> str:
    site = r.get("site")
    app = r.get("app")
    return (
        (site.get("name") if isinstance(site, dict) else None)
        or (app.get("name") if isinstance(app, dict) else None)
        or r.get("domain")
        or f"Screen {r.get('uuid') or r.get('id') or '?'}"
    ).strip()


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
        name = _record_display_name(r)
        title = (r.get("page_title") or r.get("title") or "").strip()
        img = r.get("direct_image_url") or ""
        meta = _format_id_pair(uuid, sid)
        tags: list[str] = []
        if r.get("metadata_level"):
            tags.append(str(r["metadata_level"]))
        if r.get("in_cas") is True:
            tags.append("cas")
        tag_str = f" [{' '.join(tags)}]" if tags else ""
        lines.append(f"- **{name}** {meta}{tag_str}" + (f" — {title}" if title else ""))
        if img:
            lines.append(f"  - image: {img}")
    return "\n".join(lines)


def fmt_similar_screens_md(data: dict[str, Any]) -> str:
    records = data.get("records") or []
    source = data.get("source") or "remote_api"
    sim_kind = data.get("similarity_kind")
    lines = [f"# Refero Similar Screens ({len(records)} shown)"]
    lines.append(f"> Source: `{source}`" + (f" · kind: `{sim_kind}`" if sim_kind else ""))
    if source in LOCAL_SIMILARITY_SOURCES or sim_kind in ("same_domain", "local_other"):
        lines.append(
            "> Note: Local offline fallback returns same-domain/local records; "
            "this is NOT proven visual similarity."
        )
    for r in records:
        if not isinstance(r, dict):
            continue
        sid = r.get("id")
        uuid = r.get("uuid")
        name = _record_display_name(r)
        title = (r.get("page_title") or r.get("title") or "").strip()
        img = r.get("direct_image_url") or ""
        meta = _format_id_pair(uuid, sid)
        lines.append(f"- **{name}** {meta}" + (f" — {title}" if title else ""))
        if img:
            lines.append(f"  - image: {img}")
    return "\n".join(lines)


def fmt_styles_md(data: dict[str, Any]) -> str:
    styles = data.get("styles") or []
    lines = [
        f"# Refero Styles ({data.get('count', len(styles))} / {data.get('total_cached', '?')} in catalog)"
    ]
    for s in styles:
        if not isinstance(s, dict):
            continue
        lines.append(f"- **{s.get('siteName', 'Unknown')}** · `{s.get('id', '')}` · {s.get('url', '')}")
    return "\n".join(lines)


def fmt_flows_md(data: dict[str, Any]) -> str:
    records = data.get("records") or []
    total = _extract_total_count(data)
    lines = [
        f"# Refero Flows ({len(records)} shown"
        + (f" / {total} total" if total is not None else "")
        + ")"
    ]
    if data.get("source"):
        lines.append(f"> Source: `{data['source']}`")
    for r in records:
        if not isinstance(r, dict):
            continue
        fid = r.get("id", "?")
        title = r.get("title") or r.get("name") or f"Flow {fid}"
        site = r.get("site")
        app = r.get("app")
        sname = (
            (site.get("name") if isinstance(site, dict) else None)
            or (app.get("name") if isinstance(app, dict) else None)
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
    app = item.get("app")
    sname = (
        (site.get("name") if isinstance(site, dict) else None)
        or (app.get("name") if isinstance(app, dict) else None)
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
        img = _extract_image_url_from_record(scr) or ""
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

    shown_label = (
        f"{len(entries)} records shown"
        if unique_names and len(unique_names) != len(entries)
        else f"{len(entries)} shown"
    )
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
        domain = item.get("domain") or item.get("store_url") or item.get("url") or ""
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

    name = _record_display_name(item)
    meta = _format_id_pair(item.get("uuid"), item.get("id", item.get("screen_id")))
    lines = [f"## {name} {meta}"]

    if item.get("metadata_level"):
        lines.append(f"- metadata_level: `{item['metadata_level']}`" + (" (CAS indexed)" if item.get("in_cas") else ""))
    title = (item.get("page_title") or item.get("title") or "").strip()
    if title:
        lines.append(f"- title: {title}")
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
        stor = f" [{f['storage']}]" if f.get("storage") else ""
        lines.append(f"- saved `{f.get('screen_id')}` -> `{path}` ({f.get('file_size_kb', '?')} KB){stor}")
    for fail in data.get("failures") or []:
        sid = fail.get("screen_id")
        err = _numeric_id_hint(sid, str(fail.get("error", "")))
        lines.append(f"- FAILED `{sid}`: {err}")
    return "\n".join(lines)


# =====================================================================
# Doctor Diagnostics
# =====================================================================


def _check_sqlite_valid(db_path: Path, required_tables: tuple[str, ...] = ()) -> bool:
    if not db_path.is_file():
        return False
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        try:
            tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
            if required_tables:
                return all(t in tables for t in required_tables)
            return True
        finally:
            conn.close()
    except sqlite3.Error:
        return False


def _sqlite_count(db_path: Path, table: str) -> int:
    conn = _open_ro_sqlite(db_path)
    if conn is None:
        return 0
    try:
        return int(conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0])
    except sqlite3.Error:
        return 0
    finally:
        conn.close()


def _check_json_list_valid(path: Path) -> bool:
    if not path.is_file():
        return False
    try:
        parsed = json.loads(path.read_text(encoding="utf-8"))
        return isinstance(parsed, list)
    except (OSError, ValueError):
        return False


def _inspect_gdrive_status(data_dir: Path | None) -> dict[str, Any]:
    shards_path = _gdrive_shards_path(data_dir)
    if not shards_path:
        return {"configured": False, "mode": None, "shards_count": 0, "oauth_ready": False}
    try:
        cfg = json.loads(shards_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"configured": False, "mode": "invalid", "shards_count": 0, "oauth_ready": False}
    shards = cfg.get("shards") if isinstance(cfg.get("shards"), dict) else {}
    configured_shards = sum(1 for v in shards.values() if isinstance(v, str) and v.strip())
    mode = str(cfg.get("mode") or "oauth").strip().lower()
    oauth_ready = False
    if mode == "oauth":
        remote_name = str(cfg.get("remote_name") or "refero-gdrive")
        rclone_cfg = Path(str(cfg.get("rclone_config") or "~/.secrets/rclone-refero.conf")).expanduser()
        tok, _ = _read_rclone_drive_token(rclone_cfg, remote_name)
        oauth_ready = bool(tok)
    elif mode == "public_link":
        oauth_ready = configured_shards > 0
    elif mode == "ssh_cas":
        ssh_host = str(cfg.get("ssh_host") or "").strip()
        remote_root = str(cfg.get("remote_root") or "").strip()
        configured_shards = 1 if (ssh_host and remote_root) else 0
        oauth_ready = bool(ssh_host and remote_root)
    return {
        "configured": configured_shards > 0,
        "mode": mode,
        "shards_count": configured_shards,
        "oauth_ready": oauth_ready,
    }


def run_doctor(*, search_root: Path | None = None) -> dict[str, Any]:
    data_dir = resolve_data_dir(strict=True)
    offline_req = is_offline_requested(data_dir=data_dir)
    server_path, server_version = locate_server_module(
        offline_requested=offline_req,
        search_root=search_root,
    )
    server_sha = _sha256_file(server_path)

    # Legacy server-relative mirror paths (preserved for backward compatibility)
    legacy_data = server_path.parent / "data"
    db_path = legacy_data / "refero_local.db"
    styles_index = legacy_data / "styles" / "index.json"
    catalogs_dir = legacy_data / "catalogs"
    catalog_files = [
        catalogs_dir / "sites.json",
        catalogs_dir / "apps.json",
        catalogs_dir / "sites_full.json",
    ]
    media_dir = legacy_data / "media"

    db_present = db_path.is_file()
    styles_present = styles_index.is_file()
    catalogs_present = any(p.is_file() for p in catalog_files)
    media_present = media_dir.is_dir() and any(media_dir.iterdir())

    db_valid = _check_sqlite_valid(db_path) if db_present else False
    styles_valid = _check_json_list_valid(styles_index) if styles_present else False
    catalogs_valid = any(_check_json_list_valid(p) for p in catalog_files) if catalogs_present else False
    media_valid = media_present and any(p.is_file() for p in media_dir.rglob("*"))

    # New separated dataset (REFERO_DATA_DIR / ~/storage/projects/design/refero)
    ds_styles_count = 0
    ds_flows_count = 0
    ds_screens_count = 0
    ds_zip_cas_count = 0
    ds_local_cas_files = 0
    ds_catalogs_valid = False
    ds_styles_index_valid = False
    ds_search_index_valid = False
    ds_zip_cas_valid = False

    if data_dir is not None:
        s_idx = data_dir / "styles" / "index.json"
        if s_idx.is_file():
            try:
                parsed_styles = json.loads(s_idx.read_text(encoding="utf-8"))
                if isinstance(parsed_styles, list):
                    ds_styles_index_valid = len(parsed_styles) > 0
                    ds_styles_count = len(parsed_styles)
            except (OSError, ValueError):
                pass
        elif (data_dir / "styles").is_dir():
            ds_styles_count = sum(1 for p in (data_dir / "styles").iterdir() if p.is_dir() and (p / "spec.json").is_file())

        search_db = data_dir / "local_search_index.sqlite"
        if _check_sqlite_valid(search_db, ("screens", "flows")):
            ds_search_index_valid = True
            ds_screens_count = _sqlite_count(search_db, "screens")
            ds_flows_count = _sqlite_count(search_db, "flows")
        elif (data_dir / "fleet" / "flows").is_dir():
            ds_flows_count = sum(1 for _ in (data_dir / "fleet" / "flows").glob("*.json"))

        zip_db = data_dir / "zip_cas_index.sqlite"
        if _check_sqlite_valid(zip_db, ("entries", "shards")):
            ds_zip_cas_valid = True
            ds_zip_cas_count = _sqlite_count(zip_db, "entries")

        cas_img_dir = data_dir / "fleet" / "images"
        if cas_img_dir.is_dir():
            ds_local_cas_files = sum(1 for p in cas_img_dir.rglob("*.jpg") if p.is_file())

        cat_dir = data_dir / "_catalogs"
        ds_catalogs_valid = any(
            _check_json_list_valid(cat_dir / name)
            for name in ("sites_available.json", "apps_available.json", "sites_full.json", "sites.json", "apps.json")
        )

    gdrive_info = _inspect_gdrive_status(data_dir)

    return {
        "server_version": server_version,
        "server_path": str(server_path),
        "server_sha256": server_sha,
        "server_revision_pinned": server_sha == PINNED_SERVER_SHA256,
        "offline_requested": offline_req,
        "offline_supported": server_version in OFFLINE_CAPABLE_VERSIONS,
        "data_dir": str(data_dir) if data_dir else None,
        "mirror": {
            "database": db_present,
            "styles": styles_present or ds_styles_count > 0,
            "catalogs": catalogs_present or ds_catalogs_valid,
            "media": media_present or ds_local_cas_files > 0,
        },
        "mirror_valid": {
            "database": db_valid,
            "styles": styles_valid or ds_styles_index_valid or ds_styles_count > 0,
            "catalogs": catalogs_valid or ds_catalogs_valid,
            "media": media_valid or ds_local_cas_files > 0,
        },
        "dataset": {
            "detected": data_dir is not None,
            "styles_count": ds_styles_count,
            "flows_count": ds_flows_count,
            "screens_indexed": ds_screens_count,
            "search_index_valid": ds_search_index_valid,
            "catalogs_valid": ds_catalogs_valid,
            "zip_cas_valid": ds_zip_cas_valid,
            "zip_cas_entries": ds_zip_cas_count,
            "local_cas_cached_files": ds_local_cas_files,
            "gdrive": gdrive_info,
        },
        "capabilities": {
            "styles": ds_styles_count > 0 or styles_valid or not offline_req,
            "flows": ds_flows_count > 0 or db_valid or not offline_req,
            "screen_search": ds_search_index_valid or ds_catalogs_valid or db_valid or not offline_req,
            "product_catalog": ds_catalogs_valid or catalogs_valid or not offline_req,
            "local_images": ds_local_cas_files > 0 or media_valid,
            "gdrive_range_images": (
                (ds_zip_cas_valid and gdrive_info["configured"] and gdrive_info["oauth_ready"])
                or (gdrive_info["mode"] == "ssh_cas" and gdrive_info["configured"])
            ),
        },
        "token_configured": bool(os.environ.get("REFERO_TOKEN", "").strip()),
    }


def fmt_doctor_md(data: dict[str, Any]) -> str:
    m = data["mirror"]
    mv = data["mirror_valid"]
    ds = data.get("dataset") or {}
    gd = ds.get("gdrive") or {}
    caps = data.get("capabilities") or {}
    lines = [
        "# Refero CLI Doctor",
        f"- server_version: `{data['server_version']}` (pinned_348a042=`{data.get('server_revision_pinned')}`)",
        f"- server_path: `{data['server_path']}`",
        f"- offline_requested: `{data['offline_requested']}` (offline_supported=`{data['offline_supported']}`)",
        f"- data_dir: `{data.get('data_dir')}`",
        f"- token_configured: `{data['token_configured']}`",
        (
            "- mirror (present / valid): "
            f"database={m['database']}/{mv['database']}, "
            f"styles={m['styles']}/{mv['styles']}, "
            f"catalogs={m['catalogs']}/{mv['catalogs']}, "
            f"media={m['media']}/{mv['media']}"
        ),
        (
            "- dataset: "
            f"styles={ds.get('styles_count', 0)}, "
            f"flows={ds.get('flows_count', 0)}, "
            f"screens_indexed={ds.get('screens_indexed', 0)}, "
            f"zip_cas_entries={ds.get('zip_cas_entries', 0)}, "
            f"local_cas_cached={ds.get('local_cas_cached_files', 0)}"
        ),
        (
            "- gdrive_range: "
            f"configured={gd.get('configured', False)}, "
            f"mode={gd.get('mode')}, "
            f"shards={gd.get('shards_count', 0)}, "
            f"oauth_ready={gd.get('oauth_ready', False)}"
        ),
        "- capabilities: " + ", ".join(f"{k}={v}" for k, v in caps.items()),
    ]
    return "\n".join(lines)


# =====================================================================
# Argument Validation & Styles Helpers
# =====================================================================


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


def _search_styles_single_pass(refero: Any, query: str, limit: int, *, offline: bool) -> dict[str, Any]:
    """Single-pass styles catalog load + honest matching across siteName/url/description/tags."""
    load_fn = getattr(refero, "load_styles_catalog", None)
    style_cache = getattr(refero, "STYLE_CACHE", None)
    if callable(load_fn) and isinstance(style_cache, dict):
        if not style_cache:
            try:
                load_fn(max_pages=1)
            except TypeError:
                load_fn()
        if not style_cache:
            if offline:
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
        description="On-demand CLI for Refero UI/UX screens, design systems, flows, and private Google Drive CAS.",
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
        help="List or filter design systems from the local mirror (1,342 styles) or featured catalog.",
    )
    s_sty.add_argument("query", nargs="?", default="", help="Optional filter (brand/site name, URL, tags, description).")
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
        help="Fetch similar screens for a screen UUID (local fallback is same-domain/local, not visual similarity).",
    )
    sim.add_argument("screen_id", help="Target screen UUID (legacy numeric ID also accepted).")
    sim.add_argument("--platform", choices=("web", "ios"), default="web")
    sim.add_argument("--limit", type=int, default=10)

    d_scr = sub.add_parser(
        "download-screen",
        parents=[fmt_parent],
        help="Download full-resolution screenshot JPG(s) to an explicit absolute --output-dir.",
    )
    d_scr.add_argument("screen_ids", nargs="+", help="One or more screen UUIDs (legacy numeric IDs also accepted).")
    d_scr.add_argument(
        "--output-dir",
        required=True,
        help="Explicit absolute destination directory (required; never defaults to cwd).",
    )
    d_scr.add_argument("--all-slices", action="store_true", help="Download all vertical slices (remote mode).")
    d_scr.add_argument("--stitch", action="store_true", help="Stitch vertical slices (requires Pillow, remote mode).")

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

    sub.add_parser("doctor", parents=[fmt_parent], help="Run local zero-network server, dataset & Google Drive CAS diagnostics.")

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
        data_dir = resolve_data_dir(strict=True)
        offline = is_offline_requested(data_dir=data_dir)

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
            raw_out = str(args.output_dir).strip()
            if not raw_out:
                raise ReferoConfigError("--output-dir must be a non-empty absolute directory path")
            expanded_out = Path(raw_out).expanduser()
            if not expanded_out.is_absolute():
                raise ReferoConfigError(f"--output-dir must be an absolute path (got {raw_out!r})")
            args.output_dir = str(expanded_out)
        elif cmd in ("search-site", "search-app"):
            _positive_int("page", args.page)
            _positive_int("per-page", args.per_page)
        elif cmd == "catalog":
            _positive_int("limit", args.limit)

        server_path, _server_ver = locate_server_module(offline_requested=offline)
        refero = load_refero(server_path, data_dir=data_dir, offline=offline)
    except ReferoConfigError as exc:
        _emit_error(fmt, cmd, str(exc))
        return 2

    try:
        has_local_index = data_dir is not None and _local_search_index_path(data_dir) is not None

        if cmd == "search-screens":
            data = None
            if offline and has_local_index and data_dir is not None:
                data = _local_index_search_screens(
                    data_dir, args.query, platform=args.platform, page=args.page, per_page=args.per_page
                )
            if data is None:
                require_callables(refero, ("refero_search_screens",))
                data = refero.refero_search_screens(
                    args.query, platform=args.platform, order=args.order, page=args.page, per_page=args.per_page
                )
                data = _filter_non_screen_records(data)
                if isinstance(data, dict) and isinstance(data.get("records"), list) and len(data["records"]) > args.per_page:
                    data["records"] = data["records"][: args.per_page]
            render_md = fmt_screens_md

        elif cmd == "search-styles":
            data = _search_styles_single_pass(refero, args.query, args.limit, offline=offline)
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
            data = None
            if offline and has_local_index and data_dir is not None:
                data = _local_index_search_flows(data_dir, args.query, platform=args.platform, page=args.page)
            if data is None:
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
            if offline and has_local_index and data_dir is not None:
                items = []
                for sid in ids:
                    rec = _local_index_get_screen(data_dir, sid)
                    if rec is not None:
                        items.append(rec)
                    else:
                        items.append({"error": "Screen not found in local dataset index", "screen_id": sid})
                data = items[0] if len(items) == 1 else items
            elif args.content:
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
            data = None
            if offline and has_local_index and data_dir is not None:
                data = _local_index_similar_screens(
                    data_dir, args.screen_id, platform=args.platform, limit=args.limit
                )
            if data is None:
                require_callables(refero, ("refero_get_similar_screens",))
                data = refero.refero_get_similar_screens(
                    args.screen_id, limit=args.limit, platform=args.platform
                )
            render_md = fmt_similar_screens_md

        elif cmd == "download-screen":
            ids = args.screen_ids
            out_dir = Path(args.output_dir)
            use_local_cas_engine = (
                data_dir is not None
                and (_local_search_index_path(data_dir) is not None or _zip_cas_index_path(data_dir) is not None)
                and not args.all_slices
                and not args.stitch
            )
            if use_local_cas_engine and data_dir is not None:
                data = _local_and_gdrive_download_screens(
                    data_dir,
                    ids,
                    out_dir,
                    refero_mod=refero,
                    allow_remote_fallback=not offline,
                )
            else:
                require_callables(refero, ("refero_download_screen",))
                data = refero.refero_download_screen(
                    screen_id=ids[0] if len(ids) == 1 else None,
                    screen_ids=ids if len(ids) > 1 else None,
                    output_dir=str(out_dir),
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
