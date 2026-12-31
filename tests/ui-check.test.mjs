import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);
const script = fileURLToPath(new URL('../agents/skills/ui-craft/scripts/ui-check.mjs', import.meta.url));

async function runCheck(args) {
  try {
    const { stdout, stderr } = await execFileAsync(process.execPath, [script, ...args], { timeout: 30000 });
    return { code: 0, stdout, stderr };
  } catch (err) {
    return { code: typeof err.code === 'number' ? err.code : 2, stdout: err.stdout || '', stderr: err.stderr || '' };
  }
}

const CLEAN_HTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Clean Dark Fixture</title>
  <style>
    :root {
      --surface-bg: #0f1115;
      --surface-card: #181c24;
      --text-primary: #f3f4f6;
      --accent-bg: #0369a1;
      --accent-fg: #f8fafc;
    }
    * { box-sizing: border-box; }
    body { margin: 0; padding: 16px; background: var(--surface-bg); color: var(--text-primary); font: 16px/1.5 system-ui, sans-serif; }
    main { max-width: 960px; margin: 0 auto; background: var(--surface-card); padding: 16px; border-radius: 8px; }
    button, a { display: inline-block; padding: 8px 14px; background: var(--accent-bg); color: var(--accent-fg); border: 0; border-radius: 6px; text-decoration: none; }
  </style>
</head>
<body>
  <main>
    <h1>Operational Status</h1>
    <p>All metrics remain readable across desktop and narrow viewports.</p>
    <button type="button">Inspect queue</button>
    <a href="#details">View details</a>
  </main>
</body>
</html>`;

const BROKEN_HTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Broken Dark Fixture</title>
  <style>
    body { margin: 0; background: #14171c; color: #2a2f38; font: 15px/1.4 system-ui, sans-serif; }
    .overflow-box { width: 1600px; height: 24px; background: #1f242d; }
    .clip-wrap { width: 48px; overflow: hidden; white-space: nowrap; }
    .clip-wrap button { width: 220px; padding: 6px 12px; background: #0369a1; color: #f8fafc; border: 0; }
    .zero-btn { width: 0; height: 0; padding: 0; border: 0; overflow: hidden; }
  </style>
</head>
<body>
  <p class="low-contrast">Unreadable dark gray text on dark surface</p>
  <div class="overflow-box">Wide overflowing strip</div>
  <div class="clip-wrap"><button type="button">Clipped interactive control</button></div>
  <button type="button" class="zero-btn">Ghost</button>
</body>
</html>`;

const UX_ADVISORY_HTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>UX Advisory Fixture</title>
  <style>
    :root {
      --bg: #0f1115;
      --card: #181c24;
      --fg: #f3f4f6;
      --btn: #0369a1;
    }
    * { box-sizing: border-box; }
    body { margin: 0; padding: 12px; background: var(--bg); color: var(--fg); font: 15px/1.4 system-ui, sans-serif; }
    .chip-row { display: flex; flex-direction: row; width: 220px; overflow: hidden; gap: 4px; background: var(--card); padding: 4px; }
    .chip { flex: 0 1 18px; min-width: 0; white-space: nowrap; overflow: hidden; font-size: 14px; padding: 2px 4px; background: var(--btn); color: var(--fg); }
    .inputs { display: flex; flex-direction: column; gap: 8px; margin-top: 8px; max-width: 320px; }
    input, textarea { background: var(--card); color: var(--fg); border: 1px solid #475569; padding: 6px; font: inherit; }
    .outer-scroll { height: 120px; overflow-y: auto; margin-top: 8px; padding: 8px; background: var(--card); max-width: 320px; }
    .inner-scroll { height: 60px; overflow-y: auto; padding: 4px; background: var(--bg); }
    .tall { height: 220px; }
    .icon-btn { margin-top: 8px; width: 32px; height: 32px; background: var(--btn); color: var(--fg); border: 0; display: inline-flex; align-items: center; justify-content: center; }
  </style>
</head>
<body>
  <div class="chip-row">
    <span class="chip">VeryLongChipLabelOne</span>
    <span class="chip">VeryLongChipLabelTwo</span>
    <span class="chip">VeryLongChipLabelThree</span>
  </div>
  <div class="inputs">
    <input type="text" placeholder="Primary composer" />
    <textarea placeholder="Competing inline reply"></textarea>
  </div>
  <div class="outer-scroll">
    <div class="inner-scroll"><div class="tall">Inner scrollable list content</div></div>
    <div class="tall">Outer scrollable container content</div>
  </div>
  <button type="button" class="icon-btn"><svg width="14" height="14" viewBox="0 0 14 14"><path d="M2 2L12 12" stroke="currentColor"/></svg></button>
</body>
</html>`;

test('ui-check.mjs passes clean dark fixture and catches contrast, overflow, clipping, zero-rect, and hex violations', { timeout: 60000 }, async (t) => {
  const dir = await mkdtemp(path.join(tmpdir(), 'ui-check-test-'));
  const cleanFile = path.join(dir, 'clean.html');
  const brokenFile = path.join(dir, 'broken.html');
  const uxFile = path.join(dir, 'ux.html');
  await writeFile(cleanFile, CLEAN_HTML, 'utf8');
  await writeFile(brokenFile, BROKEN_HTML, 'utf8');
  await writeFile(uxFile, UX_ADVISORY_HTML, 'utf8');

  try {
    await t.test('clean fixture passes with --check-hex across >= 2 dark viewports', async () => {
      const res = await runCheck([cleanFile, '--widths', '1280,390', '--check-hex', '--json']);
      assert.equal(res.code, 0, res.stderr + res.stdout);
      const data = JSON.parse(res.stdout);
      assert.equal(data.ok, true);
      assert.equal(data.theme, 'dark');
      assert.deepEqual(data.widths, [1280, 390]);
      assert.equal(data.violationCount, 0);
    });

    await t.test('broken fixture fails non-zero and reports every violation class', async () => {
      const res = await runCheck([brokenFile, '--widths', '1280,390', '--check-hex', '--json']);
      assert.equal(res.code, 1, res.stderr + res.stdout);
      const data = JSON.parse(res.stdout);
      assert.equal(data.ok, false);
      const rules = new Set(data.violations.map((v) => v.rule));
      assert.ok(rules.has('contrast'), `expected contrast violation: ${res.stdout}`);
      assert.ok(rules.has('horizontal-overflow'), `expected horizontal-overflow violation: ${res.stdout}`);
      assert.ok(rules.has('clipped-interactive'), `expected clipped-interactive violation: ${res.stdout}`);
      assert.ok(rules.has('zero-rect-interactive'), `expected zero-rect-interactive violation: ${res.stdout}`);
      assert.ok(rules.has('hardcoded-hex'), `expected hardcoded-hex violation: ${res.stdout}`);
    });

    await t.test('hardcoded-hex check is opt-in via --check-hex', async () => {
      const res = await runCheck([brokenFile, '--widths', '1280,390', '--json']);
      assert.equal(res.code, 1, res.stderr + res.stdout);
      const data = JSON.parse(res.stdout);
      const rules = new Set(data.violations.map((v) => v.rule));
      assert.ok(!rules.has('hardcoded-hex'), 'hardcoded-hex should not trigger without --check-hex');
      assert.ok(rules.has('contrast'));
      assert.ok(rules.has('horizontal-overflow'));
    });

    await t.test('--ux emits all 4 advisory heuristics without changing exit code', async () => {
      const off = await runCheck([uxFile, '--widths', '1280,390', '--json']);
      assert.equal(off.code, 0, off.stderr + off.stdout);
      const offData = JSON.parse(off.stdout);
      assert.equal(offData.ok, true);
      assert.equal(offData.ux_advisory, undefined);

      const on = await runCheck([uxFile, '--widths', '1280,390', '--ux', '--json']);
      assert.equal(on.code, 0, on.stderr + on.stdout);
      const onData = JSON.parse(on.stdout);
      assert.equal(onData.ok, true);
      assert.equal(onData.violationCount, 0);
      assert.ok(Array.isArray(onData.ux_advisory) && onData.ux_advisory.length > 0);
      const uxRules = new Set(onData.ux_advisory.map((a) => a.rule));
      for (const expected of ['squished-flex-child', 'competing-text-inputs', 'nested-scroll-container', 'unlabeled-icon-button']) {
        assert.ok(uxRules.has(expected), `expected ${expected} advisory: ${on.stdout}`);
      }
      for (const item of onData.ux_advisory) {
        assert.equal(typeof item.count, 'number');
        assert.equal(typeof item.viewport, 'number');
        assert.equal(typeof item.selector, 'string');
        assert.equal(typeof item.snippet, 'string');
      }
    });

    await t.test('--ux reports zero advisories on clean fixture', async () => {
      const res = await runCheck([cleanFile, '--widths', '1280,390', '--ux', '--json']);
      assert.equal(res.code, 0, res.stderr + res.stdout);
      const data = JSON.parse(res.stdout);
      assert.equal(data.ok, true);
      assert.equal(data.uxAdvisoryCount, 0);
      assert.deepEqual(data.ux_advisory, []);
    });
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
