#!/usr/bin/env python3
"""Hermetic tests for agents/skills/ui-craft/scripts/build-design-index.py."""
from __future__ import annotations

from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT_PATH = REPO_ROOT / "agents/skills/ui-craft/scripts/build-design-index.py"


SAMPLE_RECENT_0EWRQ4E = textwrap.dedent(
    """\
    # Krea Agent

    - **Item id:** `0ewrq4e`
    - **Source URL:** https://recent.design/i/0ewrq4e-krea-agent-landing-page

    ## Observed media facts

    ### Video media 0
    - Source bytes: `/tmp/raw.mp4` SHA-256 `deadbeef`

    ## Interaction/UX purpose and implementation options

    - **Inferred UX purpose (medium confidence):** Boilerplate text that must not leak.
    - Basis: title `Krea Agent`, tags `['Dark', 'Abstract', 'Experimental']`, description `Gravity distortion shader with particle streaks around a prompt input.`.
    """
)

SAMPLE_RECENT_GIAX8GR = textwrap.dedent(
    """\
    # OpenCode Reloaded

    - **Item id:** `giax8gr`
    - **Source URL:** https://recent.design/i/giax8gr-opencode-reloaded

    ## Observed media facts

    ### Video media 0
    - Per-frame trajectory records:
      - `0.5s`: Δ`(0,0)`, change `0.001`

    ## Interaction/UX purpose and implementation options

    - **Inferred UX purpose (medium confidence):** Boilerplate text.
    - Basis: title `OpenCode Reloaded`, tags `['Dark', 'Light', 'Kinetic Type']`, description `Dark-to-light mode transition with scrambled text decode.`.
    """
)

SAMPLE_SL_ANIM_POSITIVE = textwrap.dedent(
    """\
    # Access menu

    - **Component id:** `matte-permissions-menu`
    - **Category:** `menus`
    - **Description:** Access menu with keyboard navigation and local feedback.

    ## Catalog motion labels (observed metadata)

    - Offset reveal
    - These labels are catalog metadata; they are not treated as proof of a runtime animation.

    ## Observed source facts

    ### Package CSS
    - Reduced-motion evidence: 2 `prefers-reduced-motion` reference(s); forced-colors/high-contrast evidence: 1 reference(s).

    ### Package JavaScript
    - Events/listeners: `click`, `keydown`, `focusout`; key checks: `ArrowDown`, `Escape`, `Enter`, `addEventListener`.
    """
)

SAMPLE_SL_DOSSIER_NEGATED = textwrap.dedent(
    """\
    # Simple card

    - **Component id:** `glass-simple-card`
    - **Category:** `data-display`

    ## Catalog motion labels (observed metadata)

    - `glass`; `morph`
    - These labels are catalog metadata; they are not treated as proof of a runtime animation.

    ## Observed source facts

    ### Package CSS
    - Reduced motion evidence: - None observed.
    - Forced-colors/high-contrast evidence: - None observed.

    ### Package JavaScript
    - Events: none observed; key checks: none observed.

    ### Summary
    - Reduced motion evidence is present in 0 CSS package(s) and in 0 JavaScript package(s).
    - Forced-colors/high-contrast evidence is present in 0 CSS package(s).
    """
)

SAMPLE_SL_DOSSIER_REAL_GRAMMAR = textwrap.dedent(
    """\
    # Hold confirm

    - **Component id:** `matte-buttons-hold-confirm-v11`
    - **Category:** `buttons`

    ## Catalog motion labels (observed metadata)

    - `hold`
    - These labels are catalog metadata; they are not treated as proof of a runtime animation.

    ## Observed source facts

    ### Package CSS
    - Reduced motion evidence: - `public/packages/buttons-hold-confirm-v11/buttons.css:46` `@media (prefers-reduced-motion: reduce) {`
    - Forced-colors/high-contrast evidence: - None observed.

    ### Package JavaScript
    - Events: `abort`, `focusout`; key checks: ``, `Enter`, `Escape`; class operations: none observed.

    ### Summary
    - Reduced motion evidence is present in 1 CSS package(s) and in 0 JavaScript package(s).
    - Forced-colors/high-contrast evidence is present in 0 CSS package(s).
    """
)


class DesignIndexTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name) / "web"
        self.root.mkdir()
        (self.root / "0ewrq4e").mkdir()
        (self.root / "0ewrq4e/analysis.md").write_text(SAMPLE_RECENT_0EWRQ4E, encoding="utf-8")
        (self.root / "giax8gr").mkdir()
        (self.root / "giax8gr/analysis.md").write_text(SAMPLE_RECENT_GIAX8GR, encoding="utf-8")
        (self.root / "components/matte-permissions-menu").mkdir(parents=True)
        (self.root / "components/matte-permissions-menu/animation.md").write_text(
            SAMPLE_SL_ANIM_POSITIVE, encoding="utf-8"
        )
        (self.root / "components/glass-simple-card").mkdir(parents=True)
        (self.root / "components/glass-simple-card/dossier.md").write_text(
            SAMPLE_SL_DOSSIER_NEGATED, encoding="utf-8"
        )
        (self.root / "components/matte-buttons-hold-confirm-v11").mkdir(parents=True)
        (self.root / "components/matte-buttons-hold-confirm-v11/dossier.md").write_text(
            SAMPLE_SL_DOSSIER_REAL_GRAMMAR, encoding="utf-8"
        )
        # Excluded noise directories that must never be indexed
        (self.root / ".superpowers/sl-source").mkdir(parents=True)
        (self.root / ".superpowers/analysis.md").write_text("# Noise\n", encoding="utf-8")
        (self.root / "wt-flow-concepts").mkdir(parents=True)
        (self.root / "wt-flow-concepts/index.html").write_text("<html></html>", encoding="utf-8")

    def _run(self, *args: str):
        return subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--root", str(self.root), *args],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_deterministic_stdout_default_and_content_rules(self) -> None:
        r1 = self._run()
        r2 = self._run()
        self.assertEqual(r1.returncode, 0, r1.stderr)
        self.assertEqual(r1.stdout, r2.stdout)
        # Read-only default must NOT write INDEX.md
        self.assertFalse((self.root / "INDEX.md").exists())

        out = r1.stdout
        # No Markdown tables
        self.assertFalse(any(line.startswith("|") for line in out.splitlines()))
        # Alpha-prefixed headings + aliases + verified cross-links
        self.assertIn("## recent-0ewrq4e · Krea Agent", out)
        self.assertIn("`recent0ewrq4e`", out)
        self.assertIn("living-field-composer", out)
        self.assertIn("## recent-giax8gr · OpenCode Reloaded", out)
        self.assertIn("`recentgiax8gr`", out)
        self.assertIn("text-decode-wave", out)
        self.assertIn("## sl-matte-permissions-menu · Access menu", out)
        self.assertIn("## sl-glass-simple-card · Simple card", out)

        # Excludes boilerplate & raw dumps
        self.assertNotIn("Inferred UX purpose", out)
        self.assertNotIn("deadbeef", out)
        self.assertNotIn("Per-frame trajectory", out)

        # Positive vs negated a11y markers
        perm_block = out.split("## sl-matte-permissions-menu")[1].split("## ")[0]
        self.assertIn("keyboard (ArrowDown, Escape, Enter)", perm_block)
        self.assertNotIn("addEventListener", perm_block)
        self.assertIn("focusout", perm_block)
        self.assertIn("reduced motion", perm_block)
        self.assertIn("forced colors", perm_block)

        neg_block = out.split("## sl-glass-simple-card")[1].split("## ")[0]
        self.assertIn("Observed source markers: none recorded.", neg_block)
        self.assertNotIn("forced colors", neg_block)
        self.assertNotIn("reduced motion", neg_block)
        self.assertNotIn("keyboard", neg_block)

        # Real dossier grammar: leading empty backtick token + Events: focusout + bulleted None observed
        hold_block = out.split("## sl-matte-buttons-hold-confirm-v11")[1].split("## ")[0]
        self.assertIn("keyboard (Enter, Escape)", hold_block)
        self.assertIn("focusout", hold_block)
        self.assertIn("reduced motion", hold_block)
        self.assertNotIn("forced colors", hold_block)

    def test_write_and_check_lifecycle_and_marker_guard(self) -> None:
        # Missing file -> --check exits 1
        r_miss = self._run("--check")
        self.assertEqual(r_miss.returncode, 1)

        # --write succeeds and subsequent --check exits 0
        r_write = self._run("--write")
        self.assertEqual(r_write.returncode, 0, r_write.stderr)
        idx = self.root / "INDEX.md"
        self.assertTrue(idx.is_file())
        self.assertEqual(self._run("--check").returncode, 0)

        # Stale edit -> --check exits 1
        idx.write_text(idx.read_text(encoding="utf-8") + "\n# extra\n", encoding="utf-8")
        self.assertEqual(self._run("--check").returncode, 1)

        # Hand-written file without marker -> --write refuses with exit 2
        idx.write_text("# Hand-written custom index\n", encoding="utf-8")
        r_refuse = self._run("--write")
        self.assertEqual(r_refuse.returncode, 2)
        self.assertIn("Hand-written custom index", idx.read_text(encoding="utf-8"))

    def test_duplicate_sl_files_and_empty_root_fail_closed(self) -> None:
        # Both dossier.md and animation.md in same dir -> exit 1
        (self.root / "components/matte-permissions-menu/dossier.md").write_text(
            SAMPLE_SL_ANIM_POSITIVE, encoding="utf-8"
        )
        r_dup = self._run("--check")
        self.assertEqual(r_dup.returncode, 1)
        self.assertIn("Duplicate SL", r_dup.stderr)

        # Empty root must not silently overwrite an existing output
        empty_root = Path(self.tmp.name) / "empty_web"
        empty_root.mkdir()
        target = Path(self.tmp.name) / "keep.md"
        target.write_text(
            "<!-- GENERATED BY ui-craft/scripts/build-design-index.py — DO NOT EDIT MANUALLY -->\nkeep\n",
            encoding="utf-8",
        )
        r_empty = subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--root", str(empty_root), "--output", str(target), "--write"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(r_empty.returncode, 1)
        self.assertIn("keep", target.read_text(encoding="utf-8"))

    def test_partial_loss_and_single_family_loss_fail_closed(self) -> None:
        # Initial write succeeds
        self.assertEqual(self._run("--write").returncode, 0)
        idx = self.root / "INDEX.md"
        original = idx.read_text(encoding="utf-8")

        # Removing ONE single dossier must fail closed on --write without --allow-removals
        (self.root / "components/glass-simple-card/dossier.md").unlink()
        r_shrink = self._run("--write")
        self.assertEqual(r_shrink.returncode, 1)
        self.assertIn("sl-glass-simple-card", r_shrink.stderr)
        self.assertEqual(idx.read_text(encoding="utf-8"), original)

        # Explicit --allow-removals permits intentional shrinkage
        r_allow = self._run("--write", "--allow-removals")
        self.assertEqual(r_allow.returncode, 0, r_allow.stderr)
        self.assertNotIn("sl-glass-simple-card", idx.read_text(encoding="utf-8"))

        # Disappearance of an entire family (all Recent entries) fails closed without --allow-removals
        for p in self.root.glob("???????/analysis.md"):
            p.unlink()
        before_fam_loss = idx.read_text(encoding="utf-8")
        r_fam = self._run("--write")
        self.assertEqual(r_fam.returncode, 1)
        self.assertIn("Recent Design", r_fam.stderr)
        self.assertEqual(idx.read_text(encoding="utf-8"), before_fam_loss)


if __name__ == "__main__":
    unittest.main()
