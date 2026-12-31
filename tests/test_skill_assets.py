#!/usr/bin/env python3
"""Verify skill/rule asset hygiene and retirement invariants without network or models."""
from pathlib import Path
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


if __name__ == '__main__':
    unittest.main()
