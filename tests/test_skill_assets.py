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

    def test_retired_repo_deep_audit_skill_is_removed(self):
        self.assertFalse((ROOT / 'agents/skills/repo-deep-audit').exists())
        install_sh = (ROOT / 'install.sh').read_text(encoding='utf-8')
        self.assertIn('prune_retired_agents_skill repo-deep-audit', install_sh)
        m = re.search(r'prune_retired_agents_skill\(\)\s*\{.*?\n\}', install_sh, re.S)
        self.assertIsNotNone(m, 'missing prune_retired_agents_skill helper in install.sh')
        self.assertNotIn('rm -rf', m.group(0))
        self.assertIn('rmdir', m.group(0))

    def test_no_dangling_kisa_mention_in_context_reanchor(self):
        text = (ROOT / 'omp/hooks/context-reanchor.md').read_text(encoding='utf-8')
        self.assertNotIn('kisa', text.lower())

    def test_tern_workspace_points_to_tern_fork_canvas_skill(self):
        text = (ROOT / 'agents/skills/tern-workspace/SKILL.md').read_text(encoding='utf-8')
        self.assertIn('$HOME/dev/qol/workflow/tern/tools/tern-canvas/SKILL.md', text)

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

    def test_web_research_fieldnotes_skill_budget_triggers_and_references(self):
        skill_dir = ROOT / 'agents/skills/web-research-fieldnotes'
        skill_text = (skill_dir / 'SKILL.md').read_text(encoding='utf-8')
        lines = skill_text.splitlines()
        self.assertLessEqual(len(lines), 90, f'web-research-fieldnotes/SKILL.md exceeded 90 lines ({len(lines)})')
        self.assertTrue(skill_text.startswith('---\nname: web-research-fieldnotes\n'))
        for token in (
            'x.com',
            't.me',
            'PDF',
            'JS SPA',
            'scout fetch',
            'scout repo',
            'scout cve',
            'scout search',
            'scout contents',
            'scout research',
            'scout bundle',
            'scout budget',
            'scout doctor',
            '--profile work',
            'next_cursor',
        ):
            self.assertIn(token, skill_text, f'missing required token in SKILL.md: {token}')

        expected_refs = (
            'fetch-ladder.md',
            'exa-playbook.md',
            'deep-research.md',
            'attribution.md',
            'claim-triage.md',
            'capability-layers.md',
        )
        for ref_name in expected_refs:
            self.assertTrue((skill_dir / 'references' / ref_name).is_file(), f'missing reference: {ref_name}')
            self.assertIn(f'`references/{ref_name}`', skill_text, f'reference not indexed in SKILL.md: {ref_name}')
        for ref_path in re.findall(r'`(references/[a-z0-9-]+\.md)`', skill_text):
            self.assertTrue((skill_dir / ref_path).is_file(), f'missing reference listed in SKILL.md: {ref_path}')

    def test_web_research_fieldnotes_playbooks_and_guardrails(self):
        refs = ROOT / 'agents/skills/web-research-fieldnotes/references'

        ladder = (refs / 'fetch-ladder.md').read_text(encoding='utf-8')
        for dead in ('xcancel.com', 'nitter'):
            self.assertNotIn(dead, ladder.lower(), f'dead fallback still referenced in fetch-ladder.md: {dead}')
        for token in (
            'api.fxtwitter.com/2/thread/:id',
            'api.vxtwitter.com',
            '--verify',
            'scout repo',
            'gh api',
            'scout cve',
            'api.osv.dev',
            't.me/s/',
            'ru_direct',
            'ru-market',
            'pdftotext',
            'trafilatura',
            'guarded-run',
            '--js',
            'status: "gated"',
        ):
            self.assertIn(token, ladder, f'missing token in fetch-ladder.md: {token}')

        exa_text = (refs / 'exa-playbook.md').read_text(encoding='utf-8')
        exa_lines = exa_text.splitlines()
        self.assertTrue(65 <= len(exa_lines) <= 95, f'exa-playbook.md unexpected line count: {len(exa_lines)}')
        for token in (
            '--mode lite',
            '--mode auto',
            '--mode deep',
            'outputSchema',
            '--highlights-chars 600',
            '--subpages 8',
            '--subpage-target docs,api,changelog,pricing',
            'category: "tweet"',
            '/research/*',
            '/findSimilar',
            'extras.codeBlocks',
            'scout budget --set-cap',
        ):
            self.assertIn(token, exa_text, f'missing token in exa-playbook.md: {token}')

        deep_text = (refs / 'deep-research.md').read_text(encoding='utf-8')
        deep_lines = deep_text.splitlines()
        self.assertTrue(55 <= len(deep_lines) <= 85, f'deep-research.md unexpected line count: {len(deep_lines)}')
        for token in (
            'cache.sqlite',
            'bundles/<id>.jsonl',
            'scout bundle show',
            'next_cursor',
            '/swarm',
            'peer ask',
        ):
            self.assertIn(token, deep_text, f'missing token in deep-research.md: {token}')


if __name__ == '__main__':
    unittest.main()
