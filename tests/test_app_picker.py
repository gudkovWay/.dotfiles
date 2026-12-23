#!/usr/bin/env python3
"""Behavioral and offscreen rendering tests for the Win+D Aurora Stage Deck picker."""

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
os.environ.setdefault("APP_PICKER_NO_HYPRCTL", "1")
os.environ.setdefault("APP_PICKER_DISABLE_QS_SEED", "1")

REPO = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = REPO / "config/hypr/scripts"


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


apps_open = _load_module("apps_open_mod", SCRIPTS_DIR / "apps-open.py")
overlay = _load_module("app_picker_overlay_mod", SCRIPTS_DIR / "app_picker_overlay.py")


class AppPickerTests(unittest.TestCase):
    def test_desktop_entry_parsing_and_game_classification(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            apps_dir = Path(tmp) / "applications"
            apps_dir.mkdir(parents=True)

            (apps_dir / "007 First Light.desktop").write_text(
                "[Desktop Entry]\nType=Application\nName=007 First Light\n"
                "Icon=steam_icon_3768760\nCategories=Game;\n",
                encoding="utf-8",
            )
            (apps_dir / "steam.desktop").write_text(
                "[Desktop Entry]\nType=Application\nName=Steam\n"
                "Icon=steam\nCategories=Network;FileTransfer;Game;\n",
                encoding="utf-8",
            )
            (apps_dir / "so.stencil.tern.desktop").write_text(
                "[Desktop Entry]\nType=Application\nName=Tern\nGenericName=Terminal Cockpit\n"
                "Keywords=terminal;agent;\nIcon=so.stencil.tern\nCategories=System;TerminalEmulator;\n",
                encoding="utf-8",
            )

            discovered = apps_open.discover_apps([Path(tmp)])
            by_id = {entry["id"]: entry for entry in discovered}

            self.assertEqual(set(by_id), {"007 First Light", "steam", "so.stencil.tern"})
            self.assertTrue(by_id["007 First Light"]["is_game"])
            self.assertFalse(by_id["steam"]["is_game"])
            self.assertFalse(by_id["so.stencil.tern"]["is_game"])
            self.assertEqual(by_id["so.stencil.tern"]["generic_name"], "Terminal Cockpit")

    def test_deduplicates_legacy_desktop_entry_sharing_name_and_exec(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            apps_dir = Path(tmp) / "applications"
            apps_dir.mkdir(parents=True)
            (apps_dir / "tern.desktop").write_text(
                "[Desktop Entry]\nType=Application\nName=Tern\n"
                "GenericName=Terminal workspace\nExec=/opt/bin/tern %F\n"
                "Icon=utilities-terminal\nKeywords=omp;agent;\n",
                encoding="utf-8",
            )
            (apps_dir / "so.stencil.tern.desktop").write_text(
                "[Desktop Entry]\nType=Application\nName=Tern\n"
                "Exec=/opt/bin/tern\nIcon=so.stencil.tern\nStartupWMClass=so.stencil.tern\n",
                encoding="utf-8",
            )
            discovered = apps_open.discover_apps([Path(tmp)])
            self.assertEqual(len(discovered), 1)
            self.assertEqual(discovered[0]["id"], "so.stencil.tern")
            self.assertEqual(discovered[0]["icon"], "so.stencil.tern")
            self.assertIn("omp", discovered[0]["keywords"])
            self.assertEqual(discovered[0]["generic_name"], "Terminal workspace")

    def test_default_scope_hides_games_but_falls_back_on_explicit_game_query(self) -> None:
        catalog = [
            {"id": "007 First Light", "name": "007 First Light", "path": "/a", "is_game": True},
            {"id": "so.stencil.tern", "name": "Tern", "path": "/b", "is_game": False},
            {"id": "btop", "name": "btop++", "path": "/c", "is_game": False},
        ]
        idle_apps, used_fallback = overlay.sort_and_filter_apps(catalog, query="", scope="apps")
        self.assertFalse(used_fallback)
        self.assertEqual([a["id"] for a in idle_apps], ["so.stencil.tern", "btop"])

        # Explicit game search still finds 007 First Light instead of dead-ending on empty
        game_search, used_fallback = overlay.sort_and_filter_apps(catalog, query="007", scope="apps")
        self.assertTrue(used_fallback)
        self.assertEqual([a["id"] for a in game_search], ["007 First Light"])

        # Scope "all" shows everything in idle too
        all_idle, _ = overlay.sort_and_filter_apps(catalog, query="", scope="all")
        self.assertEqual(len(all_idle), 3)

    def test_bidirectional_ru_en_layout_search_and_punctuation(self) -> None:
        catalog = [
            {
                "id": "so.stencil.tern",
                "name": "Tern",
                "generic_name": "Agent Terminal",
                "keywords": ["shell"],
                "path": "/tern",
                "is_game": False,
            },
            {
                "id": "com.ayugram.desktop",
                "name": "AyuGram Desktop",
                "generic_name": "Мессенджер",
                "keywords": ["telegram", "телеграм"],
                "path": "/ayu",
                "is_game": False,
            },
            {
                "id": "btop",
                "name": "btop++",
                "generic_name": "System Monitor",
                "keywords": [],
                "path": "/btop",
                "is_game": False,
            },
        ]
        # Physical "tern" typed while CapsLock RU layout is active ("еукт")
        matches_ru, _ = overlay.sort_and_filter_apps(catalog, query="еукт", scope="apps")
        self.assertEqual(matches_ru[0]["id"], "so.stencil.tern")

        # Punctuation '+' in "btop++" is accepted by is_query_char and matched accurately
        self.assertTrue(all(overlay.is_query_char(ch) for ch in "btop++"))
        matches_plus, _ = overlay.sort_and_filter_apps(catalog, query="btop++", scope="apps")
        self.assertEqual([m["id"] for m in matches_plus], ["btop"])

        # Physical "ntktuhfv" (EN layout while user meant "телеграм") matches AyuGram keywords
        matches_en_for_ru, _ = overlay.sort_and_filter_apps(catalog, query="ntktuhfv", scope="apps")
        self.assertEqual(matches_en_for_ru[0]["id"], "com.ayugram.desktop")

    def test_frecency_decay_and_pins_order(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            st = Path(tmp) / "state"
            qs = Path(tmp) / "qs"
            qs.mkdir(parents=True)
            (qs / "pins.json").write_text(json.dumps({"ids": ["pinned.app"]}), encoding="utf-8")

            t0 = 1_700_000_000_000.0
            overlay.record_app_launch("frequent.app", st, now_ms=t0)
            overlay.record_app_launch("frequent.app", st, now_ms=t0 + 1000.0)

            ranks, pins = overlay.load_usage_and_pins(st, [qs], now_ms=t0 + 2000.0)
            self.assertEqual(pins, ["pinned.app"])
            self.assertGreater(ranks["frequent.app"], 1.9)

            catalog = [
                {"id": "alpha.app", "name": "Alpha", "path": "/1", "is_game": False},
                {"id": "frequent.app", "name": "Frequent", "path": "/2", "is_game": False},
                {"id": "pinned.app", "name": "Pinned", "path": "/3", "is_game": False},
            ]
            ordered, _ = overlay.sort_and_filter_apps(catalog, ranks=ranks, pins=pins)
            self.assertEqual([a["id"] for a in ordered], ["pinned.app", "frequent.app", "alpha.app"])

    def test_launch_argv_uses_uwsm_when_available(self) -> None:
        entry = {"path": "/usr/share/applications/tern.desktop"}
        self.assertEqual(
            apps_open.launch_argv(entry, which=lambda cmd: "/usr/bin/uwsm" if cmd == "uwsm" else None),
            ["uwsm", "app", "--", "gio", "launch", "/usr/share/applications/tern.desktop"],
        )
        self.assertEqual(
            apps_open.launch_argv(entry, which=lambda _cmd: None),
            ["gio", "launch", "/usr/share/applications/tern.desktop"],
        )

    def test_spring_accumulates_hold_repeat_without_snapping(self) -> None:
        spring = overlay.Spring1D()
        # Simulate 55Hz key hold (18ms ticks)
        spring.impulse(-1.0)
        spring.step(0.018)
        mid_pos = spring.position
        self.assertGreater(mid_pos, -1.0)
        self.assertLess(mid_pos, -0.5)

        # Second repeat impulse adds smoothly instead of resetting to -1.0
        spring.impulse(-1.0)
        self.assertLess(spring.position, -1.2)

        # Letting go settles smoothly to 0.0 within ~320ms
        for _ in range(25):
            spring.step(0.016)
        self.assertTrue(spring.settled())
        self.assertEqual(spring.position, 0.0)

    def test_offscreen_render_has_transparent_margins_and_opaque_stage(self) -> None:
        from PySide6.QtGui import QImage

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            cache_file = tmp_path / "apps.json"
            out_png = tmp_path / "frame.png"
            cache_file.write_text(
                json.dumps({
                    "apps": [
                        {"id": "so.stencil.tern", "name": "Tern", "path": "/a", "icon": "utilities-terminal", "is_game": False},
                        {"id": "ai.storyteller.effectcraft", "name": "EffectCraft", "path": "/b", "icon": "applications-multimedia", "is_game": False},
                        {"id": "blender", "name": "Blender", "path": "/c", "icon": "applications-graphics", "is_game": False},
                    ]
                }),
                encoding="utf-8",
            )
            overlay.render_offscreen_png(out_png, cache_file=cache_file, select=1)
            self.assertTrue(out_png.is_file())

            img = QImage(str(out_png))
            self.assertEqual((img.width(), img.height()), (overlay.WINDOW_WIDTH, overlay.WINDOW_HEIGHT))
            # Outer corner outside shadow margin stays completely transparent
            self.assertEqual(img.pixelColor(2, 2).alpha(), 0)
            # Stage interior is opaque dark-ember glass (prevents background text bleed)
            center_px = img.pixelColor(img.width() // 2, img.height() - 55)
            self.assertGreaterEqual(center_px.alpha(), 238)


if __name__ == "__main__":
    unittest.main()
