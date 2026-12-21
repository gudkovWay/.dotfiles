#!/usr/bin/env python3
"""On-demand CLI wrapper for the local Refero MCP proxy server.

Zero external dependencies; works identically from AGY, OMP, or a plain shell
without keeping a global Refero MCP server resident in every session.

Locates `refero_mcp_server.py` dynamically via:
  1. $REFERO_MCP_SERVER (explicit path override)
  2. $HOME/.local/share/omp/mcp-servers/refero/*/refero_mcp_server.py
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import os
from pathlib import Path
import sys
from typing import Any


def locate_server_module() -> Path:
    override = os.environ.get("REFERO_MCP_SERVER", "").strip()
    if override:
        p = Path(override).expanduser().resolve()
        if p.is_file():
            return p
        raise FileNotFoundError(f"REFERO_MCP_SERVER not found: {p}")

    root = Path.home() / ".local" / "share" / "omp" / "mcp-servers" / "refero"
    candidates = sorted(
        root.glob("*/refero_mcp_server.py"),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    if not candidates:
        raise FileNotFoundError(
            f"refero_mcp_server.py not found under {root}. "
            "Set REFERO_MCP_SERVER=/path/to/refero_mcp_server.py."
        )
    return candidates[0]


def load_refero() -> Any:
    path = locate_server_module()
    spec = importlib.util.spec_from_file_location("refero_mcp_server", path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Failed to load module spec from {path}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def check_error(data: Any) -> str | None:
    if isinstance(data, dict):
        if "error" in data:
            status = data.get("status_code")
            msg = str(data["error"])
            if status in (401, 403):
                return f"{msg} (HTTP {status} — set REFERO_TOKEN in env if authenticated access is required)"
            return f"{msg} (HTTP {status})" if status else msg
        if data.get("total_failed") and not data.get("total_downloaded"):
            return f"All downloads failed: {data.get('failures')}"
    elif isinstance(data, str) and data.startswith("# ERROR:"):
        return data.splitlines()[0]
    elif isinstance(data, list) and data and all(isinstance(x, dict) and "error" in x for x in data):
        return "; ".join(str(x["error"]) for x in data)
    return None


def fmt_screens_md(data: dict[str, Any]) -> str:
    records = data.get("records") or []
    lines = [
        f"# Refero Screens ({len(records)} shown"
        + (f" / {data.get('total_records')} total" if data.get("total_records") is not None else "")
        + ")"
    ]
    if data.get("source"):
        lines.append(f"> Source: `{data['source']}`")
    for r in records:
        sid = r.get("id") or r.get("uuid") or "?"
        site = r.get("site")
        name = ((site.get("name") if isinstance(site, dict) else None) or r.get("domain") or f"Screen {sid}").strip()
        title = (r.get("page_title") or "").strip()
        img = r.get("direct_image_url") or ""
        uuid = r.get("uuid") or ""
        meta = f"`{sid}`" + (f" (`{uuid}`)" if uuid and str(uuid) != str(sid) else "")
        lines.append(f"- **{name}** {meta}" + (f" — {title}" if title else ""))
        if img:
            lines.append(f"  - image: {img}")
    return "\n".join(lines)


def fmt_styles_md(data: dict[str, Any]) -> str:
    styles = data.get("styles") or []
    lines = [f"# Refero Styles ({data.get('count', len(styles))} / {data.get('total_cached', '?')} cached)"]
    for s in styles:
        lines.append(f"- **{s.get('siteName', 'Unknown')}** · `{s.get('id', '')}` · {s.get('url', '')}")
    return "\n".join(lines)


def fmt_flows_md(data: dict[str, Any]) -> str:
    records = data.get("records") or []
    lines = [f"# Refero Flows ({len(records)} shown)"]
    for r in records:
        fid = r.get("id", "?")
        title = r.get("title") or r.get("name") or f"Flow {fid}"
        site = r.get("site")
        sname = (site.get("name") if isinstance(site, dict) else None) or r.get("site_name") or r.get("domain") or ""
        steps = r.get("step_count") or len(r.get("screenshots") or [])
        lines.append(f"- **{title}** (`{fid}`)" + (f" · {sname}" if sname else "") + (f" · {steps} steps" if steps else ""))
    return "\n".join(lines)


def fmt_catalog_md(data: dict[str, Any]) -> str:
    items = data.get("results") or []
    lines = [
        f"# Refero Catalog: {data.get('catalog_type', 'sites')} "
        f"({len(items)} shown / {data.get('total_in_catalog', len(items))} matching)"
    ]
    for item in items:
        name = item.get("name") or item.get("title") or "Unknown"
        domain = item.get("domain") or item.get("url") or ""
        desc = (item.get("description") or "").strip().replace("\n", " ")
        if len(desc) > 110:
            desc = desc[:107] + "..."
        extra = f" ({domain})" if domain else ""
        lines.append(f"- **{name}**{extra}" + (f" — {desc}" if desc else ""))
    return "\n".join(lines)


def fmt_single_screen_md(item: Any) -> str:
    if isinstance(item, list):
        return "\n\n".join(fmt_single_screen_md(x) for x in item)
    if not isinstance(item, dict):
        return str(item)
    if "error" in item:
        return f"ERROR ({item.get('screen_id', '?')}): {item['error']}"
    site = item.get("site")
    name = (site.get("name") if isinstance(site, dict) else None) or item.get("domain") or f"Screen {item.get('id', item.get('screen_id'))}"
    lines = [f"## {name} (`{item.get('id', item.get('screen_id', ''))}` / `{item.get('uuid', '')}`)"]
    if item.get("page_url"):
        lines.append(f"- page: {item['page_url']}")
    if item.get("direct_image_url"):
        lines.append(f"- image: {item['direct_image_url']}")
    if item.get("fonts"):
        fonts = [f.get("display_name") or f.get("name") if isinstance(f, dict) else str(f) for f in item["fonts"]]
        lines.append(f"- fonts: {', '.join(x for x in fonts if x)}")
    if item.get("design_patterns"):
        pats = [p.get("name") if isinstance(p, dict) else str(p) for p in item["design_patterns"]]
        lines.append(f"- patterns: {', '.join(x for x in pats if x)}")
    if item.get("page_elements"):
        elems = [e.get("name") if isinstance(e, dict) else str(e) for e in item["page_elements"]]
        lines.append(f"- elements: {', '.join(x for x in elems if x)}")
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
        lines.append(f"- FAILED `{fail.get('screen_id')}`: {fail.get('error')}")
    return "\n".join(lines)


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

    s_sty = sub.add_parser("search-styles", parents=[fmt_parent], help="Search design systems on styles.refero.design.")
    s_sty.add_argument("query", nargs="?", default="", help="Optional keyword filter.")
    s_sty.add_argument("--limit", type=int, default=10)

    g_sty = sub.add_parser("get-style", parents=[fmt_parent], help="Fetch DESIGN.md / JSON spec for style ID(s) or name(s).")
    g_sty.add_argument("style_ids", nargs="+", help="One or more style UUIDs or names.")

    s_flw = sub.add_parser("search-flows", parents=[fmt_parent], help="Search multi-step user journey flows.")
    s_flw.add_argument("query", help="Journey topic (e.g. onboarding, checkout).")
    s_flw.add_argument("--platform", choices=("web", "ios"), default="web")
    s_flw.add_argument("--page", type=int, default=1)

    g_scr = sub.add_parser("get-screen", parents=[fmt_parent], help="Fetch metadata and CDN URLs for screen ID(s)/UUID(s).")
    g_scr.add_argument("screen_ids", nargs="+", help="One or more numeric screen IDs or UUIDs.")
    g_scr.add_argument("--content", action="store_true", help="Extract structured design content (fonts, palette, patterns).")

    d_scr = sub.add_parser("download-screen", parents=[fmt_parent], help="Download full-resolution screenshot JPG(s) to disk.")
    d_scr.add_argument("screen_ids", nargs="+", help="One or more numeric screen IDs or UUIDs.")
    d_scr.add_argument("--output-dir", default=None, help="Destination directory (default: ./screenshots).")
    d_scr.add_argument("--all-slices", action="store_true", help="Download all vertical slices.")
    d_scr.add_argument("--stitch", action="store_true", help="Stitch vertical slices (requires Pillow).")

    cat = sub.add_parser("catalog", parents=[fmt_parent], help="Query static Refero sites/apps catalog (zero auth).")
    cat.add_argument("--type", dest="catalog_type", choices=("sites", "apps"), default="sites")
    cat.add_argument("--search", default="", help="Optional substring filter.")
    cat.add_argument("--limit", type=int, default=20)

    return p


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        refero = load_refero()
    except Exception as exc:
        print(f"refero-query: {exc}", file=sys.stderr)
        return 2

    cmd = args.cmd
    if cmd == "search-screens":
        data = refero.refero_search_screens(
            args.query, platform=args.platform, order=args.order, page=args.page, per_page=args.per_page
        )
        if isinstance(data, dict) and isinstance(data.get("records"), list) and len(data["records"]) > args.per_page:
            data["records"] = data["records"][: args.per_page]
        render_md = fmt_screens_md
    elif cmd == "search-styles":
        data = refero.refero_search_styles(args.query, limit=args.limit)
        render_md = fmt_styles_md
    elif cmd == "get-style":
        ids = args.style_ids
        data = refero.refero_get_style(
            style_id=ids[0] if len(ids) == 1 else None,
            style_ids=ids if len(ids) > 1 else None,
            response_format=args.format,
        )
        render_md = lambda d: "\n\n---\n\n".join(d) if isinstance(d, list) else str(d)
    elif cmd == "search-flows":
        data = refero.refero_search_flows(args.query, platform=args.platform, page=args.page)
        render_md = fmt_flows_md
    elif cmd == "get-screen":
        ids = args.screen_ids
        if args.content:
            data = (
                refero.refero_get_screen_content(ids[0])
                if len(ids) == 1
                else [refero.refero_get_screen_content(i) for i in ids]
            )
        else:
            data = refero.refero_get_screen(
                screen_id=ids[0] if len(ids) == 1 else None,
                screen_ids=ids if len(ids) > 1 else None,
            )
        render_md = fmt_single_screen_md
    elif cmd == "download-screen":
        ids = args.screen_ids
        data = refero.refero_download_screen(
            screen_id=ids[0] if len(ids) == 1 else None,
            screen_ids=ids if len(ids) > 1 else None,
            output_dir=args.output_dir,
            all_slices=args.all_slices,
            stitch=args.stitch,
        )
        render_md = fmt_download_md
    elif cmd == "catalog":
        data = refero.refero_get_catalog(args.catalog_type, search=args.search, limit=args.limit)
        render_md = fmt_catalog_md
    else:
        parser.error(f"Unknown command: {cmd}")
        return 2

    err = check_error(data)
    if args.format == "json":
        print(json.dumps(data, ensure_ascii=False, indent=2))
    else:
        if err:
            print(f"ERROR: {err}", file=sys.stderr)
        else:
            print(render_md(data))

    return 1 if err else 0


if __name__ == "__main__":
    raise SystemExit(main())
