import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { promisify } from 'node:util';
import { once } from 'node:events';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, symlinkSync, watch, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { openPeer, talkPeer } from '../extensions/agy/index.js';
import { marker } from '../skills/tern-agy/scripts/peer.js';

// Run in a private, networkless mount/PID namespace. No display, no user daemon, no provider.
const run = promisify(execFile);
const exe = '/opt/tern';
const helper = '/opt/agent/skills/tern-agy/scripts/peer.js';
function appears(path) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => { watcher.close(); reject(new Error('Missing fixture output: ' + path)); }, 10000);
    function check() { if (existsSync(path)) { clearTimeout(timer); watcher.close(); resolve(); } }
    const watcher = watch(dirname(path), check);
    check();
  });
}

test('isolated Tern: ignore stale shared-host pane, create exactly one right split, verify native ACP and its journal', { skip: process.env.OMP_TEST_PEER !== 'offline' }, async t => {
  assert.equal(process.env.HOME, '/case');
  assert.ok(!process.env.TERN_PANE_SOCKET && !process.env.DISPLAY && !process.env.WAYLAND_DISPLAY);
  const display = process.env.PEER_TEST_DISPLAY;
  if (display) assert.equal(display, '/case/run/peer-offline');
  assert.equal(realpathSync('/usr/bin/agy'), '/usr/bin/agy');
  assert.equal(readFileSync('/usr/bin/agy', 'utf8'), readFileSync('/opt/agent/tests/fixtures/tern-agy/agy', 'utf8'));
  const home = mkdtempSync('/case/native-');
  const session = 'aabbccdd-1111-2222-3333-444444444444';
  mkdirSync(join(home, '.omp/agent/sessions'), { recursive: true });
  const journal = join(home, '.omp/agent/sessions', `fixture_${session}.jsonl`);
  const socket = join(home, 'daemon.sock');
  const proto = join(home, 'dev/qol/workflow/tern/app/tern/proto');
  mkdirSync(dirname(proto), { recursive: true }); symlinkSync('/opt/proto', proto);
  writeFileSync(journal, '{}\n');
  Object.assign(process.env, { HOME: home, TERN_CONFIG_DIR: join(home, 'config'), XDG_RUNTIME_DIR: home,
    TERN_EXE: exe, TERN_DAEMON_SOCKET: socket, PI_SESSION_ID: session, PI_SESSION_FILE: journal, TERN_WINDOW_KEY: '' });
  if (display) {
    mkdirSync(join(home, 'config/plugins'), { recursive: true });
    writeFileSync(join(home, 'config/plugins/omp-agy-peer.path'), '/opt/agent/skills/tern-agy/bridge\n');
  }
  const daemon = spawn(exe, ['daemon', '--socket', socket], { cwd: home, stdio: ['ignore', 'ignore', 'inherit'] });
  const exit = once(daemon, 'exit');
  t.after(async () => { if (daemon.exitCode === null && !daemon.signalCode) daemon.kill('SIGTERM'); await exit; });
  await appears(socket);
  const call = async (...argv) => JSON.parse((await run(exe, [...argv.map(String), '--json'], { cwd: home })).stdout);
  const peer = async (...args) => {
    const { stdout } = await run('/usr/bin/node', [helper, ...args.map(String)], { cwd: home, timeout: 20000 });
    return stdout.trim().split('\n').map(line => JSON.parse(line));
  };
  const proof = (await peer('mark'))[0].proof;
  const dummy = '/opt/agent/tests/fixtures/tern-agy/omp';
  // Tern constructs a fresh login environment for each pane, not the daemon's environment.
  const fixture = ['/usr/bin/env', 'OMP_TEST_PEER=offline', `HOME=${home}`, 'PATH=/usr/bin:/bin'];
  const start = async (label, ...args) => JSON.parse((await run(exe, ['new', 'session', label, '--json', '--cwd', home, '--', ...fixture, dummy, ...args])).stdout);
  const otherSession = 'bbaaccdd-1111-2222-3333-444444444444';
  const otherProof = marker(otherSession);
  const stale = await start('other', otherProof);
  const marks = [marker(session), marker(session), marker(session), marker(session)];
  const current = await start('owner', 'via-atuin', [proof, ...marks].join('\r\n'));
  Object.assign(process.env, { TERN_PANE_SOCKET: socket, TERN_PANE: String(stale.block) });
  await call('wait', current.block, '--until', 'idle=500', '--timeout', '6');
  await appears(socket + '.state');
  const owner = (await call('inspect')).panes.find(p => p.pane === current.block);
  assert.equal(owner.working, true, JSON.stringify(owner));
  const foreground = (await call('process', current.block)).foreground;
  assert.equal(foreground.name, 'atuin', JSON.stringify(foreground));
  assert.equal(owner.agent_kind, 'omp');
  assert.equal((await call('process', stale.block)).foreground.name, 'omp');
  assert.ok((await call('capture', current.block, '--surfaces')).text.includes(proof));
  const [anchor] = await peer('anchor', proof);
  assert.equal(anchor.pane, String(current.block));
  assert.equal(anchor.tab, current.tab);
  assert.equal(anchor.spawn.windowKey, '');
  const question = `Which shot leads into the first beat?
Compare “A” and “B”; don't change the song.`;
  const args = { ...anchor.spawn, proof, firstPrompt: question };
  const ctx = { cwd: home, sessionManager: { getSessionId: () => session, getSessionFile: () => journal } };
  const scopeFor = pane => async (cmd, argv, options) => {
    if (cmd !== exe) return run(cmd, argv, options);
    assert.deepEqual(argv.slice(0, 9), ['split', String(pane), 'right', '--window', '', '--json', '--cwd', home, '--']);
    assert.match(argv[9], /\/guarded-run$/);
    assert.deepEqual(argv.slice(10, 17), ['--need', '3200M', '--wait', '60', '--runtime', '0', '--']);
    // The entire daemon is already inside the finite test guard. Exercise only its native
    // ACP payload against the fixture, never a second infinite guard or a network route.
    const payload = argv.slice(argv.lastIndexOf(exe));
    assert.deepEqual(payload.slice(0, 3), [exe, 'acp', 'agy']);
    return run(cmd, [...argv.slice(0, 9), ...fixture, ...payload], options);
  };
  const scoped = scopeFor(current.block);
  const { details } = await openPeer(args, ctx, undefined, scoped);
  assert.equal(details.promptSent, 'unconfirmed');
  const block = details.block;
  const inspect = await call('inspect');
  const tabs = inspect.sessions.flatMap(s => s.tabs);
  assert.deepEqual(tabs.find(tab => tab.id === current.tab).blocks.map(b => b.id), [current.block, block]);
  assert.deepEqual(tabs.find(tab => tab.id === stale.tab).blocks.map(b => b.id), [stale.block]);
  const repeat = await openPeer(args, ctx, undefined, scoped);
  assert.deepEqual(repeat.details.existing, [block]);
  assert.equal(repeat.details.promptSent, false);
  const root = join(home, '.gemini/antigravity-cli');
  await appears(join(home, 'methods.jsonl'));
  await call('wait', block, '--until', 'idle=600', '--timeout', '8');
  const frame = await call('capture', block, '--surfaces');
  assert.match(frame.text, /Offline review:/);
  assert.ok(existsSync(join(root, 'conversation_summaries.db')));
  const [status] = await peer('status', proof, block);
  assert.equal(status.phase, 'bound'); assert.equal(status.pinned, true);
  assert.equal(status.guarded, false); // a fixture is not a production guarded launch
  const brief = join(home, 'question.txt'); writeFileSync(brief, question);
  const events = await peer('wait', proof, block, brief);
  assert.deepEqual(events.map(e => e.phase), ['bound', 'received', 'answered']);
  assert.equal(events.at(-1).answer, 'Offline review: ' + question);
  assert.equal(events.at(-1).conversation, status.conversation);
  const calls = readFileSync(join(home, 'methods.jsonl'), 'utf8').trim().split('\n').map(x => JSON.parse(x));
  assert.equal(calls.filter(c => c.method === 'session/prompt').length, 1);
  assert.equal(calls.find(c => c.method === 'session/prompt').sessionId, status.conversation);
  t.diagnostic(`native Tern ${current.block} → ${block}; ${calls.map(c => c.method).join(', ')}; peer frame + journal agree`);
  if (display) {
    const control = join(home, 'control.sock');
    const window = spawn(exe, ['--control', control], { cwd: home, stdio: ['ignore', 'ignore', 'inherit'],
      env: { ...process.env, TERN_PANE_SOCKET: undefined, TERN_PANE: undefined, WAYLAND_DISPLAY: display } });
    const closed = once(window, 'exit');
    t.after(async () => { if (window.exitCode === null && !window.signalCode) window.kill(); await closed; });
    await appears(control);
    await run(exe, ['ctl', '--control', control, 'state']);
    await call('focus', current.block);
    await call('wait', block, '--until', 'idle=800', '--timeout', '6');
    const state = JSON.parse((await run(exe, ['ctl', '--control', control, 'state'])).stdout);
    assert.ok(state.panes.some(p => p.id === block));
    assert.equal(state.focused.id, current.block);
    const request = { proof: marks[0], block: String(block), conversation: status.conversation, prompt: 'Follow up?' };
    await assert.rejects(talkPeer({ ...request, conversation: otherSession }, ctx), /Wrong conversation/);
    const second = await talkPeer(request, ctx);
    assert.equal(second.content[0].text, 'Offline review: Follow up?');
    assert.equal(second.details.conversation, status.conversation);
    await assert.rejects(talkPeer(request, ctx), /EEXIST|reserved/);
    const third = await talkPeer({ ...request, proof: marks[1], prompt: 'One more?' }, ctx);
    assert.equal(third.content[0].text, 'Offline review: One more?');
    await call('send', block, 'paste', 'keep this unsent draft');
    await call('wait', block, '--until', 'idle=500', '--timeout', '6');
    await assert.rejects(talkPeer({ ...request, proof: marks[2] }, ctx), /draft/);
    const sent = readFileSync(join(home, 'methods.jsonl'), 'utf8').trim().split('\n').map(line => JSON.parse(line));
    assert.equal(sent.filter(c => c.method === 'session/prompt').length, 3);
    t.diagnostic('Native window: two new replies, no duplicates, draft protected');
    const manual = JSON.parse((await run(exe, ['split', String(current.block), 'down', '--json',
      '--cwd', home, '--', ...fixture, `ORIGIN_BLOCK=${current.block}`, exe, 'acp', 'agy'])).stdout);
    await call('wait', manual.block, '--until', 'idle=800', '--timeout', '8');
    const [existing] = await peer('status', marks[3], manual.block);
    assert.equal(existing.pinned, false);
    assert.equal(existing.guarded, false);
    const first = await talkPeer({ proof: marks[3], block: String(manual.block),
      conversation: existing.conversation, prompt: 'Manual question?' }, ctx);
    assert.equal(first.content[0].text, 'Offline review: Manual question?');
    assert.equal(first.details.conversation, existing.conversation);
    assert.match((await call('capture', manual.block, '--surfaces')).text, /Offline review: Manual question/);
    t.diagnostic('Manual unpinned sibling: first TSP question and actual ACP receipt matched');
    const omp = JSON.parse((await run(exe, ['split', String(block), 'down', '--json',
      '--cwd', home, '--', ...fixture, dummy, 'tsp-peer'])).stdout);
    await call('wait', omp.block, '--until', 'idle=600', '--timeout', '6');
    const api = async (args, input = '') => {
      const job = run('/usr/bin/node', ['/opt/agent/skills/tern-agy/scripts/api.mjs', ...args],
        { cwd: home, timeout: 20000 });
      job.child.stdin.end(input);
      return JSON.parse((await job).stdout);
    };
    const { peers } = await api(['list', proof]);
    assert.ok(!peers.some(p => p.block === stale.block || p.block === current.block));
    assert.ok(peers.some(p => p.block === omp.block && p.kind === 'omp'), JSON.stringify(peers));
    assert.ok(!JSON.stringify(peers).includes('Manual question'));
    const { ref } = peers.find(p => p.block === manual.block);
    const history = await api(['read', ref, '2']);
    assert.equal(history.messages.at(-1).text, 'Offline review: Manual question?');
    await api(['context', ref, '--publish'], JSON.stringify({ decisions: ['Ship'], arguments: ['covered'], evidence: ['test'] }));
    await api(['ask', ref, 'test-1234'], 'Reverse direction?');
    await assert.rejects(api(['ask', ref, 'test-1234'], 'Duplicate?'), /Already reserved/);
    await assert.rejects(api(['ask', ref, 'test-9999'], 'Another?'), /Another question/);
    // Wait while the other endpoint is itself using the bridge.
    const result = await api(['wait', ref, 'test-1234']);
    assert.match(result.answer, /^\{/, result.answer);
    const reverse = JSON.parse(result.answer);
    assert.deepEqual(reverse.decisions, ['Ship']);
    assert.equal(reverse.reply.answer, 'OMP response');
    assert.equal(reverse.reply.model, 'gpt-6.3-astra');
    assert.equal(result.model, 'gemini-4-neon-high');
    assert.equal((await api(['context', ref, '--clear'])).phase, 'cleared');
    assert.equal(reverse.history.messages.at(-1).tools[0].name, 'read');
    assert.doesNotMatch(result.answer, /not-for-peer|private-path/);
    await api(['ask', ref, 'test-9999'], 'Next round?');
    const next = await api(['wait', ref, 'test-9999']);
    assert.equal(next.phase, 'answered');
    assert.match(next.answer, /Next round\?$/);
    await assert.rejects(api(['wait', ref, 'test-1234']), /additional peer question/);
    // peer ensure: reuse existing single Astra, detect ambiguous Neon (2 AGY siblings),
    // and split cold-start Astra without stealing focus + verify cold-start ask/wait!
    const reuseAstra = await api(['ensure', 'astra', proof]);
    assert.equal(reuseAstra.created, false);
    assert.equal(reuseAstra.block, omp.block);
    assert.equal(reuseAstra.phase, 'ready');
    assert.equal(reuseAstra.sendable, true);
    const ambigNeon = await api(['ensure', 'neon', proof]);
    assert.equal(ambigNeon.phase, 'ambiguous');
    assert.equal(ambigNeon.created, false);
    assert.equal(ambigNeon.candidates.length, 2);
    if (existsSync(dummy)) {
      await call('focus', current.block);
      const spawned = await api(['ensure', 'astra', proof, '--cwd', home, '--new']);
      assert.equal(spawned.created, true);
      assert.equal(spawned.phase, 'ready');
      assert.equal(spawned.bound, true);
      assert.equal(spawned.journalReady, false);
      assert.equal(spawned.sendable, true);
      assert.ok(spawned.ref);
      const postState = JSON.parse((await run(exe, ['ctl', '--control', control, 'state'])).stdout);
      assert.equal(postState.focused.id, current.block);
      await api(['ask', spawned.ref, 'cold-1234'], 'Cold start question?');
      const coldReply = await api(['wait', spawned.ref, 'cold-1234']);
      assert.equal(coldReply.phase, 'answered');
      assert.equal(coldReply.answer, 'Cold-start Astra reply');
      assert.equal(coldReply.model, 'gpt-6.3-astra');
      assert.equal(coldReply.verified_model, true);
      const ambigAstra = await api(['ensure', 'astra', proof]);
      assert.equal(ambigAstra.phase, 'ambiguous');
      assert.equal(ambigAstra.candidates.length, 2);
      // Also verify ensure_split for Neon (AGY): focus-neutral right split, zero firstPrompt, pinned high!
      await call('focus', current.block);
      const spawnedNeon = await api(['ensure', 'neon', proof, '--cwd', home, '--new']);
      assert.equal(spawnedNeon.created, true);
      assert.equal(spawnedNeon.phase, 'ready');
      assert.equal(spawnedNeon.kind, 'agy');
      assert.equal(spawnedNeon.bound, true);
      assert.equal(spawnedNeon.sendable, true);
      assert.ok(spawnedNeon.ref);
      const postNeonState = JSON.parse((await run(exe, ['ctl', '--control', control, 'state'])).stdout);
      assert.equal(postNeonState.focused.id, current.block);
      t.diagnostic('peer.ensure: reuse, ambiguous, focus-neutral cold-start Astra + Neon splits + ask/wait verified');
    }
    t.diagnostic('peer.list/read/ask/wait/context: both directions and isolated tools');
  }
  // The other OMP asks only for an empty sibling. Its session, tab and new chat must stay separate.
  const otherJournal = join(home, `fixture_${otherSession}.jsonl`);
  writeFileSync(otherJournal, '{}\n');
  Object.assign(process.env, { PI_SESSION_ID: otherSession, PI_SESSION_FILE: otherJournal, TERN_PANE: String(current.block) });
  const [other] = await peer('anchor', otherProof);
  assert.equal(other.pane, String(stale.block));
  const otherCtx = { cwd: home, sessionManager: { getSessionId: () => otherSession, getSessionFile: () => otherJournal } };
  const blank = await openPeer({ ...other.spawn, proof: otherProof }, otherCtx, undefined, scopeFor(stale.block));
  assert.equal(blank.details.promptSent, false);
  await call('wait', blank.details.block, '--until', 'idle=600', '--timeout', '8');
  const welcome = await call('capture', blank.details.block, '--surfaces');
  assert.match(welcome.text, /Antigravity/);
  assert.doesNotMatch(welcome.text, /Offline review:/);
  const [empty] = await peer('status', otherProof, blank.details.block);
  assert.equal(empty.pinned, true);
  assert.notEqual(empty.conversation, status.conversation);
  const requests = readFileSync(join(home, 'methods.jsonl'), 'utf8').trim().split('\n').map(x => JSON.parse(x));
  assert.deepEqual(requests.filter(c => c.sessionId === empty.conversation).map(c => c.method), ['initialize', 'session/new']);
  t.diagnostic(`native Tern ${stale.block} → ${blank.details.block}; Antigravity welcome, zero prompts; distinct ACP`);
});
