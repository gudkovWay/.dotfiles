#!/usr/bin/env python3
"""Verify skill/rule asset hygiene and retirement invariants without network or models."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SkillAssetTests(unittest.TestCase):
    def test_retired_taste_and_frontend_flow_assets_are_removed(self):
        self.assertFalse((ROOT / 'omp/skills/design-taste-frontend').exists())
        self.assertFalse((ROOT / 'omp/rules/frontend-design-flow.md').exists())

    def test_no_dangling_kisa_mention_in_context_reanchor(self):
        text = (ROOT / 'omp/hooks/context-reanchor.md').read_text(encoding='utf-8')
        self.assertNotIn('kisa', text.lower())

    def test_tern_workspace_points_to_tern_fork_canvas_skill(self):
        text = (ROOT / 'agents/skills/tern-workspace/SKILL.md').read_text(encoding='utf-8')
        self.assertIn('/home/q/dev/qol/workflow/tern/tools/tern-canvas/SKILL.md', text)

    def test_testing_policy_carries_migrated_browser_and_logic_guards(self):
        text = (ROOT / 'omp/rules/testing-policy.md').read_text(encoding='utf-8')
        self.assertIn('help://eval/browser', text)
        self.assertIn('wt ui', text)

    def test_ui_craft_skill_budget_triggers_and_references(self):
        skill_dir = ROOT / 'agents/skills/ui-craft'
        skill_text = (skill_dir / 'SKILL.md').read_text(encoding='utf-8')
        lines = skill_text.splitlines()
        self.assertLessEqual(len(lines), 100, f'ui-craft/SKILL.md exceeded 100 lines ({len(lines)})')
        for token in ('ui-craft review', 'UX review', 'references/ux-review.md'):
            self.assertIn(token, skill_text)
        for ref_name in re.findall(r'`(references/[a-z0-9-]+\.md)`', skill_text):
            self.assertTrue((skill_dir / ref_name).is_file(), f'missing reference listed in SKILL.md: {ref_name}')
        ux_lines = (skill_dir / 'references/ux-review.md').read_text(encoding='utf-8').splitlines()
        self.assertTrue(95 <= len(ux_lines) <= 125, f'ux-review.md unexpected line count: {len(ux_lines)}')

    def test_ui_craft_has_no_retired_taste_or_keyboard_skill_refs(self):
        skill_dir = ROOT / 'agents/skills/ui-craft'
        forbidden = ('design-taste-frontend', 'frontend-design-flow', 'local-linux-keyboard-ui', 'Taste bridge', 'Taste pipeline')
        for path in sorted(skill_dir.rglob('*.md')):
            text = path.read_text(encoding='utf-8')
            for needle in forbidden:
                self.assertNotIn(needle, text, f'{path.relative_to(ROOT)} still mentions {needle}')

    def test_omp_ux_review_command_alias(self):
        cmd = ROOT / 'omp/commands/ux-review.md'
        text = cmd.read_text(encoding='utf-8')
        self.assertTrue(text.startswith('---\ndescription: '))
        self.assertIn('skill://ui-craft', text)
        self.assertIn('references/ux-review.md', text)
        self.assertLessEqual(len(text.splitlines()), 15)


if __name__ == '__main__':
    unittest.main()
