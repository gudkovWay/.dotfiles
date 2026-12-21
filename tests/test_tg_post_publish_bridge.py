# -*- coding: utf-8 -*-
"""Unit tests for config/tern/plugins/tg-post/scripts/publish_bridge.py."""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "config/tern/plugins/tg-post/scripts"))
import publish_bridge as pb  # noqa: E402


class TestTgPostPublishBridge(unittest.TestCase):
    def test_frontmatter_parsing_and_stripping(self):
        raw = (
            "---\n"
            "project: posts\n"
            "format: markdown\n"
            "silent: false\n"
            "topic_title: Releases\n"
            "media:\n"
            "  arch: ./architecture.png\n"
            "  flow: ./flow.png # comment\n"
            "documents:\n"
            "  spec: ./spec.pdf\n"
            "---\n\n"
            "Hello!\n\n"
            "![Diagram](tg://photo?id=arch)\n"
        )
        meta, body = pb.parse_frontmatter(raw, Path("/tmp/demo.tg.md"))
        self.assertEqual(meta["project"], "posts")
        self.assertEqual(meta["format"], "markdown")
        self.assertFalse(meta["silent"])
        self.assertEqual(meta["topic_title"], "Releases")
        self.assertEqual(meta["media"], {"arch": "./architecture.png", "flow": "./flow.png"})
        self.assertEqual(meta["documents"], {"spec": "./spec.pdf"})
        self.assertTrue(body.startswith("Hello!"))
        self.assertNotIn("project: posts", body)

    def test_plain_markdown_without_frontmatter(self):
        raw = "Plain text\n\nNo frontmatter."
        meta, body = pb.parse_frontmatter(raw, Path("/tmp/plain.md"))
        self.assertEqual(meta["project"], "posts")
        self.assertEqual(meta["format"], "markdown")
        self.assertTrue(meta["silent"])
        self.assertEqual(body, raw)

    def test_html_extension_autodetects_format(self):
        meta, _ = pb.parse_frontmatter("<b>Hi</b>", Path("/tmp/post.tg.html"))
        self.assertEqual(meta["format"], "html")

    def test_sidecar_merge_preserves_frontmatter_precedence(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            post = root / "demo.tg.md"
            post.write_text("---\nmedia:\n  a: ./from_fm.png\n---\nBody\n", encoding="utf-8")
            sidecar = root / "demo.media.json"
            sidecar.write_text(
                json.dumps([
                    {"id": "a", "path": "./from_sidecar.png", "type": "photo"},
                    {"id": "b", "path": "./extra.png", "type": "photo"},
                    {"id": "d", "path": "./doc.pdf", "type": "document"},
                ]),
                encoding="utf-8",
            )
            meta, _ = pb.parse_frontmatter(post.read_text(encoding="utf-8"), post)
            found = pb.merge_sidecar(meta, post)
            self.assertEqual(found, sidecar)
            self.assertEqual(meta["media"]["a"], "./from_fm.png")
            self.assertEqual(meta["media"]["b"], "./extra.png")
            self.assertEqual(meta["documents"]["d"], "./doc.pdf")

    def test_build_publish_argv_defaults_to_dry_run(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            post = root / "post.tg.md"
            clean = root / "clean.md"
            meta = {
                "project": "posts",
                "format": "markdown",
                "silent": True,
                "create_topic": False,
                "topic_title": None,
                "media": {"arch": "./arch.png"},
                "documents": {},
            }
            argv = pb.build_publish_argv(post, clean, meta, send=False)
            self.assertEqual(argv[5:8], ["-m", "remote", "publish"])
            self.assertIn("--dry-run", argv)
            self.assertNotIn("--send", argv)
            self.assertNotIn("--notify", argv)
            self.assertIn(f"arch={(root / 'arch.png').resolve()}", argv)

            argv_send = pb.build_publish_argv(post, clean, {**meta, "silent": False, "format": "html"}, send=True)
            self.assertIn("--send", argv_send)
            self.assertIn("--notify", argv_send)
            self.assertIn("--html", argv_send)


if __name__ == "__main__":
    unittest.main()
