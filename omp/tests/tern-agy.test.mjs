import assert from 'node:assert/strict';
import { test } from 'node:test';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { appendFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { openPeer, peerCommand } from '../extensions/agy/index.js';
import { contextData, pair, reserve, safeHistory } from '../skills/tern-agy/scripts/api.mjs';
import { afterFlush, hash, journalWindow, verifiedTurn } from '../skills/tern-agy/scripts/turn.mjs';
import { binding, decodeState, finalReply, launchInfo, locate, marker, nextTurn, observe, planOpen, sameTab, validatePeer } from '../skills/tern-agy/scripts/peer.js';

const session = 'cccccccc-1111-2222-3333-444444444444';
const conversation = 'dddddddd-1111-2222-3333-444444444444';
const proof = marker(session);
const file = `/test/session_${session}.jsonl`;
const anchor = { pane: '32', windowKey: '2', tab: 127, pid: 82 };
const params = { pane: anchor.pane, windowKey: anchor.windowKey, proof };
const ctx = { cwd: '/test/our project', sessionManager: { getSessionId: () => session, getSessionFile: () => file } };
const idle = { status: 'CASCADE_RUN_STATUS_IDLE', not_fully_idle: 0, killed: 0 };
const target = { id: conversation, pid: 111, started: '8765' };
const brief = 'Compare these two cuts.\nWatch the first beat.';
const input = { type: 'USER_INPUT', source: 'USER_EXPLICIT', content: `<USER_REQUEST>\n${brief}\n</USER_REQUEST>\n<context/>` };
const answer = { type: 'PLANNER_RESPONSE', source: 'MODEL', model: 'gemini-4-neon-high', step_index: 152, status: 'DONE', content: 'Keep the earlier cut.' };
const log = (...events) => events.map(e => JSON.stringify(e) + '\n').join('');
function view(...panes) {
  return { sessions: [{ tabs: [{ id: 127, blocks: panes.map(id => ({ id, live: true })) }] }],
    panes: panes.map(pane => ({ pane, working: true, args: [] })) };
}
function sandbox(t) {
  const dir = mkdtempSync(join(tmpdir(), 'peer-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}
function mockEnv(t, update) {
  for (const [k,v] of Object.entries(update)) {
    const old = process.env[k];
    process.env[k] = v;
    t.after(() => { if (old === undefined) delete process.env[k]; else process.env[k] = old; });
  }
}

test('shared host: ignore the stale pane, wrong program, missing and ambiguous proofs', () => {
  const views = new Map([['', view(11)], ['2', view(31, 32)]]);
  const query = (_, op, id) => op === 'process' ? { foreground: { pid: id + 50, name: id === 31 ? 'fish' : 'omp' } } : { text: id === 11 ? 'unrelated' : proof };
  assert.deepEqual(locate(views, session, file, proof, query), anchor);
  assert.throws(() => locate(views, conversation, file, proof, query), /another OMP/);
  assert.throws(() => locate(views, session, file, marker(session), query), /No live/);
  assert.throws(() => locate(views, session, file, proof, (w, op, id) => op === 'capture' ? { text: proof } : query(w, op, id)), /Ambiguous/);
  views.get('2').panes[1].omp_session_file = file;
  assert.deepEqual(locate(views, session, file, proof, (w, op, id) => { assert.equal(op, 'process'); return query(w, op, id); }), anchor);
});

test('another tab, existing AGY and a split still starting are not fresh destinations', () => {
  const v = view(32, 33);
  v.sessions[0].tabs.push({ id: 128, blocks: [{ id: 41, live: true }] });
  assert.throws(() => sameTab(v, anchor, 41), /sibling/);
  assert.throws(() => sameTab(v, anchor, 32), /sibling/);
  assert.deepEqual(planOpen(v, anchor, () => false).spawn, { pane: '32', windowKey: '2' });
  assert.equal(planOpen(v, anchor, id => id === 33).spawn, null);
  v.panes[1].args = ['--', '/tern', 'acp', 'agy', '--effort', 'high'];
  assert.deepEqual(planOpen(v, anchor, () => false).siblings, [33]);
  v.panes[1].program = '/bin/sh';
  v.panes[1].args = ['-c', '/own/.config/worktrunk/projects/guarded-run --need 3200M --wait 60 --runtime 0 -- /usr/bin/env /opt/tern acp agy --model gemini-4-neon --effort high'];
  assert.deepEqual(launchInfo(v.panes[1], '/own'), { guarded: true, launching: true });
  assert.equal(planOpen(v, anchor, () => false).spawn, null);
  v.panes[1].hibernated = true;
  assert.throws(() => sameTab(v, anchor, 33), /hibernated/);
});

test('one public initial question is an argument to native ACP, not shell input or a keypress', () => {
  const env = { TERN_EXE: '/tern', TERN_PANE_SOCKET: '/run/fixture' };
  const [exe, args] = peerCommand({ ...params, firstPrompt: brief }, ctx.cwd, env);
  assert.deepEqual(args.slice(-9), [exe, 'acp', 'agy', '--model', 'gemini-4-neon', '--effort', 'high', '--prompt', brief]);
  assert.deepEqual(args.slice(10, 17), ['--need', '3200M', '--wait', '60', '--runtime', '0', '--']);
  for (const firstPrompt of ['   ', ' /login', '!cmd', '@file', '--help', 'bad\x1b', 'x'.repeat(32769)]) {
    assert.throws(() => peerCommand({ ...params, firstPrompt }, ctx.cwd, env), /public text/);
  }
});

test('no dispatch after changed identity, existing pane, or ambiguous post-split transport error', async t => {
  const dir = sandbox(t);
  mockEnv(t, { XDG_RUNTIME_DIR: dir, TERN_EXE: '/tern', TERN_PANE_SOCKET: '/run/fixture', TERN_PROXY_US: '1' });
  let launchCount = 0;
  let preflight = { ...params, pane: '31', spawn: true };
  const run = async (exe, args, opts) => {
    if (exe === '/usr/bin/node') {
      assert.equal(opts.env.PI_SESSION_ID, session);
      assert.equal(opts.env.PI_SESSION_FILE, file);
      return { stdout: JSON.stringify(preflight) };
    }
    ++launchCount;
    throw new Error('RPC lost after creation');
  };
  await assert.rejects(openPeer(params, ctx, undefined, run), /tab changed/);
  preflight = { ...params, spawn: null, siblings: [50] };
  assert.deepEqual((await openPeer(params, ctx, undefined, run)).details.existing, [50]);
  preflight = { ...params, spawn: { pane: '32', windowKey: '2' } };
  await assert.rejects(openPeer(params, ctx, undefined, run), /not confirmed/);
  await assert.rejects(openPeer(params, ctx, undefined, run), /reserved/);
  assert.equal(launchCount, 1);
  assert.deepEqual(JSON.parse(readFileSync(join(dir, `omp-tern-agy-${proof}.once`))), preflight.spawn);
});

test('exact TDSA pane, active resume, start stamp and process ancestry are all required', () => {
  const proto = join(homedir(), 'dev/qol/workflow/tern/app/tern/proto');
  const payload = execFileSync('/usr/bin/protoc', ['-I', proto, '--encode=tern.daemon.State', 'daemon.proto'], {
    cwd: proto, input: `panes { pane: 5 acp_session: "agy:${session}" resume { pid: 10 argv: "agy:${session}" started: 12 exited_at_ms: 99 } }
      panes { pane: 33 acp_session: "agy:${conversation}" resume { pid: 111 argv: "--resume" argv: "agy:${conversation}" started: 8765 } }` });
  const hash = execFileSync('/usr/bin/xxhsum', ['-H3', '-q', '--'], { input: payload, encoding: 'utf8' }).split('_')[1].slice(0, 16);
  const bytes = Buffer.concat([Buffer.from('TDSA'), payload, Buffer.from(hash, 'hex').reverse()]);
  const state = decodeState(bytes, proto);
  assert.equal(binding(state, 5), null);
  assert.equal(binding(state, 34), null);
  assert.deepEqual(binding(state, 33), target);
  bytes[5] ^= 1;
  assert.throws(() => decodeState(bytes, proto), /checksum/);
  const proc = id => id === 111 ? { parent: 45, started: '8765', exe: '/tern', args: ['acp', 'agy'] } : { parent: 1 };
  const info = { child: { pid: 45 } };
  assert.deepEqual(validatePeer(target, info, proc, '/tern'), ['acp', 'agy']);
  assert.throws(() => validatePeer({ ...target, started: '8764' }, info, proc, '/tern'), /changed/);
  assert.throws(() => validatePeer(target, { child: { pid: 112 } }, proc, '/tern'), /belong/);
});

test('one exact request and finished Neon High text only, never thoughts, partial output, or fallback', () => {
  const transcript = log(input, { type: 'THOUGHT', content: 'internal' }, answer);
  assert.deepEqual(finalReply(transcript, brief, idle), { phase: 'answered', model: answer.model, step: 152,
    sha256: createHash('sha256').update(answer.content).digest('hex'), answer: answer.content });
  assert.equal(finalReply(log(answer), brief, idle).phase, 'unconfirmed');
  assert.equal(finalReply(transcript.trimEnd(), brief, idle).phase, 'received');
  assert.equal(finalReply(log(input, { ...answer, tool_calls: [{}] }), brief, idle).phase, 'received');
  assert.equal(finalReply(transcript, brief, { ...idle, not_fully_idle: 1 }).phase, 'received');
  assert.throws(() => finalReply(transcript, brief + '!', idle), /Different/);
  assert.throws(() => finalReply(log(input, answer, input), brief, idle), /additional/);
  assert.throws(() => finalReply(log(input, { ...answer, model: 'another' }), brief, idle), /no fallback/);
  assert.throws(() => finalReply(log(input, { ...answer, truncated_fields: ['content'] }), brief, idle), /Incomplete/);
  assert.throws(() => finalReply(transcript, brief, { ...idle, killed: 1 }), /cancelled/);
});

test('journal cursor excludes earlier identical questions and detects torn or rewritten records', t => {
  const path = join(sandbox(t), 'turn.jsonl');
  const before = journalWindow(path);
  writeFileSync(path, log(input, answer));
  assert.equal(verifiedTurn(journalWindow(path, before), 'agy', hash(brief)).answer, answer.content);
  const cursor = journalWindow(path);
  assert.throws(() => journalWindow(path, cursor), /No complete/);
  appendFileSync(path, JSON.stringify(input));
  assert.throws(() => journalWindow(path, cursor), /No complete/);
  writeFileSync(path, 'x'.repeat(cursor.offset - 1) + '\n' + log(input, answer));
  assert.throws(() => journalWindow(path, cursor), /changed/);
  writeFileSync(path, '{}\n');
  assert.throws(() => journalWindow(path, cursor), /truncated/);
});

test('idle may precede the final journal flush or follow the complete answer', async t => {
  const path = join(sandbox(t), 'turn.jsonl');
  const receipt = { cursor: journalWindow(path), digest: hash(brief) };
  const expected = afterFlush(path, receipt, 'agy');
  writeFileSync(path, log(input) + JSON.stringify(answer));
  appendFileSync(path, '\n');
  assert.equal((await expected).answer, answer.content);
  assert.equal((await afterFlush(path, receipt, 'agy')).answer, answer.content);
});

test('different IDs cannot reserve one chat at once; a different conversation is independent', t => {
  const dir = sandbox(t);
  reserve(dir, target, 'first');
  assert.throws(() => reserve(dir, target, 'second'), /Another question/);
  reserve(dir, { ...target, id: 'another' }, 'second');
});

test('settled AGY needs terminal model text, not tool prompts, cancellation or another input', () => {
  for (const stream of [log(input), log(input, { ...answer, tool_calls: [{}] }), log(input, answer, input),
    log(input, answer, { type: 'ERROR_MESSAGE' }), log(input, { ...answer, truncated_fields: ['content'] })]) {
    assert.throws(() => verifiedTurn(stream, 'agy', hash(brief)));
  }
  assert.throws(() => verifiedTurn(log(input, answer), 'agy', hash('other')));
});

test('OMP terminal stop must follow the exact new question and all tool results', () => {
  const row = message => ({ type: 'message', message });
  const user = row({ role: 'user', content: brief });
  const call = row({ role: 'assistant', stopReason: 'toolUse', content: [{ type: 'toolCall', id: 'x' }] });
  const result = row({ role: 'toolResult', toolCallId: 'x', content: 'not-for-peer' });
  const stop = row({ role: 'assistant', model: 'astra', stopReason: 'stop',
    content: [{ type: 'thinking', thinking: 'hidden' }, { type: 'text', text: 'Done' }] });
  assert.equal(verifiedTurn(log(user, call, result, stop), 'omp', hash(brief)).answer, 'Done');
  for (const stream of [log(user, call), log(user, call, stop), log(stop), log(user, stop, user),
    log(user, row({ ...stop.message, stopReason: 'aborted' })), log(user, stop, { type: 'session' })]) {
    assert.throws(() => verifiedTurn(stream, 'omp', hash(brief)));
  }
});

test('peer identity is directional and invalidates on either chat switching under the same pid', () => {
  const a = { kind: 'omp', pane: '32', pid: 30, started: '12', id: 'first' };
  const b = { kind: 'agy', block: 33, pid: 31, started: '13', id: 'second' };
  assert.notEqual(pair(a, b), pair(b, a));
  assert.notEqual(pair(a, b), pair({ ...a, id: 'new' }, b));
  assert.notEqual(pair(a, b), pair(a, { ...b, id: 'new' }));
  assert.equal(pair(a, b), pair({ ...a, pane: undefined, block: 32 }, b));
});

test('peer history drops control blocks, credential-bearing messages and tool payloads', () => {
  const records = ['DB_SECRET=example', 'https://user:pass@example.org', 'X_TOKEN=abc',
    '<system-reminder>internal', 'Authorization: hello', 'value\\x1b[2J', 'value\x1b[2J'].map(text => ({ role: 'user', text }));
  const rows = safeHistory([...records, { role: 'developer', text: 'no' }, { role: 'assistant', text: 'OK',
    tools: [{ name: 'read', status: 'done', target: 'private' }] }], 'omp');
  assert.equal(rows.length, records.length + 1);
  assert.ok(rows.slice(0, -1).every(row => row.text === '[redacted]'));
  assert.deepEqual(rows.at(-1).tools, [{ name: 'read', status: 'done' }]);
});

test('only structured peer context is published, with evidence and no credential fields', () => {
  const data = { decisions: ['Ship'], arguments: ['test'], evidence: ['receipt'] };
  assert.deepEqual(contextData({ ...data, log: 'private' }), data);
  assert.throws(() => contextData({ ...data, evidence: [] }));
  assert.throws(() => contextData({ ...data, arguments: ['api_key = sensitive'] }));
});

test('prior rounds cannot count as a fresh receipt, even with an identical question', () => {
  const prior = log(input, answer);
  assert.equal(finalReply(nextTurn(prior, prior), brief, idle).phase, 'unconfirmed');
  const next = log(input, { ...answer, content: 'next answer' });
  assert.equal(finalReply(nextTurn(prior + next, prior), brief, idle).answer, 'next answer');
  assert.throws(() => nextTurn(next, prior), /changed/);
  assert.throws(() => nextTurn(prior, prior.trim()), /Incomplete/);
});

test('watcher distinguishes receipt from answer, and rejects replacement after receipt', async t => {
  const dir = sandbox(t);
  const agy = join(dir, 'agy'), manifest = join(dir, 'daemon.state');
  mkdirSync(agy);
  const path = join(agy, 'brain', 'transcript.jsonl');
  mkdirSync(join(agy, 'brain'));
  for (const replaced of [false, true]) {
    writeFileSync(path, log(input));
    const history = [];
    let live = { ...target, working: true };
    const turn = observe({ action: 'wait', block: 33, manifest, agy, inspect: () => live, summary: () => idle,
      trace: () => path, brief, emit: event => history.push(event.phase) });
    assert.deepEqual(history, ['bound', 'received']);
    live = { ...live, working: false, pid: replaced ? 444 : 111 };
    appendFileSync(path, log(answer));
    if (replaced) await assert.rejects(turn, /replaced/);
    else { await turn; assert.deepEqual(history, ['bound', 'received', 'answered']); }
  }
});
