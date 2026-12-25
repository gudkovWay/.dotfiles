"""Opt-in native integration: run with remote-ai-manage's venv and Tern installed.

REMOTE_AI_MANAGE_DIR must name the checkout with the v1 tests. Only its fake
aiogram session is used. No access to the user's Tern or bot configuration.
"""
import asyncio
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
PLUGIN = ROOT / "config/tern/plugins/tg-post"


class TelegramPostSurface(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        remote = Path(os.environ["REMOTE_AI_MANAGE_DIR"]).resolve()
        self.tern = shutil.which("tern")
        self.assertIsNotNone(self.tern)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.out = Path(os.environ.get("TG_POST_SHOTS", str(self.root / "shots")))
        self.env = {"PATH": "/usr/bin:/bin", "SHELL": "/bin/bash", "LANG": "C.UTF-8",
                    "STENCIL_GPU": "cpu", "REMOTE_AI_MANAGE_DIR": str(remote), "PYTHONDONTWRITEBYTECODE": "1"}
        for key in ("HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_RUNTIME_DIR",
                    "XDG_CACHE_HOME", "STENCIL_FIXTURE_ROOT"):
            folder = self.root / key
            folder.mkdir(mode=0o700)
            self.env[key] = str(folder)
        plugins = self.root / "tern-plugins/fixtures"
        plugins.mkdir(parents=True)
        (plugins / "tg-post").symlink_to(PLUGIN)
        self.env["STENCIL_LOG_DIR"] = str(self.out / "logs")
        self.enterContext(patch.dict(os.environ, self.env, clear=True))
        self.enterContext(patch.object(sys, "path", [str(remote), *sys.path]))
        from aiohttp import web
        from aiohttp.test_utils import TestServer
        from aiogram import Bot
        from remote import config, notify, publish
        from remote.store import Store
        from tests.test_rich_post import _ContractTransport, _server_rich_message_different

        self.store = Store(str(self.root / "test.db"))
        self.addCleanup(self.store.close)
        self.store.remember_topic("posts", 101, 42)
        self.transport = _ContractTransport()
        self.transport.return_rich_message = _server_rich_message_different()
        self.addAsyncCleanup(self.transport.close)
        bot = Bot("42:test-token", session=self.transport)
        self.enterContext(patch.dict(config.C, chat=101, topics=True, publish_media_roots=[str(self.root)]))
        conf = self.root / "XDG_CONFIG_HOME/remote-ai"
        conf.mkdir()
        (conf / "hook-secret").write_text("isolated-test-only")
        app = web.Application()
        with patch.object(publish, "CONF_DIR", conf):
            publish.register(app, notify.Mail(bot, self.store, lambda _: None), self.store)
        server = TestServer(app, host="127.0.0.1")
        await server.start_server()
        self.addAsyncCleanup(server.close)
        (conf / "config.json").write_text(json.dumps({"hooks_host": "127.0.0.1", "hooks_port": server.port,
                                                    "publish_media_roots": [str(self.root)]}))
        self.source = self.root / "post1.json"
        self.source.write_text(json.dumps({"file": "post.html", "project": "posts", "format": "html"}))
        (self.root / "post.html").write_text('<h1>Release notes</h1><p>Preview content</p>'
                                            '<details open><summary>Changelog</summary>'
                                            '<table><tr><th colspan="2">Version</th></tr>'
                                            '<tr><td>First</td><td>Second</td></tr></table></details>')

    async def drive(self, actions, *, before_open="", output=None):
        scenario = self.root / "delivery.txt"
        scenario.write_text(f'''plugins fixtures
{before_open}
open-files "{self.source}"
plugins expect "Release notes"
key d
plugins expect "Private"
click ".tg-capsule .sf-button:last-child"
plugins expect "Подтверждение · "
{actions}
''')
        proc = await asyncio.create_subprocess_exec(self.tern, "shot", str(scenario), "--theme", "dark",
            "--flat", "--scale", "1", "--size", "860x900", "--out", str(output or self.out), cwd=self.root, env=self.env,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
        try:
            stdout, _ = await asyncio.wait_for(proc.communicate(), timeout=90)
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()
        self.assertEqual(proc.returncode, 0, f"{stdout.decode(errors='replace')}\n"
                         f"Transport calls: {len(self.transport.requests)}; "
                         f"operations: {self.store.list_publish_history()}")

    async def test_cancel_does_not_send(self):
        await self.drive('''click ".tg-gate-rail .sf-button"
plugins expect "Взведено"
shot armed
click ".tg-gate-footer .sf-button:first-child"
plugins expect "Проверено · "
shot cancelled''')
        self.assertEqual(self.transport.requests, [])

    async def test_confirm_reports_diff_and_history_without_retry(self):
        await self.drive('''click ".tg-gate-rail .sf-button"
plugins expect "Взведено"
click ".tg-gate-footer .sf-button:last-child"
plugins expect "Опубликовано · сообщение #101"
shot receipt
key Escape
plugins expect "Отправлено с отличиями"
click ".tg-capsule .sf-button:nth-child(4)"
plugins expect "Закрыть историю"
click ".tg-lint-panel .sf-section-head"
wait 300
shot history''')
        self.assertEqual(len(self.transport.requests), 1)
        sent = self.transport.requests[0]
        self.assertEqual((sent.chat_id, sent.message_thread_id, sent.disable_notification), (101, 42, True))
        self.assertEqual(sent.rich_message.html, (self.root / "post.html").read_text())

    async def test_png_only_change_disarms_confirmation(self):
        # The second native shot replaces the exact PNG the dry-run inspected.
        # Neither the manifest nor its HTML changes while ConfirmGate is armed.
        self.source.write_text(json.dumps({
            "project": "posts", "file": "post.html", "format": "html",
            "media": [{"id": "art", "type": "photo", "path": "watched-dark.png"}],
        }))
        (self.root / "post.html").write_text('<h1>Release notes</h1><img src="tg://photo?id=art"/>')
        await self.drive('''click ".tg-gate-rail .sf-button"
plugins expect "Взведено"
shot watched
plugins expect "Версия изменилась"
click ".tg-capsule .sf-button:last-child"
wait 300
shot invalidated''', before_open="shot watched", output=self.root)
        surface = json.loads((self.root / "invalidated-dark.layout.json").read_text())
        self.assertFalse(any("tg-gate-rail" in e["path"] for e in surface["elements"]))
        self.assertEqual(self.transport.requests, [])

    async def test_stale_topic_is_not_recreated(self):
        self.transport.dead_topics.add(42)
        await self.drive('''click ".tg-gate-rail .sf-button"
plugins expect "Взведено"
click ".tg-gate-footer .sf-button:last-child"
plugins expect "ROUTE_STALE"
shot stale''')
        self.assertEqual([m.__api_method__ for m in self.transport.requests], ["sendRichMessage"])
        self.assertIsNone(self.store.get_topic("posts"))

    async def test_duplicate_requires_explicit_second_confirmation(self):
        await self.drive('''click ".tg-gate-rail .sf-button"
plugins expect "Взведено"
click ".tg-gate-footer .sf-button:last-child"
plugins expect "Опубликовано · сообщение #101"
key Escape
plugins expect "Отправлено с отличиями"
key d
plugins expect "Проверено · "
click ".tg-capsule .sf-button:last-child"
plugins expect "Подтверждение · "
shot duplicate
click ".tg-gate-rail .sf-button"
plugins expect "Взведено"
click ".tg-gate-footer .sf-button:last-child"
plugins expect "Опубликовано · сообщение #102"''')
        self.assertEqual(len(self.transport.requests), 2)
        operations = self.store.list_publish_history()
        self.assertEqual(len({op["operation_id"] for op in operations}), 2)

    async def test_unknown_blocks_retry(self):
        self.transport.fail_network = True
        await self.drive('''click ".tg-gate-rail .sf-button"
plugins expect "Взведено"
click ".tg-gate-footer .sf-button:last-child"
plugins expect "DELIVERY_UNKNOWN"
shot unknown
key Escape
key d
plugins expect "DELIVERY_UNKNOWN"''')
        self.assertEqual(len(self.transport.requests), 1)


if __name__ == "__main__":
    unittest.main()
