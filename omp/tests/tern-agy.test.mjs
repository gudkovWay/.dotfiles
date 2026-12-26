import assert from 'node:assert/strict';
import { test } from 'node:test';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { appendFileSync, chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { openPeer, peerCommand } from '../extensions/agy/index.js';
import {
  acquireEnsureReservation, contextData, extractSessionId, extractSessionIdArg, lookupOmpBridgeSessionFile, ompJournal, pair,
  parseEnsureArgs, planEnsure, releaseEnsureReservation, reserve, resolveEnsureProfile, safeHistory, settlePeerReply,
} from '../skills/tern-agy/scripts/api.mjs';
import { afterFlush, hash, journalWindow, verifiedTurn } from '../skills/tern-agy/scripts/turn.mjs';
import {
  ancestors, binding, confirmOmpAnchor, decodeState, finalReply, isLaunching, launchInfo, locate,
  marker, nextTurn, observe, planOpen, procIdentity, procStat, resolveExe, resolveOmpForeground, sameTab, validatePeer,
} from '../skills/tern-agy/scripts/peer.js';

const session = 'cccccccc-1111-2222-3333-444444444444';
const conversation = 'dddddddd-1111-2222-3333-444444444444';
const proof = marker(session);
const file = `/test/session_${session}.jsonl`;
const anchor = { pane: '32', windowKey: '2', tab: 127, pid: 82, started: '200' };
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

const ttyProcess = (comm, parent, group, tty = 58, foreground = group) =>
  ({ comm, parent, group, tty, foreground, state: 'S', started: '200' });

test('shared host: ignore the stale pane, wrong program, missing and ambiguous proofs', () => {
  const views = new Map([['', view(11)], ['2', view(31, 32)]]);
  const query = (_, op, id) => op === 'process' ? { foreground: { pid: id + 50, name: id === 31 ? 'fish' : 'omp' } } : { text: id === 11 ? 'unrelated' : proof };
  const procs = { statFor: pid => ttyProcess('omp', 4, pid) };
  assert.deepEqual(locate(views, session, file, proof, query, procs), anchor);
  assert.throws(() => locate(views, conversation, file, proof, query, procs), /another OMP/);
  assert.throws(() => locate(views, session, file, marker(session), query, procs), /No live/);
  assert.throws(() => locate(views, session, file, proof, (w, op, id) => op === 'capture' ? { text: proof } : query(w, op, id), procs), /Ambiguous/);
  views.get('2').panes[1].omp_session_file = file;
  assert.deepEqual(locate(views, session, file, proof, (w, op, id) => { assert.equal(op, 'process'); return query(w, op, id); }, procs), anchor);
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

test('settled oversized or unsafe peer reply throws and still releases .active reservation', async t => {
  const dir = sandbox(t);
  const peerTarget = { kind: 'omp', block: 33, pid: 111, started: '8765', id: session };
  const noopConfirm = async () => {};

  // Oversized settled reply (> 65536 bytes): rejects AND releases .active so next ask succeeds
  reserve(dir, peerTarget, 'digest-oversized');
  await assert.rejects(
    settlePeerReply(dir, peerTarget, { digest: 'digest-oversized' }, { answer: 'x'.repeat(65537) }, noopConfirm),
    /Unsafe or oversized peer reply/,
  );
  reserve(dir, peerTarget, 'digest-unsafe');

  // Unsafe settled reply (credential/control sequence): rejects AND releases .active
  await assert.rejects(
    settlePeerReply(dir, peerTarget, { digest: 'digest-unsafe' }, { answer: 'DB_SECRET=leaked' }, noopConfirm),
    /Unsafe or oversized peer reply/,
  );
  reserve(dir, peerTarget, 'digest-unconfirmed');

  // If confirm() fails (unconfirmed/changed peer), .active MUST NOT be released
  await assert.rejects(
    settlePeerReply(dir, peerTarget, { digest: 'digest-unconfirmed' }, { answer: 'clean' }, async () => {
      throw new Error('Peer identity changed');
    }),
    /Peer identity changed/,
  );
  assert.throws(() => reserve(dir, peerTarget, 'digest-blocked'), /Another question/);

  // Clean settled reply releases .active and returns the result
  const settled = await settlePeerReply(dir, peerTarget, { digest: 'digest-unconfirmed' }, { answer: 'Clean reply' }, noopConfirm);
  assert.equal(settled.answer, 'Clean reply');
  reserve(dir, peerTarget, 'digest-next-turn');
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

test('procStat vs procIdentity: parent ancestry ignores inaccessible ancestor exe and stops cleanly on EACCES/ENOENT', () => {
  const eacces = Object.assign(new Error('EACCES: /proc/998/exe'), { code: 'EACCES' });
  const enoent = Object.assign(new Error('ENOENT: /proc/777/stat'), { code: 'ENOENT' });
  const statMap = new Map([
    [500, { parent: 400, started: '100' }],
    [400, { parent: 998, started: '90' }],
    [998, { parent: 1, started: '1' }],
  ]);
  const statFor = pid => {
    if (!statMap.has(pid)) throw enoent;
    return statMap.get(pid);
  };
  const chain = ancestors(500, statFor);
  assert.deepEqual([...chain], [500, 400, 998]);
  // Stops cleanly if an ancestor's stat itself is unreadable (ENOENT/EACCES)
  const partial = ancestors(500, pid => {
    if (pid === 400) throw eacces;
    return statFor(pid);
  });
  assert.deepEqual([...partial], [500, 400]);

  // validatePeer calls procIdentity ONLY on target.pid, and procStat on ancestors
  const identityCalls = [];
  const procId = pid => {
    identityCalls.push(pid);
    if (pid === 111) return { parent: 998, started: '8765', exe: '/tern', args: ['acp', 'agy'] };
    throw eacces;
  };
  const ancestorStat = pid => {
    if (pid === 998) return { parent: 45, started: '10' };
    if (pid === 45) return { parent: 1, started: '5' };
    throw enoent;
  };
  assert.deepEqual(validatePeer(target, { child: { pid: 45 } }, procId, '/tern', ancestorStat), ['acp', 'agy']);
  assert.deepEqual(identityCalls, [111]);
  assert.throws(() => validatePeer(target, { child: { pid: 999 } }, procId, '/tern', () => { throw eacces; }), /belong/);

  // Real procStat on self works without reading exe
  const selfStat = procStat(process.pid);
  assert.equal(selfStat.parent, process.ppid);
  assert.match(selfStat.started, /^\d+$/);
  const selfId = procIdentity(process.pid);
  assert.equal(selfId.started, selfStat.started);
  assert.ok(selfId.exe.startsWith('/'));
});

test('cold-start OMP: ompJournal allows non-existent canonical session file and rejects escapes', t => {
  const dir = sandbox(t);
  const sessions = join(dir, '.omp/agent/sessions');
  mkdirSync(sessions, { recursive: true });
  const coldFile = join(sessions, `2026-12-26T10-00-00-000Z_${session}.jsonl`);
  assert.deepEqual(ompJournal(coldFile, dir, join(dir, '.local/share')), { journal: coldFile, journalReady: false });
  assert.equal(extractSessionId(coldFile), session);

  writeFileSync(coldFile, '{}\n');
  assert.deepEqual(ompJournal(coldFile, dir, join(dir, '.local/share')), { journal: coldFile, journalReady: true });

  // Traversal & outside paths rejected
  assert.equal(ompJournal(join(sessions, '../../escape.jsonl'), dir, join(dir, '.local/share')), null);
  assert.equal(ompJournal('/tmp/other.jsonl', dir, join(dir, '.local/share')), null);
  assert.equal(ompJournal(join(sessions, 'not-jsonl.txt'), dir, join(dir, '.local/share')), null);

  // Symlink escape rejected even before target file exists
  const outside = join(dir, 'outside');
  mkdirSync(outside, { recursive: true });
  symlinkSync(outside, join(sessions, 'link'));
  assert.equal(ompJournal(join(sessions, 'link/cold.jsonl'), dir, join(dir, '.local/share')), null);
});

test('cold-start OMP verifiedTurn: single expected session header, agent attribution only on exact peer digest, verified_model', () => {
  const peerPrompt = '[peer:cold-req1:0123456789abcdef01234567] Check cold start.';
  const peerDigest = hash(peerPrompt);
  const row = message => ({ type: 'message', message });
  const header = { type: 'session', id: session, version: 3 };
  const userAgent = row({ role: 'user', attribution: 'agent', content: [{ type: 'text', text: peerPrompt }] });
  const stopAstra = row({ role: 'assistant', model: 'gpt-6.3-astra', provider: 'openai-codex', stopReason: 'stop',
    content: [{ type: 'text', text: 'Astra cold reply' }] });
  const stopOther = row({ role: 'assistant', model: 'deepseek-flash', provider: 'deepseek', stopReason: 'stop',
    content: [{ type: 'text', text: 'Wrong model reply' }] });

  // Cold-start with matching initial session header + agent attribution + expectedModel
  const ok = verifiedTurn(log(header, userAgent, stopAstra), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 0, expectedSessionId: session, expectedModel: 'openai-codex/gpt-6.3-astra',
  });
  assert.equal(ok.answer, 'Astra cold reply');
  assert.equal(ok.model, 'gpt-6.3-astra');
  assert.equal(ok.verified_model, true);

  // Cold-start with leading metadata record (e.g. title at line 0) before session header at line 1
  const titleRec = { type: 'title', v: 1, title: 'Fresh OMP session' };
  const okWithTitle = verifiedTurn(log(titleRec, header, userAgent, stopAstra), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 0, expectedSessionId: session, expectedModel: 'openai-codex/gpt-6.3-astra',
  });
  assert.equal(okWithTitle.answer, 'Astra cold reply');
  assert.equal(okWithTitle.model, 'gpt-6.3-astra');
  assert.equal(okWithTitle.verified_model, true);

  // Leading title still enforces single session header, expectedSessionId, and no session header after messages
  assert.throws(() => verifiedTurn(log(titleRec, header, header, userAgent, stopAstra), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 0, expectedSessionId: session,
  }), /OMP session replaced/);
  assert.throws(() => verifiedTurn(log(titleRec, { type: 'session', id: conversation }, userAgent, stopAstra), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 0, expectedSessionId: session,
  }), /OMP session replaced/);
  assert.throws(() => verifiedTurn(log(titleRec, userAgent, header, stopAstra), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 0, expectedSessionId: session,
  }), /OMP session replaced/);

  // Model drift sets verified_model: false
  const drift = verifiedTurn(log(header, userAgent, stopOther), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 0, expectedSessionId: session, expectedModel: 'openai-codex/gpt-6.3-astra',
  });
  assert.equal(drift.model, 'deepseek-flash');
  assert.equal(drift.verified_model, false);

  // Mismatched session ID rejected
  assert.throws(() => verifiedTurn(log({ type: 'session', id: conversation }, userAgent, stopAstra), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 0, expectedSessionId: session,
  }), /OMP session replaced/);

  // Second session header rejected
  assert.throws(() => verifiedTurn(log(header, userAgent, stopAstra, header), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 0, expectedSessionId: session,
  }), /OMP session replaced/);

  // Session header when NOT coldStart or cursorOffset > 0 rejected
  assert.throws(() => verifiedTurn(log(header, userAgent, stopAstra), 'omp', peerDigest, {
    coldStart: false, cursorOffset: 0, expectedSessionId: session,
  }), /OMP session replaced/);
  assert.throws(() => verifiedTurn(log(header, userAgent, stopAstra), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 42, expectedSessionId: session,
  }), /OMP session replaced/);

  // Session header after message rejected even on coldStart
  assert.throws(() => verifiedTurn(log(userAgent, header, stopAstra), 'omp', peerDigest, {
    coldStart: true, cursorOffset: 0, expectedSessionId: session,
  }), /OMP session replaced/);

  // attribution: 'agent' on non-[peer:...] text is REJECTED even if digest matches
  const nonPeerUser = row({ role: 'user', attribution: 'agent', content: brief });
  assert.throws(() => verifiedTurn(log(nonPeerUser, stopAstra), 'omp', hash(brief)), /Unexpected OMP request source/);

  // attribution: 'agent' with wrong digest is REJECTED
  assert.throws(() => verifiedTurn(log(userAgent, stopAstra), 'omp', hash('something else')), /Unexpected OMP request source/);

  // attribution: 'system' is REJECTED
  const systemUser = row({ role: 'user', attribution: 'system', content: peerPrompt });
  assert.throws(() => verifiedTurn(log(systemUser, stopAstra), 'omp', peerDigest), /Unexpected OMP request source/);

  // AGY verified_model check
  const agyOk = verifiedTurn(log(input, answer), 'agy', hash(brief), { expectedModel: 'gemini-4-neon-high' });
  assert.equal(agyOk.verified_model, true);
  const agyDrift = verifiedTurn(log(input, answer), 'agy', hash(brief), { expectedModel: 'other-model' });
  assert.equal(agyDrift.verified_model, false);
});

test('peer ensure: profile resolution guarantees gpt-6.3-astra, allowHome only at home, neon pinned high', t => {
  const dir = sandbox(t);
  const selectorsPath = join(dir, 'model-selectors.json');
  const ompConfigPath = join(dir, 'config.yml');
  writeFileSync(selectorsPath, JSON.stringify({
    clients: {
      omp: { models: { astra: { selector: 'openai-codex/gpt-6.3-astra', default_thinking: 'medium' } } },
      agy: { models: { neon: { selector: 'gemini-4-neon' } } },
    },
  }));
  // Even if config.yml default is NOT Astra, astra ensure MUST still launch gpt-6.3-astra!
  writeFileSync(ompConfigPath, 'defaultThinkingLevel: high\nmodelRoles:\n  default: deepseek/deepseek-flash:low\n');
  const astraProj = resolveEnsureProfile('astra', { home: dir, cwd: join(dir, 'proj'), selectorsPath, ompConfigPath });
  assert.equal(astraProj.kind, 'omp');
  assert.equal(astraProj.model, 'openai-codex/gpt-6.3-astra');
  assert.equal(astraProj.thinking, 'high');
  assert.equal(astraProj.allowHome, false);

  const astraHome = resolveEnsureProfile('astra', { home: dir, cwd: dir, thinking: 'xhigh', selectorsPath, ompConfigPath });
  assert.equal(astraHome.thinking, 'xhigh');
  assert.equal(astraHome.allowHome, true);

  // If config.yml default IS Astra with :low, pick that tier when --thinking not given
  writeFileSync(ompConfigPath, 'defaultThinkingLevel: medium\nmodelRoles:\n  default: openai-codex/gpt-6.3-astra:low\n');
  const astraRole = resolveEnsureProfile('astra', { home: dir, cwd: join(dir, 'proj'), selectorsPath, ompConfigPath });
  assert.equal(astraRole.thinking, 'low');

  assert.throws(() => resolveEnsureProfile('astra', { home: dir, thinking: 'turbo', selectorsPath, ompConfigPath }), /Invalid thinking/);

  const neon = resolveEnsureProfile('neon', { home: dir, cwd: dir, selectorsPath, ompConfigPath });
  assert.equal(neon.kind, 'agy');
  assert.equal(neon.model, 'gemini-4-neon');
  assert.equal(neon.effort, 'high');
  assert.equal(neon.expectedModel, 'gemini-4-neon-high');
  assert.throws(() => resolveEnsureProfile('neon', { home: dir, thinking: 'low', selectorsPath, ompConfigPath }), /pinned to high/);

  // CLI argument parsing
  assert.deepEqual(parseEnsureArgs(['astra', proof, '--cwd', '/tmp', '--thinking=high', '--new']), {
    profile: 'astra', proof, cwd: '/tmp', thinking: 'high', forceNew: true,
  });
  assert.throws(() => parseEnsureArgs(['astra', '--cwd', 'relative/path']), /absolute/);
  assert.throws(() => parseEnsureArgs(['unknown']), /peer/);
});

test('peer ensure: concurrent reservation lock prevents duplicates, stale lock reclaimed, planEnsure & isLaunching', t => {
  const dir = sandbox(t);
  const key = hash('daemon:win:tab:omp');
  const statFor = pid => pid === 12345 ? { parent: 1, started: '9999' } : (() => { throw Object.assign(new Error('ENOENT'), { code: 'ENOENT' }); })();
  const lock1 = acquireEnsureReservation(dir, key, { pid: 12345, started: '9999', now: 1000, ttl: 30000, statFor });
  assert.throws(() => acquireEnsureReservation(dir, key, { pid: 12345, started: '9999', now: 2000, ttl: 30000, statFor }), /already in progress/);

  // Wrong token cannot release someone else's lock
  releaseEnsureReservation(dir, key, 'wrong-token');
  assert.throws(() => acquireEnsureReservation(dir, key, { pid: 12345, started: '9999', now: 2000, ttl: 30000, statFor }), /already in progress/);

  // Expired lock is reclaimed automatically
  const lock2 = acquireEnsureReservation(dir, key, { pid: 12345, started: '9999', now: 40000, ttl: 30000, statFor });
  assert.notEqual(lock2.token, lock1.token);

  // Dead PID lock is reclaimed automatically
  const deadStat = () => { throw Object.assign(new Error('ENOENT'), { code: 'ENOENT' }); };
  const lock3 = acquireEnsureReservation(dir, key, { pid: 22222, started: '5555', now: 41000, ttl: 30000, statFor: deadStat });
  releaseEnsureReservation(dir, key, lock3.token);

  // planEnsure decision matrix
  assert.equal(planEnsure([], false), 'spawn');
  assert.equal(planEnsure([{ block: 1 }], false), 'reuse');
  assert.equal(planEnsure([{ block: 1 }, { block: 2 }], false), 'ambiguous');
  assert.equal(planEnsure([{ block: 1 }, { block: 2 }], true), 'spawn');

  // isLaunching detects both omp/omp-client/omp-runtime and agy
  assert.equal(isLaunching({ program: '/usr/bin/fish', args: ['-l', '-c', 'omp --model=openai-codex/gpt-6.3-astra --thinking=medium'] }, 'omp'), true);
  assert.equal(isLaunching({ program: '/opt/omp-client', args: [] }, 'omp'), true);
  assert.equal(isLaunching({ program: '/opt/omp-runtime', args: [] }, 'omp'), true);
  assert.equal(isLaunching({ program: '/usr/bin/fish', args: ['-l', '-c', 'tern acp agy --model gemini-4-neon --effort high'] }, 'agy'), true);
  assert.equal(isLaunching({ program: '/usr/bin/fish', args: ['-l', '-c', 'git status'] }, 'omp'), false);
});

function processTree(stats) {
  return {
    statFor(pid) {
      if (!stats.has(pid)) throw Object.assign(new Error('gone'), { code: 'ENOENT' });
      return stats.get(pid);
    },
    childrenFor(parent) {
      return [...stats.keys()].filter(pid => stats.get(pid).parent === parent);
    },
  };
}

test('direct OMP and shell group: require an unambiguous active client, not the daemon', () => {
  const stats = new Map([
    [80, ttyProcess('fish', 2, 80)],
    [81, ttyProcess('git', 80, 80)],
    [82, ttyProcess('omp', 80, 80)],
    [83, ttyProcess('omp-runtime', 82, 83, 0, -1)],
  ]);
  const procs = processTree(stats);
  const peer = { agent_kind: 'omp' };
  const shell = { pid: 80, name: 'fish' };
  const expected = { pid: 82, started: '200' };
  assert.deepEqual(resolveOmpForeground({ pid: 82, name: 'omp' }, peer, {
    ...procs, childrenFor: () => assert.fail('direct OMP needs no child scan'),
  }), expected);
  assert.deepEqual(resolveOmpForeground(shell, peer, procs), expected);
  assert.equal(resolveOmpForeground(shell, {}, procs), null);
  assert.equal(resolveOmpForeground({ pid: 83, name: 'omp-runtime' }, peer, procs), null);
  stats.set(84, ttyProcess('omp-client', 80, 80));
  assert.equal(resolveOmpForeground(shell, peer, procs), null);
});

test('Atuin outer PTY: exact proof binds only the foreground OMP in its inner shell', () => {
  const v = view(32);
  v.panes[0].agent_kind = 'omp';
  const views = new Map([['2', v]]);
  const fg = { pid: 70, name: 'atuin' };
  const stats = new Map([
    [70, ttyProcess('atuin', 2, 70, 57)],
    [80, ttyProcess('fish', 70, 80, 58, 82)],
    [82, ttyProcess('omp', 80, 82)],
    [83, ttyProcess('omp-runtime', 82, 83, 0, -1)],
    [84, ttyProcess('omp', 99, 84)],
  ]);
  const procs = processTree(stats);
  const query = (_, op) => op === 'process' ? { foreground: fg } : { text: proof };
  const find = token => locate(views, session, file, token, query, procs);
  const confirm = () => confirmOmpAnchor(v, anchor, fg, file, procs);
  assert.deepEqual(find(proof), anchor);
  assert.equal(confirm(), v.panes[0]);
  assert.throws(() => find(marker(session)), /No live/);
  v.panes[0].omp_session_file = '/other';
  assert.throws(() => find(proof), /No live/);
  assert.throws(confirm, /detached/);
  delete v.panes[0].omp_session_file;
  stats.set(81, ttyProcess('bash', 70, 81));
  assert.throws(() => find(proof), /No live/);
  stats.delete(81);
  stats.set(85, ttyProcess('omp', 80, 82));
  assert.throws(() => find(proof), /No live/);
  stats.delete(85);
  for (const change of [{ tty: 60 }, { foreground: 86 }, { state: 'T' }, { state: 'Z' }, { comm: 'git' }, { parent: 99 }]) {
    stats.set(82, { ...ttyProcess('omp', 80, 82), ...change });
    assert.throws(() => find(proof), /No live/);
  }
  stats.set(82, ttyProcess('omp', 80, 82));
  assert.deepEqual(
    resolveOmpForeground(fg, v.panes[0], {
      ...procs,
      childrenFor: parent => [999, ...procs.childrenFor(parent)],
    }),
    { pid: 82, started: '200' },
  );
  stats.set(82, { ...ttyProcess('omp', 80, 82), started: '201' });
  assert.throws(confirm, /identity changed/);
  stats.delete(82);
  assert.throws(confirm, /identity changed/);
  assert.equal(resolveOmpForeground(fg, v.panes[0], { ...procs, childrenFor: () => [999] }), null);
});

test('extractSessionIdArg + UDS omp-bridge lookup binds cold-start OMP when omp_session_file is null', async t => {
  const sid = '01a2b1dc-da67-75bd-a41f-b0fc5968a152';
  assert.equal(extractSessionIdArg(['--session-id=' + sid, '--model=openai-codex/gpt-6.3-astra']), sid);
  assert.equal(extractSessionIdArg(['--session-id', sid]), sid);
  assert.equal(extractSessionIdArg(['--session-id=UPPER-NOT-ALLOWED']), null);
  assert.equal(extractSessionIdArg(['--model=openai-codex/gpt-6.3-astra']), null);

  const dir = sandbox(t);
  const bridgeDir = join(dir, 'omp-bridge');
  mkdirSync(bridgeDir, { mode: 0o700 });
  chmodSync(bridgeDir, 0o700);
  const sessionsDir = join(dir, '.omp/agent/sessions');
  mkdirSync(sessionsDir, { recursive: true });
  const coldFile = join(sessionsDir, `2026-12-26T10-45-00-000Z_${sid}.jsonl`);

  const startMockSock = (sockName, result) => new Promise((resolvePromise, reject) => {
    const sockPath = join(bridgeDir, sockName);
    const server = createServer(conn => {
      let buf = '';
      conn.on('data', chunk => {
        buf += chunk.toString('utf8');
        if (!buf.includes('\n')) return;
        const req = JSON.parse(buf.slice(0, buf.indexOf('\n')));
        assert.equal(req.method, 'status');
        conn.end(JSON.stringify({ id: req.id, ok: true, result }) + '\n');
      });
    });
    server.on('error', reject);
    server.listen(sockPath, () => {
      t.after(() => server.close());
      resolvePromise(sockPath);
    });
  });

  await startMockSock('omp-32989-aaaa1111.sock', { sessionId: session, sessionFile: join(sessionsDir, `other_${session}.jsonl`) });
  await startMockSock('omp-32989-bbbb2222.sock', { sessionId: sid, sessionFile: coldFile });

  const info = await lookupOmpBridgeSessionFile(sid, { bridgeDir, home: dir, xdgData: join(dir, '.local/share') });
  assert.deepEqual(info, { journal: coldFile, journalReady: false });

  // Unmatched UUID returns null
  assert.equal(await lookupOmpBridgeSessionFile(conversation, { bridgeDir, home: dir, xdgData: join(dir, '.local/share') }), null);

  // Unsafe (group-readable) bridgeDir fails closed
  chmodSync(bridgeDir, 0o755);
  assert.equal(await lookupOmpBridgeSessionFile(sid, { bridgeDir, home: dir, xdgData: join(dir, '.local/share') }), null);
});

test('window.luau ensure_split validates lowercase UUID sessionId and launches exec omp --session-id', () => {
  const luau = readFileSync(new URL('../skills/tern-agy/bridge/window.luau', import.meta.url), 'utf8');
  assert.match(luau, /function isLowerUuid\(s\)/);
  assert.match(luau, /if not isLowerUuid\(r\.sessionId\) then[\s\S]*invalid-session-id/);
  assert.match(luau, /local parts = \{ 'exec' \}/);
  assert.match(luau, /table\.insert\(parts, '--session-id=' \.\. r\.sessionId\)/);
});

test('resolveExe handles (deleted) /proc/<pid>/exe and TERN_EXE paths after live binary updates', t => {
  const dir = sandbox(t);
  const realBin = join(dir, 'tern-real');
  const linkBin = join(dir, 'tern');
  writeFileSync(realBin, '#!/bin/sh\n');
  symlinkSync(realBin, linkBin);

  // Regular path and symlink resolve directly
  assert.equal(resolveExe(realBin), realBin);
  assert.equal(resolveExe(linkBin), realBin);

  // TERN_EXE ending with " (deleted)" resolves to the live replacement binary
  assert.equal(resolveExe(`${linkBin} (deleted)`), realBin);
  assert.equal(resolveExe(`${realBin} (deleted)`), realBin);

  // Non-deleted ENOENT and unreplaced deleted binary fail closed with ENOENT
  assert.throws(() => resolveExe(join(dir, 'missing')), { code: 'ENOENT' });
  assert.throws(() => resolveExe(`${join(dir, 'missing')} (deleted)`), { code: 'ENOENT' });

  // Non-/proc symlink pointing to a " (deleted)" target does NOT call readlink
  const fakeLink = join(dir, 'fake-link');
  symlinkSync(`${realBin} (deleted)`, fakeLink);
  assert.throws(() => resolveExe(fakeLink), { code: 'ENOENT' });

  // /proc/<pid>/exe returning "<path> (deleted)" re-resolves via realpath
  const enoent = () => Object.assign(new Error('ENOENT'), { code: 'ENOENT' });
  const eacces = () => Object.assign(new Error('EACCES'), { code: 'EACCES' });
  assert.equal(
    resolveExe('/proc/4242/exe', {
      realpath: p => {
        if (p === '/proc/4242/exe') throw enoent();
        if (p === linkBin) return realBin;
        throw enoent();
      },
      readlink: p => {
        assert.equal(p, '/proc/4242/exe');
        return `${linkBin} (deleted)`;
      },
    }),
    realBin,
  );

  // /proc/<pid>/exe whose target does NOT end with " (deleted)" fails closed
  assert.throws(
    () => resolveExe('/proc/4242/exe', {
      realpath: () => { throw enoent(); },
      readlink: () => '/opt/tern',
    }),
    { code: 'ENOENT' },
  );

  // Non-ENOENT errors (e.g. EACCES) propagate without calling readlink
  assert.throws(
    () => resolveExe('/proc/4242/exe', {
      realpath: () => { throw eacces(); },
      readlink: () => { throw new Error('readlink must not run on EACCES'); },
    }),
    { code: 'EACCES' },
  );

  // Double " (deleted)" suffix only strips once and fails closed
  assert.throws(
    () => resolveExe(`${realBin} (deleted) (deleted)`),
    { code: 'ENOENT' },
  );
});
