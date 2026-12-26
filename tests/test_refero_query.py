#!/usr/bin/env python3
"""Hermetic regression tests for agents/skills/ui-craft/scripts/refero-query.py.

Zero live network access and zero secrets required.
"""
from __future__ import annotations

import importlib.util
import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import textwrap
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT_PATH = REPO_ROOT / "agents/skills/ui-craft/scripts/refero-query.py"


def _load_cli_module():
    spec = importlib.util.spec_from_file_location("refero_query_mod", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


MOCK_SERVER_221 = textwrap.dedent(
    '''\
    SERVER_NAME = "refero-mcp-proxy"
    SERVER_VERSION = "2.2.1"

    STYLE_CACHE = {}
    LOAD_STYLE_CALLS = []

    def load_styles_catalog(max_pages=5):
        LOAD_STYLE_CALLS.append(max_pages)
        STYLE_CACHE.update({
            "uuid-raycast": {
                "id": "uuid-raycast",
                "siteName": "Raycast",
                "url": "https://raycast.com",
                "description": "Obsidian cockpit â€” fast launcher",
                "tags": ["dark", "keyboard"],
            },
            "uuid-cafe": {
                "id": "uuid-cafe",
                "siteName": "Café Studio",
                "url": "https://cafe.example",
                "description": "Привет — naïve résumé 🎨",
                "tags": ["editorial"],
            },
        })

    def refero_search_styles(query="", limit=10):
        load_styles_catalog(max_pages=1)
        return {"query": query, "count": len(STYLE_CACHE), "total_cached": len(STYLE_CACHE), "styles": list(STYLE_CACHE.values())[:limit]}

    def refero_get_style(style_id=None, style_ids=None, response_format="md"):
        targets = style_ids if style_ids else ([style_id] if style_id else [])
        out = []
        for t in targets:
            if t == "Raycast":
                text = (
                    "# DESIGN SPEC: Raycast\\n"
                    "Dash â\\x80\\x94 and CP1252 â€” and en â€“ and emoji ðŸŽ¨\\n"
                    "Valid UTF-8: café, naïve, über, résumé, façade, Привет — 🎨\\n"
                    "Damaged Cyrillic: Ð\\x9fÑ\\x80Ð¸Ð²ÐµÑ\\x82\\n"
                    "```json\\n"
                    '{"role": "Page canvas \\\\u00e2\\\\u0080\\\\u0094 base", '
                    '"lineHeight": "0.91\\\\u00e2\\\\u0080\\\\u00931.71", '
                    '"validEscape": "\\\\u00e9 \\\\u2014", '
                    '"doubleEscaped": "\\\\\\\\u00e2\\\\\\\\u0080\\\\\\\\u0094"}\\n'
                    "```"
                )
                if response_format == "json":
                    out.append({
                        "style_id": "uuid-raycast",
                        "design_spec_length": len(text),
                        "design_spec": text,
                    })
                else:
                    out.append(text)
            elif t == "Missing":
                if response_format == "json":
                    out.append({"error": "Specification not found", "style_id": t})
                else:
                    out.append(f"# ERROR: Specification not found for style {t}")
            elif t == "Boom":
                raise RuntimeError("synthetic proxy boom")
            else:
                out.append(f"# DESIGN SPEC: {t}" if response_format == "md" else {"style_id": t, "design_spec": f"# {t}"})
        return out[0] if len(out) == 1 else out

    def refero_search_screens(query, platform="web", order="trending", page=1, per_page=10):
        if query == "empty":
            return {"total_records": 0, "records": []}
        return {
            "total_records": 1,
            "records": [
                {
                    "id": 165492,
                    "uuid": "cd553d96-edff-4120-bb74-8230a7c4f490",
                    "site": {"name": "Linear"},
                    "page_title": "Issues",
                    "direct_image_url": "https://images.refero.design/linear/1.jpg",
                }
            ],
        }

    def refero_get_screen(screen_id=None, screen_ids=None):
        targets = screen_ids if screen_ids else ([screen_id] if screen_id else [])
        out = []
        for sid in targets:
            if sid == "165492":
                out.append({"error": "Screen not found", "screen_id": "165492"})
            elif sid == "cd553d96-edff-4120-bb74-8230a7c4f490":
                out.append({
                    "id": 165492,
                    "uuid": sid,
                    "site": {"name": "Linear"},
                    "page_url": "https://linear.app/issues",
                    "direct_image_url": "https://images.refero.design/linear/1.jpg",
                })
            else:
                out.append({"error": "Screen not found", "screen_id": sid})
        return out[0] if len(out) == 1 else out

    def refero_get_screen_content(screen_id):
        if screen_id == "165492":
            return {"error": "Screen not found", "screen_id": "165492"}
        return {
            "screen_id": screen_id,
            "uuid": "cd553d96-edff-4120-bb74-8230a7c4f490",
            "site": {"name": "Linear"},
            "page_url": "https://linear.app/issues",
            "direct_image_url": "https://images.refero.design/linear/1.jpg",
            "dimensions": {"width": 1440, "height": 900},
            "colors_palette_rgb": [{"r": 12, "g": 13, "b": 15}, "#ff8f71", [255, 255, 255], None],
            "fonts": [{"display_name": "Inter"}, "Geist Mono", None],
            "design_patterns": [{"name": "Command Palette"}, "Split View"],
            "page_elements": ["Sidebar", {"name": "Filter Bar"}],
            "page_types": [{"name": "Dashboard"}, "List"],
            "flow_ids": [8717, "8718"],
        }

    def refero_get_similar_screens(screen_id, limit=10, platform="web"):
        if screen_id == "offline-sim":
            return {
                "source": "local_offline_db",
                "screen_id": screen_id,
                "records": [
                    {
                        "id": 200,
                        "uuid": "22222222-2222-2222-2222-222222222222",
                        "site": {"name": "LocalApp"},
                        "direct_image_url": "https://images.refero.design/local/2.jpg",
                    }
                ],
            }
        return {
            "screen_id": screen_id,
            "records": [
                {
                    "id": 101,
                    "uuid": "11111111-1111-1111-1111-111111111111",
                    "site": {"name": "Raycast"},
                    "page_title": "Home",
                    "direct_image_url": "https://images.refero.design/raycast/1.jpg",
                }
            ][:limit],
        }

    def refero_search_flows(query, platform="web", page=1):
        return {
            "records": [
                {"id": 8717, "title": "Onboarding", "site": {"name": "Linear"}, "step_count": 2}
            ]
        }

    def refero_get_flow(flow_id=None, flow_ids=None):
        targets = flow_ids if flow_ids else ([flow_id] if flow_id else [])
        out = []
        for fid in targets:
            if str(fid) == "8717":
                out.append({
                    "id": 8717,
                    "title": "Workspace Onboarding",
                    "site": {"name": "Linear"},
                    "step_count": 2,
                    "screenshots": [
                        {
                            "id": 10,
                            "uuid": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
                            "page_title": "Welcome",
                            "direct_image_url": "https://images.refero.design/f/1.jpg",
                        },
                        {
                            "id": 11,
                            "uuid": "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
                            "page_title": "Invite",
                            "direct_image_url": "https://images.refero.design/f/2.jpg",
                        },
                    ],
                })
            else:
                out.append({"error": "Flow not found", "flow_id": fid})
        return out[0] if len(out) == 1 else out

    def refero_search_site(query, page=1, per_page=10):
        return {
            "query": query,
            "page": page,
            "per_page": per_page,
            "total_count": 1,
            "records": [{"name": "Linear", "domain": "linear.app", "description": "Issue tracker"}],
        }

    def refero_search_app(query, page=1, per_page=10):
        if query == "malformed":
            return {}
        # Real live API shape: nested `pagination.count` + nested `app` metadata + duplicate app screens
        return {
            "query": query,
            "pagination": {"current": page, "next": page + 1, "per_page": 24, "pages": 96, "count": 2303},
            "records": [
                {
                    "id": 501,
                    "uuid": "d8c38b3f-0000-0000-0000-000000000001",
                    "app": {"name": "Glow", "description": "Your new favorite wallet", "store_url": "https://apps.apple.com/app/glow"},
                },
                {
                    "id": 502,
                    "uuid": "d8c38b3f-0000-0000-0000-000000000002",
                    "app": {"name": "Glow", "description": "Your new favorite wallet", "store_url": "https://apps.apple.com/app/glow"},
                },
                {
                    "id": 503,
                    "uuid": "d8c38b3f-0000-0000-0000-000000000003",
                    "app": {"name": "Family Wallet", "description": "Self-custody crypto wallet", "store_url": "https://apps.apple.com/app/family"},
                },
                {
                    "id": 504,
                    "uuid": "d8c38b3f-0000-0000-0000-000000000004",
                    "app": {"name": "Rainbow", "description": "Ethereum wallet", "store_url": "https://apps.apple.com/app/rainbow"},
                },
            ],
        }

    def refero_download_screen(screen_id=None, screen_ids=None, output_dir=None, all_slices=False, stitch=False):
        targets = screen_ids if screen_ids else ([screen_id] if screen_id else [])
        files = []
        failures = []
        for sid in targets:
            if sid == "165492":
                failures.append({"screen_id": sid, "error": "Screen not found"})
            else:
                files.append({"screen_id": sid, "saved_to": f"{output_dir}/screen_{sid}.jpg", "file_size_kb": 12.5})
        return {
            "status": "completed" if not failures else ("partial" if files else "failed"),
            "output_directory": output_dir,
            "total_downloaded": len(files),
            "total_failed": len(failures),
            "files": files,
            "failures": failures,
        }

    def refero_get_catalog(catalog_type="sites", search="", limit=20):
        return {
            "catalog_type": catalog_type,
            "total_in_catalog": 1,
            "results": [{"name": "Linear", "domain": "linear.app", "description": "Product tool"}],
        }
    '''
)

MOCK_SERVER_220_POISON = textwrap.dedent(
    '''\
    SERVER_VERSION = "2.2.0"
    raise RuntimeError("2.2.0 must NEVER be imported when 2.2.1 exists or REFERO_OFFLINE=1")
    '''
)


class ReferoQueryTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.tmp_path = Path(self.tmp.name)
        self.server_221 = self.tmp_path / "srv221" / "refero_mcp_server.py"
        self.server_221.parent.mkdir(parents=True)
        self.server_221.write_text(MOCK_SERVER_221, encoding="utf-8")

    def _run_cli(self, args: list[str], env_extra: dict[str, str] | None = None, cwd: Path | None = None):
        env = os.environ.copy()
        env.pop("REFERO_MCP_SERVER", None)
        env.pop("REFERO_OFFLINE", None)
        env.pop("REFERO_TOKEN", None)
        env["HOME"] = str(self.tmp_path / "home")
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            [sys.executable, str(SCRIPT_PATH), *args],
            env=env,
            cwd=str(cwd or self.tmp_path),
            capture_output=True,
            text=True,
            check=False,
        )

    def test_ast_discovery_prefers_221_over_newer_mtime_220(self) -> None:
        base = self.tmp_path / "home/.local/share/omp/mcp-servers/refero"
        d221 = base / "aaa_221"
        d220 = base / "zzz_220"
        d221.mkdir(parents=True)
        d220.mkdir(parents=True)
        p221 = d221 / "refero_mcp_server.py"
        p220 = d220 / "refero_mcp_server.py"
        p221.write_text(MOCK_SERVER_221, encoding="utf-8")
        p220.write_text(MOCK_SERVER_220_POISON, encoding="utf-8")
        # Make 2.2.0 strictly newer by mtime
        os.utime(p221, (1_700_000_000, 1_700_000_000))
        os.utime(p220, (1_800_000_000, 1_800_000_000))

        res = self._run_cli(["doctor", "--format", "json"])
        self.assertEqual(res.returncode, 0, res.stderr)
        payload = json.loads(res.stdout)
        self.assertEqual(payload["server_version"], "2.2.1")
        self.assertEqual(Path(payload["server_path"]).resolve(), p221.resolve())
        self.assertTrue(payload["offline_supported"])

    def test_invalid_override_fails_closed_no_fallback(self) -> None:
        base = self.tmp_path / "home/.local/share/omp/mcp-servers/refero/good"
        base.mkdir(parents=True)
        (base / "refero_mcp_server.py").write_text(MOCK_SERVER_221, encoding="utf-8")

        res_missing = self._run_cli(
            ["doctor", "--format", "json"],
            {"REFERO_MCP_SERVER": str(self.tmp_path / "does-not-exist.py")},
        )
        self.assertEqual(res_missing.returncode, 2)
        self.assertIn("error", json.loads(res_missing.stdout))

        bad_ver = self.tmp_path / "bad_ver.py"
        bad_ver.write_text('SERVER_VERSION = "1.9.0"\n', encoding="utf-8")
        res_bad = self._run_cli(["doctor", "--format", "json"], {"REFERO_MCP_SERVER": str(bad_ver)})
        self.assertEqual(res_bad.returncode, 2)

    def test_offline_rejects_220_without_importing(self) -> None:
        base = self.tmp_path / "home/.local/share/omp/mcp-servers/refero/only220"
        base.mkdir(parents=True)
        p220 = base / "refero_mcp_server.py"
        p220.write_text(MOCK_SERVER_220_POISON, encoding="utf-8")

        res = self._run_cli(["search-screens", "dashboard"], {"REFERO_OFFLINE": "1"})
        self.assertEqual(res.returncode, 2)
        self.assertIn("2.2.1", res.stderr)

    def test_doctor_mirror_and_token_redaction(self) -> None:
        data_dir = self.server_221.parent / "data"
        (data_dir / "styles").mkdir(parents=True)
        (data_dir / "styles/index.json").write_text("[]", encoding="utf-8")
        db_path = data_dir / "refero_local.db"
        conn = sqlite3.connect(str(db_path))
        conn.execute("CREATE TABLE screens (id TEXT)")
        conn.commit()
        conn.close()

        secret = "super-secret-refero-token-xyz"
        res = self._run_cli(
            ["doctor", "--format", "json"],
            {"REFERO_MCP_SERVER": str(self.server_221), "REFERO_TOKEN": secret},
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertNotIn(secret, res.stdout)
        self.assertNotIn(secret, res.stderr)
        payload = json.loads(res.stdout)
        self.assertTrue(payload["token_configured"])
        self.assertTrue(payload["mirror"]["database"])
        self.assertTrue(payload["mirror_valid"]["database"])
        self.assertTrue(payload["mirror"]["styles"])
        self.assertFalse(payload["mirror"]["catalogs"])
        self.assertFalse(payload["mirror"]["media"])

    def test_uuid_first_and_numeric_id_failure_hint(self) -> None:
        res_search = self._run_cli(
            ["search-screens", "linear"],
            {"REFERO_MCP_SERVER": str(self.server_221)},
        )
        self.assertEqual(res_search.returncode, 0, res_search.stderr)
        self.assertIn("`cd553d96-edff-4120-bb74-8230a7c4f490` (id:`165492`)", res_search.stdout)

        res_num = self._run_cli(
            ["get-screen", "165492"],
            {"REFERO_MCP_SERVER": str(self.server_221)},
        )
        self.assertEqual(res_num.returncode, 1)
        self.assertIn("search-screens", res_num.stderr)
        self.assertIn("UUID", res_num.stderr)

    def test_get_screen_content_renders_full_metadata(self) -> None:
        res = self._run_cli(
            ["get-screen", "cd553d96-edff-4120-bb74-8230a7c4f490", "--content"],
            {"REFERO_MCP_SERVER": str(self.server_221)},
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        out = res.stdout
        self.assertIn("dimensions: 1440 × 900", out)
        self.assertIn("palette: rgb(12, 13, 15), #ff8f71, rgb(255, 255, 255)", out)
        self.assertIn("fonts: Inter, Geist Mono", out)
        self.assertIn("patterns: Command Palette, Split View", out)
        self.assertIn("elements: Sidebar, Filter Bar", out)
        self.assertIn("page types: Dashboard, List", out)
        self.assertIn("flows: 8717, 8718", out)

    def test_new_retrieval_commands(self) -> None:
        env = {"REFERO_MCP_SERVER": str(self.server_221)}

        r_flow = self._run_cli(["get-flow", "8717"], env)
        self.assertEqual(r_flow.returncode, 0, r_flow.stderr)
        self.assertIn("Workspace Onboarding", r_flow.stdout)
        self.assertIn("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", r_flow.stdout)
        self.assertIn("https://images.refero.design/f/2.jpg", r_flow.stdout)

        r_sim = self._run_cli(["similar-screens", "cd553d96-edff-4120-bb74-8230a7c4f490", "--limit", "5"], env)
        self.assertEqual(r_sim.returncode, 0, r_sim.stderr)
        self.assertIn("11111111-1111-1111-1111-111111111111", r_sim.stdout)

        r_sim_off = self._run_cli(["similar-screens", "offline-sim"], env)
        self.assertEqual(r_sim_off.returncode, 0, r_sim_off.stderr)
        self.assertIn("NOT proven visual similarity", r_sim_off.stdout)

        r_site = self._run_cli(["search-site", "linear", "--page", "1", "--per-page", "5"], env)
        self.assertEqual(r_site.returncode, 0, r_site.stderr)
        self.assertIn("Linear", r_site.stdout)

        r_app = self._run_cli(["search-app", "wallet", "--page", "1", "--per-page", "2"], env)
        self.assertEqual(r_app.returncode, 0, r_app.stderr)
        self.assertIn("# Refero Apps (2 records shown (1 unique app) / 2303 total)", r_app.stdout)
        self.assertIn("**Glow** `d8c38b3f-0000-0000-0000-000000000001` (id:`501`) (https://apps.apple.com/app/glow) — Your new favorite wallet", r_app.stdout)
        self.assertNotIn("Unknown", r_app.stdout)
        self.assertNotIn("Family Wallet", r_app.stdout)

        r_app_json = self._run_cli(["search-app", "wallet", "--page", "1", "--per-page", "2", "--format", "json"], env)
        self.assertEqual(r_app_json.returncode, 0, r_app_json.stderr)
        self.assertEqual(len(json.loads(r_app_json.stdout)["records"]), 2)

    def test_mojibake_repair_preserves_valid_unicode_in_md_and_json(self) -> None:
        env = {"REFERO_MCP_SERVER": str(self.server_221)}
        r_md = self._run_cli(["get-style", "Raycast", "--format", "md"], env)
        self.assertEqual(r_md.returncode, 0, r_md.stderr)
        self.assertIn("Dash — and CP1252 — and en – and emoji 🎨", r_md.stdout)
        self.assertIn("Valid UTF-8: café, naïve, über, résumé, façade, Привет — 🎨", r_md.stdout)
        self.assertIn("Damaged Cyrillic: Привет", r_md.stdout)
        self.assertIn('"role": "Page canvas — base"', r_md.stdout)
        self.assertIn('"lineHeight": "0.91–1.71"', r_md.stdout)
        self.assertIn('"validEscape": "\\u00e9 \\u2014"', r_md.stdout)
        self.assertIn('"doubleEscaped": "\\\\u00e2\\\\u0080\\\\u0094"', r_md.stdout)
        self.assertNotIn('"role": "Page canvas \\u00e2', r_md.stdout)

        r_json = self._run_cli(["get-style", "Raycast", "--format", "json"], env)
        self.assertEqual(r_json.returncode, 0, r_json.stderr)
        obj = json.loads(r_json.stdout)
        self.assertEqual(obj["design_spec"], r_md.stdout.strip())
        # design_spec_length must be recalculated after Unicode mojibake repair (not stale pre-repair length)
        self.assertEqual(obj["design_spec_length"], len(obj["design_spec"]))
        # Embedded JSON inside design_spec must remain valid JSON after repair
        fenced = obj["design_spec"].split("```json\n", 1)[1].split("\n```", 1)[0]
        embedded = json.loads(fenced)
        self.assertEqual(embedded["role"], "Page canvas — base")
        self.assertEqual(embedded["lineHeight"], "0.91–1.71")

    def test_search_styles_single_pass_and_field_matching(self) -> None:
        env = {"REFERO_MCP_SERVER": str(self.server_221)}
        r = self._run_cli(["search-styles", "keyboard", "--format", "json"], env)
        self.assertEqual(r.returncode, 0, r.stderr)
        payload = json.loads(r.stdout)
        self.assertEqual(payload["count"], 1)
        self.assertEqual(payload["styles"][0]["siteName"], "Raycast")
        self.assertIn("—", payload["styles"][0]["description"])

    def test_batch_partial_and_total_failure_and_json_runtime_error(self) -> None:
        env = {"REFERO_MCP_SERVER": str(self.server_221)}

        # list[str] all # ERROR: must exit 1
        r_all_err = self._run_cli(["get-style", "Missing", "Missing"], env)
        self.assertEqual(r_all_err.returncode, 1)
        self.assertIn("# ERROR:", r_all_err.stderr)

        # Partial failure preserves useful stdout AND exits 1
        r_partial = self._run_cli(["get-style", "Raycast", "Missing"], env)
        self.assertEqual(r_partial.returncode, 1)
        self.assertIn("DESIGN SPEC: Raycast", r_partial.stdout)
        self.assertIn("# ERROR:", r_partial.stderr)

        # Runtime exception in --format json emits valid JSON error and exits 1
        r_boom = self._run_cli(["get-style", "Boom", "--format", "json"], env)
        self.assertEqual(r_boom.returncode, 1)
        err_json = json.loads(r_boom.stdout)
        self.assertIn("synthetic proxy boom", err_json["error"])

        # Legitimate empty search exits 0
        r_empty = self._run_cli(["search-screens", "empty"], env)
        self.assertEqual(r_empty.returncode, 0)

        # Malformed empty {} payload fails closed with exit 1
        r_malformed = self._run_cli(["search-app", "malformed", "--format", "json"], env)
        self.assertEqual(r_malformed.returncode, 1)

        # Online search-styles returning 0 discovered styles fails closed with exit 1
        empty_styles_srv = self.tmp_path / "empty_styles_server.py"
        empty_styles_srv.write_text(
            'SERVER_VERSION = "2.2.1"\nSTYLE_CACHE = {}\ndef load_styles_catalog(max_pages=5): pass\n',
            encoding="utf-8",
        )
        r_empty_cat = self._run_cli(["search-styles", "Raycast"], {"REFERO_MCP_SERVER": str(empty_styles_srv)})
        self.assertEqual(r_empty_cat.returncode, 1)
        self.assertIn("0 styles discovered", r_empty_cat.stderr)

    def test_download_requires_explicit_output_dir_and_rejects_bad_ids(self) -> None:
        env = {"REFERO_MCP_SERVER": str(self.server_221)}
        work_cwd = self.tmp_path / "repo_cwd"
        work_cwd.mkdir()

        # Missing --output-dir -> exit 2 and no ./screenshots created
        r_no_dir = self._run_cli(["download-screen", "cd553d96-edff-4120-bb74-8230a7c4f490"], env, cwd=work_cwd)
        self.assertEqual(r_no_dir.returncode, 2)
        self.assertFalse((work_cwd / "screenshots").exists())

        # Path separator in screen ID -> exit 2
        r_bad_id = self._run_cli(
            ["download-screen", "../etc/passwd", "--output-dir", str(self.tmp_path / "out")],
            env,
            cwd=work_cwd,
        )
        self.assertEqual(r_bad_id.returncode, 2)

        # Non-positive pagination -> exit 2
        r_bad_page = self._run_cli(["search-screens", "linear", "--page", "0"], env)
        self.assertEqual(r_bad_page.returncode, 2)

        # Partial batch download exits 1 while keeping saved entry
        out_dir = self.tmp_path / "dl_out"
        r_part_dl = self._run_cli(
            ["download-screen", "cd553d96-edff-4120-bb74-8230a7c4f490", "165492", "--output-dir", str(out_dir)],
            env,
            cwd=work_cwd,
        )
        self.assertEqual(r_part_dl.returncode, 1)
        self.assertIn("saved `cd553d96-edff-4120-bb74-8230a7c4f490`", r_part_dl.stdout)
        self.assertIn("UUID", r_part_dl.stderr)


if __name__ == "__main__":
    unittest.main()
