#!/usr/bin/node
import { randomBytes } from 'node:crypto';
import { existsSync, lstatSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { agySummary, binding, connect, exchange, locate, marker, proc, runtimeDir, sameTab, validatePeer } from './peer.js';
import { afterFlush, hash, journalWindow } from './turn.mjs';

const ttl = 30 * 60 * 1000;
const usage = 'peer mark | list [PROOF] | read REF [1..20] | ask REF ID < question | wait REF ID | context REF [--clear | --publish < json]';
const check = (ok, reason) => { if (!ok) throw new Error(reason); };
const secret = /-----BEGIN [^\n]*PRIVATE KEY|\b(?:sk-|gh[pousr]_|glpat-|xox[baprs]-)[\w-]{10,}|\bBearer\s+\S+|(?:password|token|secret|api[_-]?key|authorization|cookie)["']?\s*[:=]\s*\S+|https?:\/\/[^\s/@]+:[^\s/@]+@|\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|\beyJ[\w-]+\.[\w-]+\.[\w-]+/i;
const unsafe = text => secret.test(text) || /[\x00-\x08\x0b-\x1f\x7f-\x9f]|\\(?:x1b|u001b)|<\/?(?:system[-_](?:reminder|notice|prompt)|developer|thinking|reasoning|USER_REQUEST|ADDITIONAL_METADATA)\b/i.test(text);
const json = path => JSON.parse(readFileSync(path, 'utf8'));
function save(path, data) {
  const tmp = `${path}.${randomBytes(8).toString('hex')}`;
  writeFileSync(tmp, JSON.stringify(data), { flag: 'wx', mode: 0o600 });
  renameSync(tmp, path);
}
function collectExpired(dir) {
  const cutoff = Date.now() - ttl;
  for (const name of readdirSync(dir)) {
    if (!/^(?:[a-f0-9]{64}\.(?:source|binding|context|turn|active)|[a-f0-9]{32}\.request(?:\.ack|\.tmp)?)$/.test(name)) continue;
    const path = join(dir, name);
    if (lstatSync(path, { throwIfNoEntry: false })?.mtimeMs < cutoff) rmSync(path, { force: true });
  }
}
function fresh(path) {
  const value = json(path);
  check(value.expires > Date.now(), 'Expired peer identity or context; refresh with peer list');
  return value;
}
function input() {
  const value = readFileSync(0, 'utf8').trim();
  check(value && Buffer.byteLength(value) <= 12000 && !unsafe(value), 'Unsafe, empty or oversized peer input');
  return value;
}
export function contextData(value) {
  const result = {};
  for (const key of ['decisions', 'arguments', 'evidence']) {
    const items = value?.[key];
    check(Array.isArray(items) && items.length <= 12 && items.every(s => typeof s === 'string' && s.trim() && s.length <= 2000 && !unsafe(s)), `Expected short public strings: ${key}`);
    result[key] = items;
  }
  check(result.decisions.length && result.evidence.length, 'Context needs a decision and evidence');
  return result;
}
// ACP puts a duration/time footer in the reply node. Tern's transcript drops
// user timestamps but keeps this UI suffix, which would corrupt JSON replies.
function transcript(messages, kind) {
  return Array.from(messages, row => row.role === 'assistant' && kind === 'agy'
    ? { ...row, text: row.text.replace(/\n·\n[\d.hms µ]+\s·\s\d{2}:\d{2} [AP]M$/, '') } : row);
}
export function safeHistory(messages, kind) {
  return transcript(messages, kind).filter(row => ['user', 'assistant'].includes(row.role)).map(row => ({
    role: row.role, text: unsafe(row.text) ? '[redacted]' : row.text.slice(0, 4000),
    truncated: Boolean(row.truncated || row.text.length > 4000), tools_truncated: Boolean(row.tools_truncated),
    tools: Array.from(row.tools ?? [], t => ({ name: t.name, status: t.status })),
  }));
}

const bindingPath = (dir, pane, pid, started) => join(dir, hash(`${pane}:${pid}:${started}`) + '.binding');
function ompJournal(path) {
  if (!path || !path.endsWith('.jsonl') || !existsSync(path)) return null;
  const roots = [join(homedir(), '.omp/agent/sessions'), join(process.env.XDG_DATA_HOME || join(homedir(), '.local/share'), 'omp/sessions')];
  return roots.some(root => resolve(path).startsWith(root + '/')) ? resolve(path) : null;
}

// A shared OMP host cannot use its inherited TERN_PANE. AGY commands instead
// descend from their Tern ACP process, which is tied to a conversation UUID.
function owner(connection, state, dir, proof) {
  const { views, query, exe } = connection;
  const { PI_SESSION_ID: sid, PI_SESSION_FILE: journal } = process.env;
  if (sid && journal && basename(journal).endsWith(`_${sid}.jsonl`) && existsSync(journal)) {
    const cache = join(dir, hash(journal) + '.source');
    const anchor = !proof && existsSync(cache) ? fresh(cache) : locate(views, sid, journal, proof, query);
    const peer = views.get(anchor.windowKey)?.panes.find(p => p.pane === Number(anchor.pane));
    const fg = query(anchor.windowKey, 'process', anchor.pane).foreground;
    check(peer && !peer.followed && !peer.hibernated && (!peer.omp_session_file || peer.omp_session_file === journal) && fg?.pid === anchor.pid, 'OMP identity changed; peer mark again');
    const started = proc(fg.pid).started;
    check(!anchor.started || anchor.started === started, 'OMP process replaced');
    if (!anchor.started) {
      const expires = Date.now() + ttl;
      save(cache, { ...anchor, started, expires });
      if (proof && !peer.omp_session_file) {
        save(bindingPath(dir, anchor.pane, fg.pid, started), { journal, proof, expires });
      }
    }
    return { ...anchor, started, kind: 'omp', id: hash(journal) };
  }
  const parents = new Set();
  for (let pid = process.ppid; pid > 1 && parents.size < 32; pid = proc(pid).parent) parents.add(pid);
  const found = [];
  for (const [windowKey, view] of views) {
    for (const tab of view.sessions.flatMap(s => s.tabs)) for (const item of tab.blocks) {
      if (!item.live || item.hibernated || item.exited != null) continue;
      const target = binding(state, item.id);
      if (!target || !parents.has(target.pid)) continue;
      validatePeer(target, query(windowKey, 'process', item.id), proc, exe);
      found.push({ ...target, windowKey, pane: String(item.id), tab: tab.id, kind: 'agy' });
    }
  }
  check(found.length === 1, 'No unique originating AGY process in Tern');
  return found[0];
}
function identify(c, state, self, block) {
  const peer = sameTab(c.views.get(self.windowKey), self, block);
  const info = c.query(self.windowKey, 'process', block);
  const target = binding(state, block);
  if (target) {
    validatePeer(target, info, proc, c.exe);
    return { ...target, block, kind: 'agy',
      journal: join(homedir(), '.gemini/antigravity-cli/brain', target.id, '.system_generated/logs/transcript_full.jsonl') };
  }
  const fg = info.foreground;
  if (!/^omp(?:-client|-runtime)?$/.test(fg?.name ?? '') || !Number.isSafeInteger(fg.pid)) return null;
  const started = proc(fg.pid).started;
  let journal = ompJournal(peer.omp_session_file);
  if (!peer.omp_session_file) {
    const file = bindingPath(runtimeDir(), block, fg.pid, started);
    if (existsSync(file)) {
      const cached = json(file);
      if (cached.expires > Date.now() && c.query(self.windowKey, 'capture', block, '--surfaces').text.includes(cached.proof)) {
        journal = ompJournal(cached.journal);
      }
    }
  }
  return { kind: 'omp', block, pid: fg.pid, started, journal, id: journal ? hash(journal) : null };
}
const identity = p => [Number(p.pane ?? p.block), p.kind, p.pid, p.started, p.id ?? null];
export const pair = (a, b) => hash(JSON.stringify([identity(a), identity(b)]));

// Client IDs prevent retries; this separate reservation excludes another
// caller with a different ID until a verified answer or the 30-minute expiry.
export function reserve(dir, target, request) {
  const path = join(dir, hash(JSON.stringify(identity(target))) + '.active');
  try {
    writeFileSync(path, request, { flag: 'wx', mode: 0o600 });
  } catch (error) {
    if (error.code === 'EEXIST') throw new Error('Another question is pending in this chat; wait for its answer');
    throw error;
  }
}
function release(dir, target, request) {
  const path = join(dir, hash(JSON.stringify(identity(target))) + '.active');
  if (existsSync(path) && readFileSync(path, 'utf8') === request) rmSync(path, { force: true });
}

export async function run([verb, arg, option, ...extra]) {
  verb = verb?.replace(/^peer\./, '');
  if (!verb || verb === '--help') return { usage };
  check(['mark', 'list', 'read', 'ask', 'wait', 'context'].includes(verb) && !extra.length, usage);
  if (verb === 'mark') return { proof: marker(process.env.PI_SESSION_ID) };
  // Do not retain a validated destination while waiting for the producer of stdin.
  const body = verb === 'ask' || (verb === 'context' && option === '--publish') ? input() : null;
  const c = connect(), state = c.readState(), dir = runtimeDir();
  if (verb === 'list') collectExpired(dir);
  const self = owner(c, state, dir, verb === 'list' ? arg : undefined);
  const view = c.views.get(self.windowKey);
  const query = (op, ...args) => c.query(self.windowKey, op, ...args);
  const ref = target => target.id ? `${target.block}-${hash(JSON.stringify([self.tab, pair(self, target)])).slice(0, 20)}` : null;
  if (verb === 'list') {
    const tab = view.sessions.flatMap(s => s.tabs).find(t => t.id === self.tab);
    const peers = [];
    for (const item of tab?.blocks ?? []) {
      if (!item.live || item.hibernated || item.exited != null || item.id === Number(self.pane)) continue;
      const target = identify(c, state, self, item.id);
      if (target) peers.push(target);
    }
    if (!peers.length) return { peers: [] };
    const { agents } = await exchange(query, self, peers[0].block, peers[0], { action: 'list' });
    return { peers: peers.filter(p => agents[p.block]).map(p => ({ ref: ref(p), block: p.block, kind: p.kind,
      bound: Boolean(p.id), state: agents[p.block].state, model: agents[p.block].model ?? null })) };
  }
  check(/^\d+-[a-f0-9]{20}$/.test(arg), usage);
  const block = Number(arg.split('-')[0]);
  const target = identify(c, state, self, block);
  check(target && ref(target) === arg, 'Stale or foreign peer reference');
  function confirm() {
    const current = connect();
    const live = identify(current, current.readState(), self, block);
    check(live && ref(live) === arg, 'Peer changed during operation');
  }
  const rpc = payload => exchange(query, self, block, target, { ...payload, kind: target.kind });
  if (verb === 'context') {
    if (option === '--clear') {
      rmSync(join(dir, pair(self, target) + '.context'), { force: true });
      return { phase: 'cleared' };
    }
    if (option === '--publish') {
      const data = contextData(JSON.parse(body));
      const expires = Date.now() + ttl;
      save(join(dir, pair(self, target) + '.context'), { data, expires });
      return { phase: 'published', expires, sha256: hash(JSON.stringify(data)) };
    }
    check(!option, usage);
    const { data, expires } = fresh(join(dir, pair(target, self) + '.context'));
    return { ...contextData(data), expires, sha256: hash(JSON.stringify(data)) };
  }
  if (verb === 'read') {
    const limit = Number(option ?? 6);
    check(Number.isInteger(limit) && limit >= 1 && limit <= 20, usage);
    const { messages } = await rpc({ action: 'read', limit });
    confirm();
    return { messages: safeHistory(messages, target.kind) };
  }
  check(/^[A-Za-z0-9_-]{8,64}$/.test(option ?? ''), 'Supply a unique request ID (8–64 letters, digits, _ or -)');
  const path = join(dir, hash(`${pair(self, target)}:${option}`) + '.turn');
  if (verb === 'ask') {
    check(!/^[!/@-]|\[peer:/i.test(body), 'Not a public question');
    const prompt = `[peer:${option}:${randomBytes(12).toString('hex')}] ${body}`;
    if (existsSync(path)) throw new Error('Already reserved; use wait, never resend');
    const digest = hash(prompt);
    reserve(dir, target, digest);
    try {
      const cursor = journalWindow(target.journal);
      writeFileSync(path, JSON.stringify({ digest, ref: arg, cursor, expires: Date.now() + ttl }), { flag: 'wx', mode: 0o600 });
    } catch (error) {
      release(dir, target, digest);
      throw error;
    }
    try { await rpc({ action: 'submit', prompt }); }
    catch (error) {
      if (error.refusal && error.refusal !== 'unconfirmed') release(dir, target, digest);
      throw error;
    }
    return { phase: 'submitted', request: option, digest };
  }
  const receipt = fresh(path);
  check(receipt.ref === arg, 'Conversation changed');
  await rpc({ action: 'wait' });
  const result = await afterFlush(target.journal, receipt, target.kind);
  if (target.kind === 'agy') {
    const summary = agySummary(target.id);
    check(summary?.status === 'CASCADE_RUN_STATUS_IDLE' && !summary.killed && summary.not_fully_idle === 0,
      'AGY has not settled; use wait, not ask');
  }
  check(!unsafe(result.answer) && Buffer.byteLength(result.answer) <= 65536, 'Unsafe or oversized peer reply');
  confirm();
  release(dir, target, receipt.digest);
  return { request: option, ...result };
}

if (import.meta.main) {
  const args = process.argv.slice(2);
  const command = basename(process.argv[1]);
  if (/^peer\.(list|read|ask|wait|context)$/.test(command)) args.unshift(command);
  try { console.log(JSON.stringify({ authority: false, ...await run(args) })); }
  catch (error) {
    const reason = error.code === 'EEXIST' ? 'Already reserved; use wait, never resend' : error instanceof SyntaxError ? 'Malformed JSON' : error.message;
    console.error(JSON.stringify({ error: reason, retry: false })); process.exitCode = 1;
  }
}
