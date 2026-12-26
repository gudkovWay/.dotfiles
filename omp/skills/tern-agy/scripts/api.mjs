#!/usr/bin/node
import { randomBytes, randomUUID } from 'node:crypto';
import { existsSync, lstatSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { createConnection } from 'node:net';
import { homedir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import {
  agySummary, ancestors, binding, connect, exchange, isLaunching, launchCommand,
  locate, marker, procIdentity, procStat, resolveOmpForeground, runtimeDir, sameTab, validatePeer,
} from './peer.js';
import { afterFlush, hash, journalWindow } from './turn.mjs';

const ttl = 30 * 60 * 1000;
const ensureLockTtl = 30 * 1000;
const ensureReconcileMs = 15000;
const ensureReuseWaitMs = 5000;
const thinkingLevels = new Set(['off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max']);
const usage = 'peer mark | list [PROOF] | ensure <astra|neon> [PROOF] [--cwd DIR] [--thinking TIER] [--new] | read REF [1..20] | ask REF ID < question | wait REF ID | context REF [--clear | --publish < json]';
const check = (ok, reason) => { if (!ok) throw new Error(reason); };
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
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
    if (!/^(?:[a-f0-9]{64}\.(?:source|binding|context|turn|active|model|ensure\.lock|ensure\.receipt)|[a-f0-9]{32}\.request(?:\.ack|\.tmp)?)$/.test(name)) continue;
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

function canonicalPath(path) {
  const abs = resolve(path);
  let cur = abs;
  const tail = [];
  while (!existsSync(cur)) {
    const parent = dirname(cur);
    if (parent === cur) return abs;
    tail.unshift(basename(cur));
    cur = parent;
  }
  const real = realpathSync(cur);
  return tail.length ? join(real, ...tail) : real;
}

export function ompJournal(path, home = homedir(), xdgData = process.env.XDG_DATA_HOME) {
  if (typeof path !== 'string' || !path.startsWith('/') || path.includes('\0') || !path.endsWith('.jsonl')) return null;
  const canonical = canonicalPath(path);
  if (!canonical.endsWith('.jsonl')) return null;
  const roots = [
    join(home, '.omp/agent/sessions'),
    join(xdgData || join(home, '.local/share'), 'omp/sessions'),
  ].map(r => canonicalPath(r));
  if (!roots.some(root => canonical.startsWith(root + '/'))) return null;
  return { journal: canonical, journalReady: existsSync(canonical) };
}

const lowerUuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export function extractSessionId(journalPath) {
  if (typeof journalPath !== 'string' || !journalPath) return null;
  const match = basename(journalPath).match(/_([A-Za-z0-9-]+)\.jsonl$/);
  return match ? match[1] : null;
}

export function extractSessionIdArg(args) {
  if (!Array.isArray(args)) return null;
  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (typeof arg !== 'string') continue;
    if (arg.startsWith('--session-id=')) {
      const val = arg.slice('--session-id='.length);
      return lowerUuid.test(val) ? val : null;
    }
    if (arg === '--session-id' && typeof args[i + 1] === 'string') {
      const val = args[i + 1];
      return lowerUuid.test(val) ? val : null;
    }
  }
  return null;
}

function readCmdlineArgs(pid) {
  try {
    return readFileSync(`/proc/${pid}/cmdline`, 'utf8').split('\0').slice(1, -1);
  } catch {
    return null;
  }
}

function queryBridgeStatus(sockPath, timeoutMs = 400) {
  return new Promise(resolvePromise => {
    let settled = false;
    let buf = '';
    const done = value => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      socket.destroy();
      resolvePromise(value);
    };
    const socket = createConnection(sockPath);
    const timer = setTimeout(() => done(null), timeoutMs);
    socket.on('error', () => done(null));
    socket.on('connect', () => {
      socket.write('{"id":"1","method":"status"}\n');
    });
    socket.on('data', chunk => {
      buf += chunk.toString('utf8');
      if (buf.length > 65536) return done(null);
      const nl = buf.indexOf('\n');
      if (nl < 0) return;
      try {
        const resp = JSON.parse(buf.slice(0, nl));
        done(resp?.ok === true && resp.result && typeof resp.result === 'object' ? resp.result : null);
      } catch {
        done(null);
      }
    });
    socket.on('end', () => done(null));
  });
}

export async function lookupOmpBridgeSessionFile(sessionId, opts = {}) {
  if (!lowerUuid.test(sessionId ?? '')) return null;
  const bridgeDir = opts.bridgeDir ?? (process.env.XDG_RUNTIME_DIR ? join(process.env.XDG_RUNTIME_DIR, 'omp-bridge') : null);
  if (!bridgeDir) return null;
  const dirStat = lstatSync(bridgeDir, { throwIfNoEntry: false });
  if (!dirStat?.isDirectory() || dirStat.uid !== process.getuid() || (dirStat.mode & 0o077)) return null;
  const home = opts.home ?? homedir();
  const xdgData = opts.xdgData ?? process.env.XDG_DATA_HOME;
  const timeoutMs = opts.timeoutMs ?? 400;
  let names;
  try { names = readdirSync(bridgeDir); } catch { return null; }
  const socks = names.filter(name => /^omp-.*\.sock$/.test(name)).map(name => join(bridgeDir, name)).filter(sockPath => {
    const st = lstatSync(sockPath, { throwIfNoEntry: false });
    return Boolean(st?.isSocket() && st.uid === process.getuid());
  });
  if (!socks.length) return null;
  const results = await Promise.all(socks.map(sockPath => queryBridgeStatus(sockPath, timeoutMs)));
  const matched = new Map();
  for (const res of results) {
    if (res?.sessionId !== sessionId || typeof res.sessionFile !== 'string') continue;
    const info = ompJournal(res.sessionFile, home, xdgData);
    if (info) matched.set(info.journal, info);
  }
  return matched.size === 1 ? [...matched.values()][0] : null;
}

function parseOmpConfig(text) {
  let defaultRole = null;
  let defaultThinking = null;
  let inModelRoles = false;
  for (const raw of text.split('\n')) {
    const line = raw.replace(/\s+#.*$/, '');
    if (!line.trim()) continue;
    if (!/^\s/.test(line)) {
      inModelRoles = /^modelRoles\s*:/.test(line);
      const thinkMatch = line.match(/^defaultThinkingLevel\s*:\s*['"]?([a-z]+)['"]?\s*$/);
      if (thinkMatch) defaultThinking = thinkMatch[1];
      continue;
    }
    if (inModelRoles) {
      const defMatch = line.match(/^\s+default\s*:\s*['"]?([^'"]+)['"]?\s*$/);
      if (defMatch) defaultRole = defMatch[1].trim();
    }
  }
  return { defaultRole, defaultThinking };
}

export function resolveEnsureProfile(profile, opts = {}) {
  const target = typeof profile === 'string' ? profile.toLowerCase() : '';
  check(target === 'astra' || target === 'neon', 'Target must be astra or neon');
  const home = opts.home ?? homedir();
  const cwd = opts.cwd ? resolve(opts.cwd) : home;
  const selectorsPath = opts.selectorsPath ?? join(process.env.XDG_CONFIG_HOME || join(home, '.config'), 'agents/model-selectors.json');
  const ompConfigPath = opts.ompConfigPath ?? join(home, '.omp/agent/config.yml');
  let selectors = null;
  if (existsSync(selectorsPath)) {
    selectors = json(selectorsPath);
  }
  if (target === 'neon') {
    if (opts.thinking !== undefined) check(opts.thinking === 'high', 'Neon effort is pinned to high');
    const configured = selectors?.clients?.agy?.models?.neon?.selector;
    const model = configured ?? 'gemini-4-neon';
    check(model === 'gemini-4-neon', 'Model selector registry does not map neon to gemini-4-neon');
    return {
      profile: 'neon',
      kind: 'agy',
      model,
      expectedModel: 'gemini-4-neon-high',
      effort: 'high',
      allowHome: false,
    };
  }
  const astraEntry = selectors?.clients?.omp?.models?.astra;
  const selector = astraEntry?.selector ?? 'openai-codex/gpt-6.3-astra';
  check(/^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/.test(selector) && selector.includes('gpt-6.3-astra'),
    'Model selector registry does not map astra to gpt-6.3-astra');
  let configThinking = null;
  if (existsSync(ompConfigPath)) {
    const parsed = parseOmpConfig(readFileSync(ompConfigPath, 'utf8'));
    if (parsed.defaultRole && parsed.defaultRole.includes('gpt-6.3-astra')) {
      const colon = parsed.defaultRole.lastIndexOf(':');
      if (colon > 0) {
        const tier = parsed.defaultRole.slice(colon + 1).trim();
        if (thinkingLevels.has(tier)) configThinking = tier;
      }
    }
    if (!configThinking && parsed.defaultThinking && thinkingLevels.has(parsed.defaultThinking)) {
      configThinking = parsed.defaultThinking;
    }
  }
  const selectorThinking = thinkingLevels.has(astraEntry?.default_thinking) ? astraEntry.default_thinking : null;
  const thinking = opts.thinking ?? configThinking ?? selectorThinking ?? 'medium';
  check(thinkingLevels.has(thinking), `Invalid thinking level: ${thinking}`);
  return {
    profile: 'astra',
    kind: 'omp',
    model: selector,
    expectedModel: selector,
    thinking,
    allowHome: resolve(cwd) === resolve(home),
  };
}

export function parseEnsureArgs(args) {
  check(Array.isArray(args) && args.length >= 1, usage);
  const profile = args[0]?.toLowerCase();
  check(profile === 'astra' || profile === 'neon', usage);
  let proof, cwd, thinking, forceNew = false;
  for (let i = 1; i < args.length; i++) {
    const tok = args[i];
    if (tok === '--new') {
      forceNew = true;
    } else if (tok === '--cwd') {
      check(i + 1 < args.length, 'Missing value for --cwd');
      cwd = args[++i];
    } else if (tok.startsWith('--cwd=')) {
      cwd = tok.slice('--cwd='.length);
    } else if (tok === '--thinking') {
      check(i + 1 < args.length, 'Missing value for --thinking');
      thinking = args[++i];
    } else if (tok.startsWith('--thinking=')) {
      thinking = tok.slice('--thinking='.length);
    } else if (!tok.startsWith('-') && !proof && /^ompa-[0-9a-f]{20}-[0-9a-f]{16}$/.test(tok)) {
      proof = tok;
    } else {
      throw new Error(usage);
    }
  }
  if (cwd !== undefined) {
    check(typeof cwd === 'string' && cwd.startsWith('/') && !/[\x00-\x1f\x7f]/.test(cwd), 'Expected an absolute --cwd directory');
  }
  return { profile, proof, cwd, thinking, forceNew };
}

export function acquireEnsureReservation(dir, key, opts = {}) {
  const lockPath = join(dir, `${key}.ensure.lock`);
  const now = opts.now ?? Date.now();
  const lockTtl = opts.ttl ?? ensureLockTtl;
  const pid = opts.pid ?? process.pid;
  const statFor = opts.statFor ?? procStat;
  const started = opts.started ?? statFor(pid).started;
  const token = randomBytes(12).toString('hex');
  const record = JSON.stringify({ token, pid, started, created: now, expires: now + lockTtl });
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      writeFileSync(lockPath, record, { flag: 'wx', mode: 0o600 });
      return { path: lockPath, token };
    } catch (error) {
      if (error.code !== 'EEXIST') throw error;
      let existing;
      try { existing = json(lockPath); }
      catch (readErr) {
        if (readErr.code === 'ENOENT') continue;
        rmSync(lockPath, { force: true });
        continue;
      }
      let holderAlive = false;
      if (existing?.expires > now && Number.isSafeInteger(existing.pid) && existing.pid > 1) {
        try { holderAlive = statFor(existing.pid).started === existing.started; }
        catch { holderAlive = false; }
      }
      if (!holderAlive) {
        rmSync(lockPath, { force: true });
        continue;
      }
      const busy = new Error('Another ensure is already in progress for this tab');
      busy.code = 'EEXIST';
      throw busy;
    }
  }
  const busy = new Error('Another ensure is already in progress for this tab');
  busy.code = 'EEXIST';
  throw busy;
}

export function releaseEnsureReservation(dir, key, token) {
  const lockPath = join(dir, `${key}.ensure.lock`);
  try {
    const existing = json(lockPath);
    if (existing?.token === token) rmSync(lockPath, { force: true });
  } catch { /* already removed */ }
}

export function planEnsure(candidates, forceNew = false) {
  if (forceNew || candidates.length === 0) return 'spawn';
  if (candidates.length === 1) return 'reuse';
  return 'ambiguous';
}

const bindingPath = (dir, pane, pid, started) => join(dir, hash(`${pane}:${pid}:${started}`) + '.binding');
const blockModelPath = (dir, daemonKey, block) => join(dir, hash(`block:${daemonKey}:${block}`) + '.model');

function readSavedModel(dir, daemonKey, block) {
  const path = blockModelPath(dir, daemonKey, block);
  if (!existsSync(path)) return null;
  try {
    const entry = fresh(path);
    return typeof entry.expectedModel === 'string' ? entry.expectedModel : null;
  } catch { return null; }
}

function modelFromCommand(peer) {
  const cmd = launchCommand(peer);
  const match = cmd.match(/(?:^|\s)--model(?:=|\s+)([A-Za-z0-9._-]+\/[A-Za-z0-9._-]+|[A-Za-z0-9._-]+)(?=\s|$)/);
  return match ? match[1] : null;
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
    const resolved = resolveOmpForeground(fg, peer);
    check(peer && !peer.followed && !peer.hibernated && (!peer.omp_session_file || peer.omp_session_file === journal) && resolved?.pid === anchor.pid, 'OMP identity changed; peer mark again');
    const started = resolved.started;
    check(!anchor.started || anchor.started === started, 'OMP process replaced');
    if (!anchor.started) {
      const expires = Date.now() + ttl;
      save(cache, { ...anchor, started, expires });
      if (proof && !peer.omp_session_file) {
        save(bindingPath(dir, anchor.pane, resolved.pid, started), { journal, proof, expires });
      }
    }
    return { ...anchor, started, kind: 'omp', id: hash(journal) };
  }
  const parents = ancestors(process.ppid, procStat);
  const found = [];
  for (const [windowKey, view] of views) {
    for (const tab of view.sessions.flatMap(s => s.tabs)) for (const item of tab.blocks) {
      if (!item.live || item.hibernated || item.exited != null) continue;
      const target = binding(state, item.id);
      if (!target || !parents.has(target.pid)) continue;
      validatePeer(target, query(windowKey, 'process', item.id), procIdentity, exe, procStat);
      found.push({ ...target, windowKey, pane: String(item.id), tab: tab.id, kind: 'agy' });
    }
  }
  check(found.length === 1, 'No unique originating AGY process in Tern');
  return found[0];
}

async function identify(c, state, self, block, dir = runtimeDir()) {
  const peer = sameTab(c.views.get(self.windowKey), self, block);
  const info = c.query(self.windowKey, 'process', block);
  const target = binding(state, block);
  if (target) {
    const argv = validatePeer(target, info, procIdentity, c.exe, procStat);
    const pinned = ['acp', 'agy', '--model', 'gemini-4-neon', '--effort', 'high'].every((v, i) => argv[i] === v)
      && (argv.length === 6 || (argv.length === 8 && argv[6] === '--prompt'));
    const journal = join(homedir(), '.gemini/antigravity-cli/brain', target.id, '.system_generated/logs/transcript_full.jsonl');
    const expectedModel = pinned ? 'gemini-4-neon-high' : readSavedModel(dir, c.manifest, block);
    return { ...target, block, kind: 'agy', pinned, expectedModel, journal, journalReady: existsSync(journal) };
  }
  const omp = resolveOmpForeground(info.foreground, peer);
  if (!omp) return null;
  let journalInfo = ompJournal(peer.omp_session_file);
  if (!journalInfo && !peer.omp_session_file) {
    const file = bindingPath(dir, block, omp.pid, omp.started);
    if (existsSync(file)) {
      const cached = json(file);
      if (cached.expires > Date.now() && c.query(self.windowKey, 'capture', block, '--surfaces').text.includes(cached.proof)) {
        journalInfo = ompJournal(cached.journal);
      }
    }
  }
  const sessionIdArg = extractSessionIdArg(readCmdlineArgs(omp.pid));
  if (!journalInfo && sessionIdArg) {
    journalInfo = await lookupOmpBridgeSessionFile(sessionIdArg);
  }
  const journal = journalInfo?.journal ?? null;
  const journalReady = Boolean(journalInfo?.journalReady);
  const expectedModel = readSavedModel(dir, c.manifest, block) ?? modelFromCommand(peer);
  return {
    kind: 'omp',
    block,
    pid: omp.pid,
    started: omp.started,
    sessionIdArg,
    journal,
    journalReady,
    expectedModel,
    id: journal ? hash(journal) : null,
  };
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

async function collectEnsureCandidates(c, state, self, targetKind, dir, receiptBlock) {
  const view = c.views.get(self.windowKey);
  const tab = view?.sessions.flatMap(s => s.tabs).find(t => t.id === self.tab);
  const candidates = [];
  const seenBlocks = new Set();
  for (const item of tab?.blocks ?? []) {
    if (!item.live || item.hibernated || item.exited != null || item.id === Number(self.pane)) continue;
    const paneInfo = view.panes.find(p => p.pane === item.id);
    if (!paneInfo || paneInfo.hibernated || paneInfo.followed || paneInfo.exited != null) continue;
    let found = null;
    try { found = await identify(c, state, self, item.id, dir); } catch { found = null; }
    if (found && found.kind === targetKind) {
      candidates.push(found);
      seenBlocks.add(item.id);
      continue;
    }
    const ompMeta = targetKind === 'omp' ? ompJournal(paneInfo.omp_session_file) : null;
    const ompAgent = targetKind === 'omp' && paneInfo.agent_kind === 'omp';
    if (ompMeta || ompAgent || isLaunching(paneInfo, targetKind, homedir()) || item.id === receiptBlock) {
      candidates.push({
        kind: targetKind,
        block: item.id,
        starting: !ompMeta && !ompAgent,
        busy: Boolean(ompMeta || ompAgent),
        journal: ompMeta?.journal ?? null,
        journalReady: Boolean(ompMeta?.journalReady),
        id: null,
      });
      seenBlocks.add(item.id);
    }
  }
  return candidates;
}

async function queryAgents(query, self) {
  try {
    const { agents } = await exchange(query, self, null, null, { action: 'list' });
    return agents ?? {};
  } catch {
    return {};
  }
}

function peerPhase(peer, agent) {
  if (!peer?.id) return 'starting';
  if (agent?.state === 'idle' && agent?.sendable === true) return 'ready';
  if (agent?.state === 'working') return 'busy';
  if (!agent) return 'starting';
  return 'busy';
}

export async function run(args) {
  let [verb, arg, option, ...extra] = args;
  verb = verb?.replace(/^peer\./, '');
  if (!verb || verb === '--help') return { usage };
  check(['mark', 'list', 'ensure', 'read', 'ask', 'wait', 'context'].includes(verb), usage);
  if (verb === 'mark') {
    check(args.length === 1, usage);
    return { proof: marker(process.env.PI_SESSION_ID) };
  }
  if (verb !== 'ensure') check(!extra.length, usage);
  const ensureOpts = verb === 'ensure' ? parseEnsureArgs(args.slice(1)) : null;
  // Do not retain a validated destination while waiting for the producer of stdin.
  const body = verb === 'ask' || (verb === 'context' && option === '--publish') ? input() : null;
  const c = connect(), state = c.readState(), dir = runtimeDir();
  if (verb === 'list' || verb === 'ensure') collectExpired(dir);
  const self = owner(c, state, dir, verb === 'list' ? arg : verb === 'ensure' ? ensureOpts.proof : undefined);
  const view = c.views.get(self.windowKey);
  const query = (op, ...qargs) => c.query(self.windowKey, op, ...qargs);
  const ref = target => target?.id ? `${target.block}-${hash(JSON.stringify([self.tab, pair(self, target)])).slice(0, 20)}` : null;

  if (verb === 'list') {
    const tab = view.sessions.flatMap(s => s.tabs).find(t => t.id === self.tab);
    const peers = [];
    for (const item of tab?.blocks ?? []) {
      if (!item.live || item.hibernated || item.exited != null || item.id === Number(self.pane)) continue;
      const target = await identify(c, state, self, item.id, dir);
      if (target) peers.push(target);
    }
    if (!peers.length) return { peers: [] };
    const { agents } = await exchange(query, self, peers[0].block, peers[0], { action: 'list' });
    return {
      peers: peers.filter(p => agents[p.block]).map(p => ({
        ref: ref(p),
        block: p.block,
        kind: p.kind,
        bound: Boolean(p.id),
        journalReady: Boolean(p.journalReady),
        sendable: Boolean(agents[p.block].sendable),
        state: agents[p.block].state,
        model: agents[p.block].model ?? null,
      })),
    };
  }

  if (verb === 'ensure') {
    const anchorPane = view.panes.find(p => p.pane === Number(self.pane));
    const cwd = ensureOpts.cwd ?? (anchorPane?.cwd?.startsWith('/') ? anchorPane.cwd : process.cwd());
    check(cwd.startsWith('/') && existsSync(cwd) && statSync(cwd).isDirectory(), `Invalid cwd: ${cwd}`);
    const spec = resolveEnsureProfile(ensureOpts.profile, { cwd, thinking: ensureOpts.thinking });
    const ensureKey = hash(JSON.stringify(['ensure', c.manifest, self.windowKey, self.tab, spec.kind]));
    const receiptPath = join(dir, `${ensureKey}.ensure.receipt`);

    let reservation = null;
    const lockDeadline = Date.now() + 2500;
    while (!reservation) {
      try {
        reservation = acquireEnsureReservation(dir, ensureKey);
      } catch (error) {
        if (error.code !== 'EEXIST') throw error;
        if (Date.now() >= lockDeadline) {
          return { phase: 'starting', created: false, kind: spec.kind, reason: 'ensure-in-progress' };
        }
        await sleep(150);
      }
    }

    try {
      let receiptBlock = null;
      if (existsSync(receiptPath)) {
        try {
          const saved = fresh(receiptPath);
          if (Number.isSafeInteger(saved.block) && saved.block > 0) receiptBlock = saved.block;
        } catch {
          rmSync(receiptPath, { force: true });
        }
      }
      const curConn = connect();
      const curState = curConn.readState();
      const candidates = await collectEnsureCandidates(curConn, curState, self, spec.kind, dir, receiptBlock);
      const decision = planEnsure(candidates, ensureOpts.forceNew);

      if (decision === 'ambiguous') {
        const agents = await queryAgents(query, self);
        return {
          phase: 'ambiguous',
          created: false,
          kind: spec.kind,
          candidates: candidates.map(p => ({
            ref: ref(p),
            block: p.block,
            kind: p.kind,
            bound: Boolean(p.id),
            journalReady: Boolean(p.journalReady),
            sendable: Boolean(agents[p.block]?.sendable),
            state: agents[p.block]?.state ?? (p.starting ? 'starting' : null),
            model: agents[p.block]?.model ?? null,
          })),
        };
      }

      if (decision === 'reuse') {
        const existing = candidates[0];
        let live = existing;
        let agents = await queryAgents(query, self);
        let agent = agents[existing.block];
        const canBindShortly = Boolean(live.starting || !agent || (!live.id && (spec.kind === 'agy' || live.sessionIdArg)));
        if (!live.id && canBindShortly) {
          const deadline = Date.now() + ensureReuseWaitMs;
          while (Date.now() < deadline) {
            await sleep(250);
            const nextConn = connect();
            const nextState = nextConn.readState();
            let refreshed = null;
            try { refreshed = await identify(nextConn, nextState, self, existing.block, dir); } catch { refreshed = null; }
            agents = await queryAgents(query, self);
            agent = agents[existing.block];
            if (refreshed && refreshed.kind === spec.kind) {
              live = refreshed;
              if (live.id && agent?.state === 'idle' && agent?.sendable) break;
            }
          }
        }
        const phase = peerPhase(live, agent);
        return {
          phase,
          created: false,
          ref: ref(live),
          block: live.block,
          kind: spec.kind,
          bound: Boolean(live.id),
          journalReady: Boolean(live.journalReady),
          sendable: Boolean(agent?.sendable),
          model: agent?.model ?? null,
        };
      }

      const sessionId = spec.kind === 'omp' ? randomUUID() : undefined;
      const splitResult = await exchange(query, self, null, null, {
        action: 'ensure_split',
        targetKind: spec.kind,
        cwd,
        model: spec.model,
        thinking: spec.thinking,
        allowHome: spec.allowHome,
        ...(sessionId ? { sessionId } : {}),
      });
      const block = splitResult?.block;
      check(Number.isSafeInteger(block) && block > 0 && block !== Number(self.pane), 'Tern ensure_split did not return a valid block');
      const expires = Date.now() + ttl;
      save(receiptPath, { block, kind: spec.kind, expectedModel: spec.expectedModel, ...(sessionId ? { sessionId } : {}), created: Date.now(), expires });
      save(blockModelPath(dir, c.manifest, block), { expectedModel: spec.expectedModel, expires });

      let live = null;
      let agent = null;
      const deadline = Date.now() + ensureReconcileMs;
      while (Date.now() < deadline) {
        await sleep(250);
        const nextConn = connect();
        const nextView = nextConn.views.get(self.windowKey);
        const paneInfo = nextView?.panes.find(p => p.pane === block);
        if (paneInfo && paneInfo.exited != null) {
          rmSync(receiptPath, { force: true });
          throw new Error('Spawned peer exited before becoming ready');
        }
        let refreshed = null;
        try { refreshed = await identify(nextConn, nextConn.readState(), self, block, dir); } catch { refreshed = null; }
        const agents = await queryAgents(query, self);
        agent = agents[block] ?? null;
        if (refreshed && refreshed.kind === spec.kind) {
          live = refreshed;
          if (live.id && agent?.state === 'idle' && agent?.sendable === true) {
            return {
              phase: 'ready',
              created: true,
              ref: ref(live),
              block,
              kind: spec.kind,
              bound: true,
              journalReady: Boolean(live.journalReady),
              sendable: true,
              model: agent.model ?? spec.model,
              expected_model: spec.expectedModel,
            };
          }
        }
      }
      return {
        phase: 'unconfirmed',
        created: true,
        ref: ref(live),
        block,
        kind: spec.kind,
        bound: Boolean(live?.id),
        journalReady: Boolean(live?.journalReady),
        sendable: Boolean(agent?.sendable),
        model: agent?.model ?? null,
      };
    } finally {
      releaseEnsureReservation(dir, ensureKey, reservation.token);
    }
  }

  check(/^\d+-[a-f0-9]{20}$/.test(arg), usage);
  const block = Number(arg.split('-')[0]);
  const target = await identify(c, state, self, block, dir);
  check(target && ref(target) === arg, 'Stale or foreign peer reference');
  async function confirm() {
    const current = connect();
    const live = await identify(current, current.readState(), self, block, dir);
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
    await confirm();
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
      const turnReceipt = {
        digest,
        ref: arg,
        cursor,
        coldStart: target.kind === 'omp' && !target.journalReady,
        expectedSessionId: target.kind === 'omp' ? extractSessionId(target.journal) : null,
        expectedModel: target.expectedModel ?? null,
        expires: Date.now() + ttl,
      };
      writeFileSync(path, JSON.stringify(turnReceipt), { flag: 'wx', mode: 0o600 });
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
  await confirm();
  release(dir, target, receipt.digest);
  return { request: option, ...result };
}

if (import.meta.main) {
  const args = process.argv.slice(2);
  const command = basename(process.argv[1]);
  if (/^peer\.(list|ensure|read|ask|wait|context)$/.test(command)) args.unshift(command);
  try { console.log(JSON.stringify({ authority: false, ...await run(args) })); }
  catch (error) {
    const reason = error.code === 'EEXIST' ? 'Already reserved; use wait, never resend' : error instanceof SyntaxError ? 'Malformed JSON' : error.message;
    console.error(JSON.stringify({ error: reason, retry: false })); process.exitCode = 1;
  }
}
