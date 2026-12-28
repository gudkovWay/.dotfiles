#!/usr/bin/env python3
"""Behavioral and native rendering tests for the Win+D Rift picker."""

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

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
tide = _load_module("app_picker_tide", SCRIPTS_DIR / "app_picker_tide.py")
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

    def test_rows_follow_the_selected_id_through_wrap_and_repeats(self) -> None:
        rest = tide.Motion(0., 1., -1., 0., 0.)
        for count in (1, 2, 3, 5, 6, 7, 8, 1024):
            rows = rest.rows(count, count - 1)
            self.assertEqual([r.index for r in reversed(rows)], [(count - 1 + i) % count for i in range(min(count, 5))])
            self.assertEqual(rows[-1].position, 0)
            self.assertTrue(all(r.y > rows[-1].y for r in rows[:-1]))
            for tick in range(-32, 33):
                moving = tide.Motion(.2, 1., -1., tick / 10, 1.).rows(count, 0)
                self.assertEqual(len({r.index for r in moving}), len(moving))
                self.assertLessEqual(len(moving), tide.ROWS)
                self.assertLessEqual(abs(moving[-1].position), .5)
        self.assertEqual(rest.rows(0, 0), [])
        before = rest.rows(88, 87)[-1]
        after = tide.Motion(0., 1., -1., -1., 0.).rows(88, 0)[-1]
        self.assertEqual((before.index, before.x, before.y), (after.index, after.x, after.y))
        self.assertEqual(rest.rows(88, 0)[-1].index, 0)
        self.assertEqual(tide.Motion(.2, 1., -1., -3.25, 1.).rows(88, 0)[-1].index, 85)
        for hidden in (tide.Motion(0., 0., -1., 0., 0.), tide.Motion(0., 1., .8, 0., 0.)):
            self.assertTrue(hidden.scope_rect().isEmpty())
            for row in hidden.rows(8, 0):
                self.assertEqual(row.alpha, 0.)
                self.assertFalse(row.contains(overlay.QPointF(row.x, row.y)))

    def test_rift_anchors_to_the_left_and_keeps_each_row_on_screen(self) -> None:
        for w, h in ((2560, 1440), (3440, 1440), (1280, 720), (768, 1366)):
            scale, dx, dy = tide.layout(w, h)
            self.assertEqual(dx, 0)
            rows = tide.Motion(4., 1., -1., 0., 0.).rows(88, 0)
            for row in rows:
                self.assertGreater(dx + (row.x - 35) * scale, 0)
                self.assertLess(dx + (row.x + 357) * scale, w)
                self.assertGreater(dy + (row.y - 43) * scale, 0)
                self.assertLess(dy + (row.y + 43) * scale, h)
                for x in (row.x, row.x + 135):
                    self.assertEqual([r.index for r in rows if r.contains(overlay.QPointF(x, row.y))], [row.index])

    def test_only_a_known_empty_focused_workspace_uses_the_live_wallpaper(self):
        monitor = {"id": 0, "activeWorkspace": {"id": 4}, "specialWorkspace": {"id": 0}}
        tern = {"workspace": {"id": 4}, "mapped": True, "monitor": 0}
        other = {"workspace": {"id": 1}, "monitor": 1}
        self.assertFalse(overlay.desktop_is_clear({}, []))
        self.assertFalse(overlay.desktop_is_clear(monitor, None))
        self.assertFalse(overlay.desktop_is_clear(monitor, [other, tern]))
        self.assertTrue(overlay.desktop_is_clear(monitor, [other, dict(tern, hidden=True), dict(tern, mapped=False)]))
        self.assertTrue(overlay.desktop_is_clear(monitor, [dict(other, pinned=True)]))
        self.assertFalse(overlay.desktop_is_clear(monitor, [dict(other, pinned=True, monitor=0)]))
        special = dict(monitor, specialWorkspace={"id": -99})
        self.assertFalse(overlay.desktop_is_clear(special, [{"workspace": {"id": -99}}]))

    def test_offscreen_render_has_transparent_margins_and_legible_fallback(self) -> None:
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
            with patch.dict(os.environ, XDG_DATA_HOME=tmp, APP_PICKER_STATE_DIR=tmp):
                overlay.render_offscreen_png(out_png, cache_file=cache_file, select=1)
            self.assertTrue(out_png.is_file())

            img = QImage(str(out_png))
            self.assertEqual((img.width(), img.height()), (overlay.WINDOW_WIDTH, overlay.WINDOW_HEIGHT))
            # Outer corner outside shadow margin stays completely transparent
            self.assertEqual(img.pixelColor(2, 2).alpha(), 0)
            # Missing portrait must not make underlying window text compete with results.
            self.assertEqual(img.pixelColor(img.width() // 2, img.height() - 55).alpha(), 0)
            self.assertGreaterEqual(img.pixelColor(220, 740).alpha(), 238)
            self.assertTrue(any(img.pixelColor(x, y).red() > 200
                                for x in range(220, 690, 2) for y in range(710, 818, 2)))

    def test_local_artwork_and_empty_search_are_drawn_without_any_desktop(self) -> None:
        from PySide6.QtGui import QImage, QColor
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, XDG_DATA_HOME=tmp, APP_PICKER_STATE_DIR=tmp):
            art = QImage(64, 36, QImage.Format.Format_RGB32)
            art.fill(QColor('#19395f'))
            tide.data_dir().mkdir()
            self.assertTrue(art.save(str(tide.data_dir() / 'tide.png')))
            frame = Path(tmp) / 'frame.png'
            overlay.render_offscreen_png(frame, cache_file=Path(tmp) / 'missing', query='xyz')
            img = QImage(str(frame))
            self.assertEqual(img.pixelColor(1, 1).alpha(), 0)
            self.assertEqual(img.pixelColor(120, 110).alpha(), 255)
            self.assertEqual(img.pixelColor(120, 110).name(), '#19395f')
            self.assertEqual(img.pixelColor(1160, 750).alpha(), 0)
            self.assertTrue(any(img.pixelColor(x, y).red() > 200
                                for x in range(90, 620, 2) for y in range(703, 784, 2)))
            self.assertTrue(any(img.pixelColor(x, y).red() > 200
                                for x in range(102, 310, 2) for y in range(837, 876, 2)))


class TideInteractionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = overlay.QApplication.instance() or overlay.QApplication([])

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        env = patch.dict(os.environ, APP_PICKER_RUNTIME_DIR=tmp.name, APP_PICKER_STATE_DIR=tmp.name,
                         APP_PICKER_DISABLE_QS_SEED='1', APP_PICKER_NO_HYPRCTL='1')
        env.start()
        self.addCleanup(env.stop)
        self.window = overlay.PickerWindow(self.app, reduced_motion=True)
        self.addCleanup(self.window.hide_picker)
        self.window.apps = [
            dict(id='so.stencil.tern', name='Tern', path='/apps/Terminal X.desktop', is_game=False),
            dict(id='zen', name='Zen Browser', path='/apps/zen.desktop', is_game=False),
            dict(id='game', name='Racer', path='/apps/racer.desktop', is_game=True),
        ]
        self.window.rebuild_filter()
        self.window.running = True

    def key(self, key, text='', modifiers=overlay.Qt.KeyboardModifier.NoModifier):
        from PySide6.QtCore import QEvent
        from PySide6.QtGui import QKeyEvent
        self.app.sendEvent(self.window, QKeyEvent(QEvent.Type.KeyPress, key, modifiers, text))

    def test_physical_search_empty_result_escape_scope_and_uwsm_launch(self):
        w = self.window
        key = overlay.Qt.Key
        self.key(key.Key_Left)
        self.assertEqual(w.caption().title, 'Zen Browser')
        self.key(key.Key_Tab)
        self.assertEqual(w.scope, 'all')
        self.assertEqual(w.caption().title, 'Zen Browser')
        self.key(key.Key_Home)
        self.key(key.Key_End)
        self.assertEqual(w.selected, 2)
        for c in 'еукт':
            self.key(key.Key_unknown, c)
        self.assertEqual(w.caption().title, 'Tern')
        self.assertEqual(w.caption().query, 'еукт')
        self.key(key.Key_unknown, 'ж')
        self.assertFalse(w.filtered)
        with patch.object(overlay.QProcess, 'startDetached', return_value=(True, 1)) as launch:
            self.key(key.Key_Return)
            launch.assert_not_called()
            self.assertTrue(w.running)
            self.key(key.Key_Escape)
            self.assertTrue(w.running)
            self.assertEqual(w.query, '')
            self.key(key.Key_Return)
            self.key(key.Key_Return)
            launch.assert_called_once()
            self.assertEqual([launch.call_args.args[0], *launch.call_args.args[1]], overlay.build_launch_argv(w.apps[0]))
            self.assertFalse(w.running)
            self.assertFalse(w.timer.isActive())

    def test_unavailable_launcher_keeps_the_selection_and_usage_unchanged(self):
        w = self.window
        with patch.object(overlay.QProcess, 'startDetached', return_value=(False, 0)):
            self.key(overlay.Qt.Key.Key_Return)
        self.assertTrue(w.running)
        self.assertEqual(w.caption().title, 'Tern')
        self.assertFalse((w.picker_state / 'usage.json').exists())

    def test_water_front_opens_from_the_left_retracts_and_never_tints_lyrics(self):
        w = self.window
        w.resize(1568, 882)
        w.apps += [dict(id=str(n), name="Редактор очень длинных названий приложений " * 3,
                        path="/apps/editor.desktop", is_game=False) for n in range(6)]
        w.rebuild_filter()
        with tide.offscreen(w.width(), w.height()) as renderer:
            extents = []
            for opened, closed in ((0., -1.), (.18, -1.), (.28, -1.), (1., -1.), (1., .5), (1., 1.)):
                w.render_scene(renderer, tide.Motion(.3, opened, closed, 0., 0.))
                img = tide.read_frame(w.width(), w.height())
                self.assertTrue(all(img.pixelColor(x, 15).alpha() == 0 for x in range(0, 1568, 8)))
                self.assertTrue(all(img.pixelColor(x, y).alpha() == 0
                                    for x in range(610, 1568, 12) for y in range(0, 882, 11)))
                extents.append(sum(img.pixelColor(x, 467).alpha() > 180 for x in range(623)))
            self.assertEqual(extents[0], 0)
            self.assertLess(0, extents[1])
            self.assertLess(extents[1], extents[2])
            self.assertLess(extents[2], extents[3])
            self.assertLess(extents[4], extents[3])
            self.assertGreater(extents[4], 0)
            self.assertEqual(extents[5], 0)
            # Even an elided title and the following labels must fit inside the water.
            w.selected = len(w.filtered) - 1
            rest = tide.Motion(0., 1., -1., 0., 0.)
            w.render_scene(renderer, rest)
            frame = tide.read_frame(w.width(), w.height())
            self.assertTrue(any(frame.pixelColor(x, 467).red() > 200 for x in range(140, 430)))
            for row in w.painted[:-1]:
                self.assertTrue(any(frame.pixelColor(x, int(row.y)).red() > 200 for x in range(115, 332)))
            w.render_scene(renderer, rest, dark_backdrop=True)
            dark = tide.read_frame(w.width(), w.height())
            self.assertEqual(dark.pixelColor(1220, 735).name(), '#21252b')
            self.assertEqual(dark.pixelColor(1220, 735).alpha(), 255)

    def test_mouse_hit_uses_the_rendered_result_name_and_scope(self):
        from PySide6.QtCore import QEvent, QPointF
        from PySide6.QtGui import QMouseEvent
        w = self.window
        w.resize(3440, 1440)
        scale, x, y = tide.layout(3440, 1440)

        def click(point):
            p = QPointF(x + point.x() * scale, y + point.y() * scale)
            button = overlay.Qt.MouseButton.LeftButton
            event = QMouseEvent(QEvent.Type.MouseButtonPress, p, p, button, button,
                                overlay.Qt.KeyboardModifier.NoModifier)
            self.app.sendEvent(w, event)

        motion = tide.Motion(0., 1., -1., 0., 0.)
        w.painted = motion.rows(len(w.filtered), w.selected)
        w.painted_scope = motion.scope_rect()
        neighbour = w.painted[0]
        click(QPointF(neighbour.x + 115, neighbour.y))
        self.assertEqual(w.selected, neighbour.index)
        self.assertEqual(w.spring.position, 0.)
        click(tide.SCOPE.center())
        self.assertEqual(w.scope, 'all')
        self.assertEqual(w.caption().title, 'Zen Browser')
        self.assertFalse(w.painted)
        w.painted = motion.rows(len(w.filtered), w.selected)
        click(QPointF(1100, 450))
        self.assertFalse(w.running)

    def test_wheel_and_click_cannot_launch_a_result_before_its_headline_is_painted(self):
        from PySide6.QtCore import QEvent, QPoint, QPointF
        from PySide6.QtGui import QMouseEvent, QWheelEvent
        w = self.window
        rest = tide.Motion(0., 1., -1., 0., 0.)
        w.painted = rest.rows(len(w.filtered), w.selected)
        scale, _, _ = tide.layout(w.width(), w.height())
        pos = QPointF(180, 559) * scale
        button = overlay.Qt.MouseButton.LeftButton
        mods = overlay.Qt.KeyboardModifier.NoModifier
        self.app.sendEvent(w, QWheelEvent(pos, pos, QPoint(), QPoint(0, -120), overlay.Qt.MouseButton.NoButton,
                                        mods, overlay.Qt.ScrollPhase.ScrollUpdate, False))
        self.assertEqual(w.selected, 1)
        with patch.object(overlay.QProcess, "startDetached", return_value=(True, 1)) as launch:
            self.app.sendEvent(w, QMouseEvent(QEvent.Type.MouseButtonPress, pos, pos, button, button, mods))
            launch.assert_not_called()
            w.painted = rest.rows(len(w.filtered), w.selected)
            pos = QPointF(180, 467) * scale
            self.app.sendEvent(w, QMouseEvent(QEvent.Type.MouseButtonPress, pos, pos, button, button, mods))
            launch.assert_called_once()
            self.assertEqual(launch.call_args.args[1][-1], '/apps/zen.desktop')
            self.assertFalse(w.running)

    def test_escape_while_closing_cannot_launch_and_cleanup_cancels_the_timer(self):
        w = self.window
        w.reduced_motion = False
        w.enter_started = 1.
        w.timer.start()
        w.open_flag.touch()
        self.key(overlay.Qt.Key.Key_Escape)
        self.assertIsNotNone(w.close_started)
        with patch.object(overlay.QProcess, 'startDetached', return_value=(True, 1)) as launch:
            self.key(overlay.Qt.Key.Key_Return)
            launch.assert_not_called()
        w.close_started -= overlay.CLOSE_SECONDS
        w.animate()
        self.assertFalse(w.running)
        self.assertFalse(w.timer.isActive())
        self.assertFalse(w.open_flag.exists())

    def test_picker_does_not_send_new_toggles_to_legacy_socket(self):
        w = self.window
        self.assertEqual(w.open_flag, apps_open.open_flag_path())
        self.assertNotIn(apps_open.socket_path().name, ('overlay.sock', 'tide.sock'))
        for name in ('overlay.sock', 'open', 'tide.sock', 'tide.open'):
            (overlay.runtime_dir() / name).touch()
        self.assertFalse(apps_open.picker_is_open())
        w.open_flag.touch()
        apps_open.socket_path().touch()
        self.assertTrue(apps_open.picker_is_open())


@unittest.skipUnless(os.environ.get("APP_PICKER_TEST_OUTPUT") and os.environ.get("QT_QPA_PLATFORM") == "wayland",
                     "requires an isolated Wayland output")
class TideWaylandTests(unittest.TestCase):
    def setUp(self):
        # Never route a launch or a socket command to an existing desktop.
        self.runtime = Path(os.environ["XDG_RUNTIME_DIR"])
        self.assertNotEqual(self.runtime.resolve(), Path(f"/run/user/{os.getuid()}"))
        self.assertEqual(os.environ["WAYLAND_DISPLAY"], "tide-qt")
        self.assertIsNone(overlay.shutil.which("uwsm"))
        self.app = overlay.QApplication.instance() or overlay.QApplication([])
        self.app.setQuitOnLastWindowClosed(False)

    def test_launcher_starts_one_resident_and_reuses_it_until_quit(self):
        from PySide6.QtCore import QFileSystemWatcher
        from PySide6.QtTest import QSignalSpy

        tmp = self.enterContext(tempfile.TemporaryDirectory(dir=self.runtime))
        self.enterContext(patch.dict(os.environ, APP_PICKER_RUNTIME_DIR=tmp, APP_PICKER_STATE_DIR=tmp,
                                     XDG_DATA_HOME=tmp, XDG_DATA_DIRS=tmp))
        watcher = QFileSystemWatcher([tmp])
        changes = QSignalSpy(watcher.directoryChanged)
        popen = apps_open.subprocess.Popen
        processes = []

        def start(*args, **kwargs):
            proc = popen(*args, **kwargs)
            processes.append(proc)
            self.addCleanup(proc.wait, timeout=5)
            self.addCleanup(proc.terminate)
            return proc

        with patch.object(apps_open.subprocess, "Popen", side_effect=start):
            for expected in (True, False, True):
                self.assertEqual(apps_open.main(), 0)
                self.assertEqual(len(processes), 1)
                # Cache publish, socket bind and the open flag are separate events.
                for _ in range(5):
                    if apps_open.picker_is_open() == expected or not changes.wait(3000):
                        break
                self.assertEqual(apps_open.picker_is_open(), expected)
            self.assertTrue(apps_open._send_overlay_command("quit"))
            self.assertEqual(processes[0].wait(timeout=5), 0)
            self.assertFalse(apps_open.socket_path().exists())
            self.assertFalse(apps_open.open_flag_path().exists())

    def test_live_window_search_launch_and_reopen(self):
        from PySide6.QtTest import QTest, QSignalSpy
        from PySide6.QtWidgets import QWidget

        class CaptureWindow(overlay.PickerWindow):
            # NoPartialUpdate does not preserve the back buffer after swap.
            # Read the real paint pass before handing its buffer to Wayland.
            capture_next = False

            def paintGL(self):
                super().paintGL()
                if self.capture_next:
                    self.capture_next = False
                    ratio = self.devicePixelRatio()
                    self.capture = tide.read_frame(round(self.width() * ratio), round(self.height() * ratio))

            def snapshot(self):
                self.capture_next = True
                self.update()
                if not QSignalSpy(self.frameSwapped).wait(3000) or self.capture_next:
                    raise AssertionError("no fresh frame submitted to Wayland")
                return self.capture

        output = Path(os.environ["APP_PICKER_TEST_OUTPUT"])
        app = self.app
        with tempfile.TemporaryDirectory(dir=self.runtime) as tmp:
            root = Path(tmp)
            apps = root / "applications"
            apps.mkdir()
            marker = root / "launched"
            catalogue = [
                ("so.stencil.tern", "Tern"), ("com.ayugram.desktop", "AyuGram Desktop"),
                ("zen", "Zen Browser"), ("blender", "Blender"), ("mpv", "mpv"),
                ("dev.zed.Zed", "Zed"), ("emacs", "Emacs"), ("com.obsproject.Studio", "OBS Studio"),
                ("discord", "Discord"), ("probe", "Rift Probe"),
            ]
            for name, title in catalogue:
                (apps / f"{name}.desktop").write_text(
                    f"[Desktop Entry]\nType=Application\nName={title}\nIcon={name}\n"
                    f"Exec=/usr/bin/touch {marker if name == 'probe' else root / 'wrong'}\n"
                    f"Categories={'Game' if name == 'probe' else 'Office'};\n")
            state = root / "state"
            (state / "quickshell").mkdir(parents=True)
            (state / "quickshell/pins.json").write_text(json.dumps({"ids": [key for key, _ in catalogue]}))
            with patch.dict(os.environ, APP_PICKER_RUNTIME_DIR=tmp, APP_PICKER_STATE_DIR=str(state),
                            APP_PICKER_DISABLE_QS_SEED="0", XDG_STATE_HOME=str(state)):
                apps_open.write_cache(apps_open.discover_apps([root]))
                background = QWidget()
                self.addCleanup(background.close)
                background.showFullScreen()
                self.assertTrue(QTest.qWaitForWindowFocused(background, 3000))
                w = CaptureWindow(app)
                self.addCleanup(w.close)
                w.show_picker()
                self.assertTrue(QTest.qWaitForWindowExposed(w, 5000))
                self.assertTrue(QTest.qWaitForWindowFocused(w, 3000))
                swapped = QSignalSpy(w.frameSwapped)
                self.assertTrue(swapped.wait(3000))
                self.assertTrue(w.isValid())
                self.assertEqual(w.size(), app.primaryScreen().size())
                QTest.qWait(550)
                self.assertTrue(w.running and w.timer.isActive())
                self.assertIsNotNone(w.renderer)
                self.assertTrue(w.painted)
                self.assertEqual(w.caption().title, "Tern")
                frame = w.snapshot()
                self.assertFalse(frame.isNull())
                self.assertTrue(w.renderer.has_art)
                self.assertFalse(w.desktop)
                self.assertEqual(frame.pixelColor(130, 195).alpha(), 255)
                self.assertEqual(frame.pixelColor(60, 10).alpha(), 0)
                self.assertEqual(frame.pixelColor(w.width() // 2, w.height() // 2).alpha(), 0)
                self.assertTrue(frame.save(str(output / "opened.png")))
                QTest.qWait(420)
                self.assertNotEqual(frame, w.snapshot())
                self.assertGreater(swapped.count(), 3)
                for key, title in ((overlay.Qt.Key.Key_Right, "AyuGram Desktop"), (overlay.Qt.Key.Key_Down, "Zen Browser")):
                    QTest.keyClick(w, key)
                    QTest.qWait(380)
                    self.assertEqual(w.caption().title, title)
                self.assertTrue(w.snapshot().save(str(output / "zen.png")))
                for c in "ZEN":
                    QTest.keyClick(w, getattr(overlay.Qt.Key, "Key_" + c))
                self.assertTrue(w.snapshot().save(str(output / "search.png")))
                self.assertEqual(w.caption().title, "Zen Browser")
                self.assertEqual(len(w.filtered), 1)
                QTest.keyClick(w, overlay.Qt.Key.Key_Escape)
                self.assertTrue(w.running)
                self.assertEqual(w.query, "")
                QTest.keyClick(w, overlay.Qt.Key.Key_Tab)
                self.assertEqual(w.scope, "all")
                QTest.keyClick(w, overlay.Qt.Key.Key_Tab)
                for c in "PROBE":
                    QTest.keyClick(w, getattr(overlay.Qt.Key, "Key_" + c))
                QTest.qWait(220)
                self.assertTrue(w.used_game_fallback)
                self.assertEqual(w.caption().title, "Rift Probe")
                self.assertTrue(w.snapshot().save(str(output / "filtered.png")))
                QTest.keyClick(w, overlay.Qt.Key.Key_Return)
                self.assertFalse(w.isVisible())
                self.assertFalse(w.timer.isActive())
                self.assertFalse(w.open_flag.exists())
                background.hide()
                # Weston has no Hyprland IPC. Supply just the two compositor replies;
                # use the same live GL context and picker instance on an empty workspace.
                monitor = {"name": app.primaryScreen().name(), "focused": True, "activeWorkspace": {"id": 2}}
                replies = [overlay.subprocess.CompletedProcess([], 0, stdout=json.dumps(value))
                           for value in ([], [monitor])]
                with (patch.dict(os.environ, APP_PICKER_NO_HYPRCTL="0"),
                      patch.object(overlay.subprocess, "run", side_effect=replies) as ipc):
                    w.toggle_picker()
                    self.assertEqual([call.args[0][1] for call in ipc.call_args_list], ["clients", "monitors"])
                self.assertTrue(QTest.qWaitForWindowExposed(w, 5000))
                self.assertTrue(QTest.qWaitForWindowFocused(w, 3000))
                QTest.qWait(560)
                self.assertTrue(w.desktop)
                desktop = w.snapshot()
                self.assertTrue(desktop.save(str(output / "desktop.png")))
                self.assertLess(desktop.pixelColor(130, 195).alpha(), 64)
                self.assertGreaterEqual(desktop.pixelColor(220, 740).alpha(), 238)
                for image in (frame, desktop):
                    self.assertTrue(all(image.pixelColor(x, y).alpha() == 0
                                        for x in range(w.width() // 2 - 200, w.width() // 2 + 200, 3)
                                        for y in range(1125, 1250, 3)))
                    self.assertEqual(image.pixelColor(w.width() // 2, w.height() // 2).alpha(), 0)
                self.assertTrue(marker.exists())
                self.assertFalse((root / "wrong").exists())
                self.assertEqual(w.query, "")
                self.assertEqual(w.caption().title, "Tern")
                QTest.keyClick(w, overlay.Qt.Key.Key_Escape)
                self.assertIsNotNone(w.close_started)
                QTest.qWait(450)
                self.assertFalse(w.isVisible())
                self.assertFalse(w.timer.isActive())

                w.show_picker()
                self.assertTrue(QTest.qWaitForWindowFocused(w, 3000))
                other = QWidget()
                self.addCleanup(other.close)
                other.show()
                other.activateWindow()
                self.assertTrue(QTest.qWaitForWindowFocused(other, 3000))
                self.assertFalse(w.isVisible())
                self.assertFalse(w.open_flag.exists())
                self.assertFalse(w.timer.isActive())


if __name__ == "__main__":
    unittest.main()
