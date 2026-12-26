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

test('ui-check.mjs passes clean dark fixture and catches contrast, overflow, clipping, zero-rect, and hex violations', { timeout: 60000 }, async (t) => {
  const dir = await mkdtemp(path.join(tmpdir(), 'ui-check-test-'));
  const cleanFile = path.join(dir, 'clean.html');
  const brokenFile = path.join(dir, 'broken.html');
  await writeFile(cleanFile, CLEAN_HTML, 'utf8');
  await writeFile(brokenFile, BROKEN_HTML, 'utf8');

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
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
