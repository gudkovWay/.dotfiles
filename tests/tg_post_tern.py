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
        self.gallery = os.environ.get("TG_POST_EXAMPLES")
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
        self.checks = []
        self.history_ids = []
        self.race = self.update = None

        @web.middleware
        async def observe(request, handler):
            if request.path == "/publish/history":
                self.history_ids.append(request.query.get("operation_id"))
            response = await handler(request)
            if request.path == "/publish" and response.status == 200:
                data = json.loads(response.body)
                if data["status"] == "dry-run":
                    self.checks.append(data)
                    if self.update and len(self.checks) == 1:
                        # Simulate an agent save while this older response is in flight.
                        (self.root / "post.html").write_text(self.update)
                        await asyncio.sleep(0.45)
                    if self.race:
                        self.store.reserve_publish_operation(
                            operation_id="other-publisher", revision=data["revision"],
                            delivery_revision=data["delivery_revision"], project="posts")
                        if self.race == "unknown":
                            self.store.finish_publish_operation(operation_id="other-publisher", status="unknown")
            return response

        app = web.Application(middlewares=[observe])
        with patch.object(publish, "CONF_DIR", conf):
            publish.register(app, notify.Mail(bot, self.store, lambda _: None), self.store)
        server = TestServer(app, host="127.0.0.1")
        await server.start_server()
        self.server = server
        self.addAsyncCleanup(server.close)
        (conf / "config.json").write_text(json.dumps({"hooks_host": "127.0.0.1", "hooks_port": server.port,
                                                    "publish_media_roots": [str(self.root)]}))
        self.source = self.root / "post1.json"
        self.source.write_text(json.dumps({"file": "post.html", "project": "posts", "format": "html"}))
        (self.root / "post.html").write_text('<h1>Release notes</h1><p>Preview content</p>'
                                            '<details open><summary>Changelog</summary>'
                                            '<table><tr><th colspan="2">Version</th></tr>'
                                            '<tr><td>First</td><td>Second</td></tr></table></details>')

    async def drive(self, actions, *, before_open="", output=None, size="860x900", review=True):
        scenario = self.root / "delivery.txt"
        start = '''plugins expect "Готово"
click ".tg-cta .sf-button"
plugins expect "Проверьте адрес"
''' if review else ""
        scenario.write_text(f'''plugins fixtures
{before_open}
open-files "{self.source}"
{start}{actions}
''')
        proc = await asyncio.create_subprocess_exec(self.tern, "shot", str(scenario), "--theme", "dark",
            "--flat", "--scale", "1", "--size", size, "--out", str(output or self.out), cwd=self.root, env=self.env,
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

    arm = '''click ".tg-address .sf-button"
plugins expect "Адрес подтверждён"
'''
    send = arm + 'click ".tg-send .sf-button"\n'

    def elements(self, name):
        return json.loads((self.out / f"{name}-dark.layout.json").read_text())["elements"]

    async def test_cancel_does_not_send(self):
        await self.drive('shot confirm\n' + self.arm + '''shot armed
key Escape
plugins expect "Готово"
shot cancelled''')
        self.assertEqual(self.transport.requests, [])
        self.assertEqual(len(self.checks), 1)

    async def test_confirm_reports_diff_and_history_without_retry(self):
        await self.drive(self.send + '''plugins expect "Опубликовано"
shot different
key Escape
plugins expect "Уже опубликовано"
click ".tg-history .sf-button"
plugins expect "История публикаций"
shot history
click ".tg-sheet.history .sf-section-head"
wait 300
shot history-detail''')
        self.assertEqual(self.history_ids, [None])
        self.assertEqual(len(self.transport.requests), 1)
        sent = self.transport.requests[0]
        self.assertEqual((sent.chat_id, sent.message_thread_id, sent.disable_notification), (101, 42, True))
        self.assertEqual(sent.rich_message.html, (self.root / "post.html").read_text())

    async def test_match(self):
        from tests.test_rich_post import _server_rich_message_match
        rich = _server_rich_message_match()
        blocks = [b for b in rich.blocks if b.type in ("heading", "paragraph", "details")]
        self.transport.return_rich_message = rich.model_copy(update={"blocks": blocks})
        self.transport.send_delay = 3
        (self.root / "post.html").write_text(
            "<h1>Память агента</h1><p>Как устроена локальная память</p>"
            "<details><summary>Подробности</summary><table><tr><th>Источник</th><th>Контекст</th></tr>"
            "<tr><td>Репозиторий</td><td>Решения</td></tr></table></details>")
        await self.drive(self.send + '''plugins expect "Отправляем"
motion-at 500
shot sending
thaw
plugins expect "Опубликовано"
shot match
click ".tg-stack .sf-section-head"
wait 500
shot audit''')
        self.assertTrue(any("tg-flight" in e["path"] for e in self.elements("sending")))
        self.assertEqual(self.store.list_publish_history()[0]["receipt"]["structural_diff"]["status"], "match")

    async def test_png_only_change_disarms_confirmation(self):
        self.source.write_text(json.dumps({
            "project": "posts", "file": "post.html", "format": "html",
            "media": [{"id": "art", "type": "photo", "path": "watched-dark.png"}],
        }))
        (self.root / "post.html").write_text('<h1>Release notes</h1><img src="tg://photo?id=art"/>')
        await self.drive(self.arm + '''shot watched
plugins expect "Готово"
shot invalidated''', before_open="shot watched", output=self.root)
        surface = json.loads((self.root / "invalidated-dark.layout.json").read_text())
        self.assertFalse(any("tg-sheet" in e["path"] for e in surface["elements"]))
        self.assertNotEqual(self.checks[0]["revision"], self.checks[-1]["revision"])
        self.assertEqual(self.transport.requests, [])

    async def test_stale_topic_is_not_recreated(self):
        self.transport.dead_topics.add(42)
        await self.drive(self.send + '''plugins expect "Адрес изменился"
shot stale''')
        self.assertEqual([m.__api_method__ for m in self.transport.requests], ["sendRichMessage"])
        self.assertIsNone(self.store.get_topic("posts"))

    async def test_duplicate_requires_explicit_second_confirmation(self):
        await self.drive(self.send + '''plugins expect "Опубликовано"
key Escape
plugins expect "Уже опубликовано"
click ".tg-cta .sf-button"
plugins expect "Проверьте адрес"
shot duplicate
''' + self.send + 'plugins expect "Опубликовано"')
        self.assertEqual(len(self.transport.requests), 2)
        operations = self.store.list_publish_history()
        self.assertEqual(len({op["operation_id"] for op in operations}), 2)

    async def test_unknown_blocks_retry(self):
        self.transport.fail_network = True
        await self.drive(self.send + '''plugins expect "Доставка не подтверждена"
shot unknown
key Escape
plugins expect "Проверьте историю"
click ".tg-cta .sf-button"
plugins expect "История публикаций"''')
        self.assertEqual(len(self.transport.requests), 1)
        self.assertEqual(self.history_ids, [self.checks[0]["operation_id"]])

    async def parallel_send(self, status, message):
        self.race = status
        await self.drive(self.send + f'''plugins expect "{message}"
key Escape
plugins expect "Проверьте историю"
click ".tg-cta .sf-button"
plugins expect "История публикаций"''')
        self.assertEqual(self.history_ids, ["other-publisher"])
        self.assertEqual(self.transport.requests, [])

    async def test_in_flight_tracks_winner(self):
        await self.parallel_send("sending", "Публикация уже идёт")

    async def test_unknown_tracks_winner(self):
        await self.parallel_send("unknown", "Доставка не подтверждена")

    async def test_offline_keeps_reader(self):
        await self.server.close()
        await self.drive('''plugins expect "Нет связи с публикацией"
key m
wait 350
plugins expect "Preview content"
shot offline''', review=False)
        self.assertEqual(self.transport.requests, [])

    async def test_secret_disables_marking_and_verification(self):
        (self.root / "post.html").write_text("<p>sk-" + "a" * 22 + "</p>")
        await self.drive('''plugins expect "Возможна утечка"
shot blocked''', review=False)
        self.assertFalse(any("tg-pin" in e["path"] for e in self.elements("blocked")))
        self.assertEqual(self.checks, [])

    async def test_agent_edit_during_verification(self):
        self.update = '<h1>Release notes</h1><p>Теперь поиск выполняется локально, без обращения к сети.</p>'
        await self.drive('''plugins expect "Preview content"
click ".tg-mark .sf-button"
plugins expect "Теперь поиск"
motion-at 220
shot updating
thaw
plugins expect "Выбрано: 0"
key Escape
plugins expect "Готово"
shot updated''', review=False)
        self.assertEqual(len(self.checks), 2)
        self.assertNotEqual(self.checks[0]["revision"], self.checks[1]["revision"])
        self.assertEqual(self.transport.requests, [])

    async def test_read_and_collect(self):
        # Optional local gallery source; copy only manifest, body and referenced
        # media into the test server's private root. No live bot configuration.
        gallery = self.gallery
        if gallery:
            for index in (1, 2):
                manifest = Path(gallery) / f"post{index}.json"
                data = json.loads(manifest.read_text())
                for name in [manifest.name, data["file"], *(m["path"] for m in data["media"])]:
                    self.assertEqual(Path(name).name, name)
                    shutil.copyfile(manifest.parent / name, self.root / name)
        await self.drive('''plugins expect "Готово"
wait 850
shot mobile
key m
click ".tg-settings .sf-button"
plugins expect "Компьютер · 640"
shot settings
click ".tg-settings .sf-button"
plugins expect "Готово"
move 40 400
shot desktop
click ".tg-cta .sf-button"
plugins expect "Проверьте адрес"
shot review
click ".tg-address .sf-button"
plugins expect "Адрес подтверждён"
shot approved
key Escape
plugins expect "Готово"
hover ".tg-body > .tg-block:nth-child(2)"
click ".tg-body > .tg-block:nth-child(2) .tg-pin .sf-button"
plugins expect "Наводка скопирована"
click ".tg-mark .sf-button"
plugins expect "Выбрано: 0"
click ".tg-body > .tg-block:nth-child(1) .tg-pin .sf-button"
click ".tg-body > .tg-block:nth-child(2) .tg-pin .sf-button"
plugins expect "Выбрано: 2"
move 40 400
wait 300
shot notes
click ".tg-cta .sf-button"
plugins expect "Подборка скопирована"
key Escape
plugins expect "Готово"
''' + ('''click ".tg-series .sf-button"
plugins expect "Выберите пост"
shot series
click ".tg-pocket .sf-button:nth-child(2)"
plugins expect "Write Path"
plugins expect "Готово"
move 40 400
wait 1400
click ".sf-carousel-arrow.next"
wait 650
move 40 400
shot slides
size 410 900 1
key m
click ".tg-mark .sf-button"
plugins expect "Выбрано: 0"
wait 600
shot narrow''' if gallery else ""), review=False, size="940x1060")
        self.assertEqual(len(self.checks), 2 if gallery else 1)
        self.assertEqual(self.transport.requests, [])
        pins = [e for e in self.elements("notes") if e["path"].endswith("tg-pin.selected")]
        self.assertEqual(len(pins), 2)
        for shot, width in [("mobile", 342), ("desktop", 576)]:
            body = next(e for e in self.elements(shot) if e["path"].endswith("tg-body"))
            self.assertEqual(body["rect"][2], width)
        if gallery:
            current = next(e for e in self.elements("slides")
                           if "sf-carousel-slide.on>" in e["path"] and "sf-image" in e["path"])
            self.assertNotIn("missing", current["path"])
            self.assertEqual(current["rect"][2:], [576, 360])


if __name__ == "__main__":
    unittest.main()
