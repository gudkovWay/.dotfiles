#!/usr/bin/node
// Companion to the OMP profile's spawn_agy. Only that tool creates a block.
import { DatabaseSync } from 'node:sqlite';
import { execFileSync } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { existsSync, lstatSync, mkdirSync, readFileSync, readdirSync, readlinkSync, realpathSync, renameSync, rmSync, watch, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';

const model = 'gemini-4-neon-high';
const uuid = '[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}';
const digest = text => createHash('sha256').update(text).digest('hex');
const report = data => console.log(JSON.stringify(data));
function requireThat(ok, why) { if (!ok) throw new Error(why); }

export function marker(session, nonce = randomBytes(10).toString('hex')) {
  requireThat(new RegExp(`^${uuid}$`).test(session) && /^[a-f0-9]{20}$/.test(nonce), 'Missing OMP identity or malformed challenge');
  return `ompa-${nonce}-${digest(`${session}:${nonce}`).slice(0, 16)}`;
}

// A shared omp-runtime can have many independent foreground omp-client processes.
// Compare a fresh marker locally; never return terminal text or use @focused.
export function locate(views, session, file, proof, query, processes) {
  if (proof) requireThat(proof === marker(session, proof.split('-')[1]), 'Challenge belongs to another OMP session');
  const matches = [];
  const hasMetadata = [...views.values()].some(view => view.panes.some(p => p.omp_session_file === file));
  for (const [windowKey, view] of views) {
    for (const p of view.panes) {
      if (p.hibernated || p.exited != null || p.followed || !Number.isSafeInteger(p.pane)) continue;
      const claimed = p.omp_session_file;
      if (hasMetadata ? claimed !== file : claimed || !proof || !p.working) continue;
      const tabs = view.sessions.flatMap(s => s.tabs).filter(t => t.blocks.some(b => b.id === p.pane && b.live));
      if (tabs.length !== 1) continue;
      const fg = query(windowKey, 'process', p.pane)?.foreground;
      const resolved = resolveOmpForeground(fg, p, processes);
      if (!resolved) continue;
      if (!claimed && !query(windowKey, 'capture', p.pane, '--surfaces').text.includes(proof)) continue;
      matches.push({ pane: String(p.pane), windowKey, tab: tabs[0].id, ...resolved });
    }
  }
  requireThat(matches.length === 1, matches.length ? 'Ambiguous OMP anchor; no action' : 'No live OMP proof; run mark and supply its value in the next anchor call');
  return matches[0];
}

export function sameTab(view, anchor, block) {
  const tab = view.sessions.flatMap(s => s.tabs).find(t => t.id === anchor.tab);
  const live = id => tab?.blocks.some(b => b.id === id && b.live && b.exited == null && !b.hibernated);
  requireThat(block !== Number(anchor.pane) && live(block) && live(Number(anchor.pane)), 'Not a live sibling of this OMP tab');
  const peer = view.panes.find(p => p.pane === block);
  requireThat(peer && !peer.hibernated && !peer.followed && peer.exited == null, 'Peer closed or hibernated');
  return peer;
}

// Tern's configured login shell usually wraps `split -- PROGRAM ARGS` in one -c argument.
// This metadata is only for duplicate suppression and launch reporting; identity uses /proc.
export function launchCommand(peer) {
  const args = peer?.args ?? [];
  const shell = args.findIndex(arg => /^-[a-z]*c$/.test(arg));
  return shell < 0 ? [peer?.program ?? '', ...args].join(' ') : args[shell + 1] ?? '';
}

export function isLaunching(peer, kind, home = homedir()) {
  const command = launchCommand(peer);
  if (kind === 'agy') return /(?:^|[\s/'"])tern\s+acp\s+(?:agy|--typed=agy)(?:\s|$)/.test(command);
  if (kind === 'omp') return /(?:^|[\s/'"])omp(?:-client|-runtime)?(?:\s|$)/.test(command);
  return false;
}

export function launchInfo(peer, home) {
  const command = launchCommand(peer);
  const guard = join(home, '.config/worktrunk/projects/guarded-run');
  const guarded = command.startsWith(`${guard} --need 3200M --wait 60 --runtime 0 -- `);
  const launching = isLaunching(peer, 'agy', home);
  return { guarded, launching };
}
// Include a split whose AGY command is still starting. Never address a peer by title.
export function planOpen(view, anchor, bound) {
  const tab = view.sessions.flatMap(s => s.tabs).find(t => t.id === anchor.tab);
  requireThat(tab?.blocks.some(b => b.id === Number(anchor.pane) && b.live), 'Anchor tab is no longer live');
  const siblings = [];
  for (const b of tab.blocks) {
    if (b.id === Number(anchor.pane) || !b.live || b.exited != null || b.hibernated) continue;
    const peer = sameTab(view, anchor, b.id);
    if (launchInfo(peer, homedir()).launching || bound(b.id)) siblings.push(b.id);
  }
  const { pane, windowKey, tab: tabId } = anchor;
  return { pane, windowKey, tab: tabId, siblings, spawn: siblings.length ? null : { pane, windowKey }, promptSent: false };
}
// Tern 1.0: TDSA = magic + State protobuf (metadata only) + little-endian XXH3.
// Decode with the installed checkout's schema. Never read pane shards or use the latest AGY DB.
export function decodeState(bytes, proto) {
  requireThat(bytes.length >= 12 && bytes.toString('ascii', 0, 4) === 'TDSA', 'Invalid or unsupported Tern state');
  const payload = bytes.subarray(4, -8);
  const sum = execFileSync('/usr/bin/xxhsum', ['-H3', '--quiet', '--'], {
    input: payload, encoding: 'utf8', stdio: 'pipe', timeout: 5000,
  }).match(/^XXH3_([a-f0-9]{16})\s/)?.[1];
  requireThat(sum && BigInt(`0x${sum}`) === bytes.readBigUInt64LE(bytes.length - 8), 'Invalid Tern state checksum');
  let decoded;
  try {
    decoded = execFileSync('/usr/bin/protoc', ['-I', proto, '--decode=tern.daemon.State', 'daemon.proto'],
      { cwd: proto, input: payload, encoding: 'utf8', maxBuffer: 16 << 20, timeout: 5000, stdio: 'pipe' });
  } catch { throw new Error('Cannot decode Tern State with the local daemon.proto'); }
  return new Map([...decoded.matchAll(/^panes \{\n  pane: (\d+)\n([\s\S]*?)^\}/gm)].map(m => [m[1], m[2]]));
}

export function binding(state, block) {
  const pane = state.get(String(block));
  if (!pane) return null;
  const id = pane.match(new RegExp(`^  acp_session: "agy:(${uuid})"$`, 'm'))?.[1];
  if (!id) return null;
  const records = [...pane.matchAll(/^  resume \{\n([\s\S]*?)^  \}/gm)]
    .map(m => m[1]).filter(r => r.includes(`    argv: "agy:${id}"\n`) && !r.includes('exited_at_ms:'));
  if (!records.length) return null;
  requireThat(records.length === 1, 'Multiple live ACP process records');
  const [record] = records;
  const pid = Number(record.match(/^    pid: (\d+)$/m)?.[1]);
  const started = record.match(/^    started: (\d+)$/m)?.[1];
  requireThat(Number.isSafeInteger(pid) && pid > 1 && started, 'No live ACP identity');
  return { id, pid, started };
}

export function procStat(pid) {
  const stat = readFileSync(`/proc/${pid}/stat`, 'utf8');
  const open = stat.indexOf('(');
  const end = stat.lastIndexOf(')');
  requireThat(open > 0 && end > open, 'Malformed /proc stat');
  const comm = stat.slice(open + 1, end);
  const fields = stat.slice(end + 2).split(' ');
  const parent = Number(fields[1]);
  const started = fields[19];
  requireThat(Number.isSafeInteger(parent) && parent >= 0 && /^\d+$/.test(started ?? ''), 'Malformed /proc stat');
  return { parent, started, comm, state: fields[0], group: Number(fields[2]), tty: Number(fields[4]), foreground: Number(fields[5]) };
}

// A multithreaded wrapper can fork on a non-leader thread. Read only its
// immediate children, not every process on the host or the shared OMP daemon.
function procChildren(pid) {
  const tasks = `/proc/${pid}/task`;
  const out = [];
  for (const tid of readdirSync(tasks)) {
    try {
      const ids = readFileSync(`${tasks}/${tid}/children`, 'utf8');
      for (const m of ids.match(/\d+/g) ?? []) out.push(Number(m));
    } catch (error) {
      if (error?.code === 'ENOENT' || error?.code === 'ESRCH') continue;
      throw error;
    }
  }
  return out;
}

const ompName = /^omp(?:-client|-runtime)?$/;
const shellName = /^(?:fish|bash|zsh|sh)$/;

export function resolveOmpForeground(fg, peer, { statFor = procStat, childrenFor = procChildren } = {}) {
  if (!Number.isSafeInteger(fg?.pid) || fg.pid <= 1) return null;
  const direct = ompName.test(fg.name);
  if (!direct && (peer?.agent_kind !== 'omp' || !(fg.name === 'atuin' || shellName.test(fg.name)))) return null;

  function uniqueChild(parent, names) {
    let found = null;
    for (const pid of childrenFor(parent)) {
      let stat;
      try { stat = statFor(pid); }
      catch (error) {
        if (error?.code === 'ENOENT' || error?.code === 'ESRCH') continue;
        throw error;
      }
      if (stat.parent !== parent || !names.test(stat.comm)) continue;
      if (found) return null;
      found = { pid, ...stat };
    }
    return found;
  }

  try {
    const root = { pid: fg.pid, ...statFor(fg.pid) };
    if (root.comm !== fg.name || !root.tty || root.group !== root.foreground || root.group <= 1) return null;
    let client = root;
    if (!direct) {
      // Atuin owns the outer PTY; its shell and the active OMP share the inner PTY.
      const shell = fg.name === 'atuin' ? uniqueChild(root.pid, shellName) : root;
      if (!shell || !shell.tty) return null;
      client = uniqueChild(shell.pid, ompName);
      if (!client || client.tty !== shell.tty || client.group !== shell.foreground ||
          client.group !== client.foreground || client.group <= 1) return null;
    }
    if (!['R', 'S', 'D'].includes(client.state)) return null;
    return { pid: client.pid, started: client.started };
  } catch (error) {
    if (['ENOENT', 'ESRCH', 'EACCES', 'EPERM'].includes(error.code)) return null;
    throw error;
  }
}

export function confirmOmpAnchor(view, anchor, foreground, journal, processes) {
  const pane = view?.panes.find(p => p.pane === Number(anchor.pane));
  const tab = view?.sessions.flatMap(s => s.tabs).find(t => t.id === anchor.tab);
  requireThat(pane && !pane.hibernated && !pane.followed && pane.exited == null &&
    (!pane.omp_session_file || pane.omp_session_file === journal) &&
    tab?.blocks.some(b => b.id === pane.pane && b.live && !b.hibernated && b.exited == null),
    'OMP session detached; peer mark again');
  const current = resolveOmpForeground(foreground, pane, processes);
  requireThat(current && current.pid === anchor.pid && current.started === anchor.started,
    'OMP identity changed; peer mark again');
  return pane;
}

export function resolveExe(path, { realpath = realpathSync, readlink = readlinkSync } = {}) {
  try {
    return realpath(path);
  } catch (error) {
    if (error?.code !== 'ENOENT') throw error;
    const raw = path.startsWith('/proc/') ? readlink(path) : path;
    if (!raw.endsWith(' (deleted)')) throw error;
    return realpath(raw.slice(0, -' (deleted)'.length));
  }
}

export function procIdentity(pid) {
  const { parent, started } = procStat(pid);
  const root = `/proc/${pid}`;
  return {
    parent,
    started,
    exe: resolveExe(`${root}/exe`),
    args: readFileSync(`${root}/cmdline`, 'utf8').split('\0').slice(1, -1),
  };
}

export const proc = procIdentity;

export function ancestors(startPid, statFor = procStat, limit = 32) {
  const parents = new Set();
  let pid = startPid;
  while (Number.isSafeInteger(pid) && pid > 1 && parents.size < limit && !parents.has(pid)) {
    parents.add(pid);
    let next;
    try { next = statFor(pid).parent; }
    catch (error) {
      if (error?.code === 'ENOENT' || error?.code === 'EACCES' || error?.code === 'ESRCH') break;
      throw error;
    }
    if (!Number.isSafeInteger(next) || next <= 1) break;
    pid = next;
  }
  return parents;
}

export function validatePeer(target, info, processFor = procIdentity, ternExe, statFor = processFor === procIdentity ? procStat : processFor) {
  const p = processFor(target.pid);
  const [cmd, agent] = p.args;
  requireThat(p.started === target.started && p.exe === ternExe && cmd === 'acp' &&
    (agent === 'agy' || agent === '--typed=agy' || (agent === '--resume' && p.args[2] === `agy:${target.id}`)),
    'ACP process changed or is not Tern AGY');
  if (target.pid === info.child?.pid) return p.args;
  let pid = p.parent;
  for (let i = 1; i < 12 && Number.isSafeInteger(pid) && pid > 1; i++) {
    if (pid === info.child?.pid) return p.args;
    let next;
    try { next = statFor(pid).parent; }
    catch (error) {
      if (error?.code === 'ENOENT' || error?.code === 'EACCES' || error?.code === 'ESRCH') break;
      throw error;
    }
    if (!Number.isSafeInteger(next) || next === pid) break;
    pid = next;
  }
  throw new Error('ACP process does not belong to this Tern block');
}

export function agySummary(id) {
  const dbPath = join(homedir(), '.gemini/antigravity-cli/conversation_summaries.db');
  if (!existsSync(dbPath)) return null;
  const db = new DatabaseSync(dbPath, { readOnly: true, timeout: 1500 });
  try {
    return db.prepare('SELECT status,not_fully_idle,killed FROM conversation_summaries WHERE conversation_id=?').get(id);
  } finally { db.close(); }
}

export function finalReply(log, brief, state) {
  requireThat(!state?.killed && !/ERROR|CANCEL|FAILED/.test(state?.status ?? ''), 'AGY cancelled or failed; no fallback');
  let seen = false, last;
  for (const line of log.split('\n').slice(0, -1)) {
    if (!line) continue;
    const event = JSON.parse(line);
    if (event.type === 'USER_INPUT') {
      const match = event.content?.match(/^<USER_REQUEST>\n([\s\S]*?)\n<\/USER_REQUEST>(?:\n|$)/);
      requireThat(!seen && event.source === 'USER_EXPLICIT' && match?.[1] === brief, 'Different or additional request in this peer; refusing attribution');
      seen = true;
    } else if (event.type === 'PLANNER_RESPONSE' && seen) {
      requireThat(event.model === model, 'AGY did not use Gemini Neon High; no fallback');
      last = event;
    } else if (event.type === 'ERROR_MESSAGE' && seen) throw new Error('AGY reported an error; inspect the peer, do not resend');
  }
  if (!seen) return { phase: 'unconfirmed' };
  if (state?.status !== 'CASCADE_RUN_STATUS_IDLE' || state.not_fully_idle !== 0 || !log.endsWith('\n') || !last ||
      last.status !== 'DONE' || last.tool_calls?.length || !last.content?.trim()) return { phase: 'received' };
  requireThat(last.source === 'MODEL' && !last.truncated_fields?.includes('content'), 'Incomplete AGY answer');
  return { phase: 'answered', model, step: last.step_index, answer: last.content, sha256: digest(last.content) };
}

export function nextTurn(log, prefix) {
  requireThat(!prefix || prefix.endsWith('\n'), 'Incomplete prior AGY journal');
  requireThat(log.startsWith(prefix), 'AGY journal changed; refusing attribution');
  return log.slice(prefix.length);
}

export function runtimeDir() {
  const dir = join(process.env.XDG_RUNTIME_DIR, 'omp-agy-peer');
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const stat = lstatSync(dir);
  requireThat(stat.isDirectory() && stat.uid === process.getuid() && !(stat.mode & 0o077), 'Unsafe AGY request directory');
  return dir;
}

function submit(query, anchor, block, target, proof, prompt) {
  writeFileSync(join(runtimeDir(), digest(proof) + '.request.once'),
    JSON.stringify({ block, conversation: target.id, sha256: digest(prompt) }), { flag: 'wx', mode: 0o600 });
  return exchange(query, anchor, block, target, { action: 'submit', prompt });
}

// Both harnesses use this one-shot Tern window transport. Only the submitting
// client owns a receipt; a fresh RPC nonce is not a new logical question.
export function exchange(query, anchor, block, target, payload) {
  const dir = runtimeDir();
  const path = join(dir, randomBytes(16).toString('hex') + '.request');
  const ack = path + '.ack';
  const timeout = payload.action === 'wait' ? 125000 : 15000;
  const record = JSON.stringify({
    ...payload,
    expires: Math.floor((Date.now() + timeout) / 1000),
    anchor: Number(anchor.pane),
    anchorPid: anchor.pid,
    anchorStart: anchor.started,
    tab: anchor.tab,
    ...(block != null ? { block } : {}),
    sender: process.pid,
    senderStart: procStat(process.pid).started,
    ...(target ? { pid: target.pid, started: target.started } : {}),
  });
  requireThat(Buffer.byteLength(record) <= 65536, 'Question too large');
  return new Promise((resolve, reject) => {
    const watcher = watch(dir, check);
    const timer = setTimeout(() => finish('No Tern peer acknowledgement; do not resend'), timeout);
    let ended = false;
    function finish(error, result) {
      if (ended) return;
      ended = true;
      clearTimeout(timer);
      watcher.close();
      rmSync(path, { force: true });
      rmSync(path + '.tmp', { force: true });
      rmSync(ack, { force: true });
      if (error) reject(Object.assign(new Error(error), { refusal: result?.error })); else resolve(result);
    }
    function check() {
      if (ended || !existsSync(ack)) return;
      let result;
      try {
        const raw = readFileSync(ack, 'utf8');
        if (!raw.endsWith('\n')) return; // Window FS has no rename; a complete frame ends in LF.
        result = JSON.parse(raw);
      } catch { return finish('Malformed peer acknowledgement; do not resend'); }
      finish(result.error ? `Tern peer: ${result.error}; no automatic retry` : null, result);
    }
    watcher.on('error', () => finish('AGY receipt watcher failed; do not resend'));
    try {
      writeFileSync(path + '.tmp', record, { flag: 'wx', mode: 0o600 });
      renameSync(path + '.tmp', path);
      query('plugin', 'reload', 'omp-agy-peer');
      check();
    } catch { finish('Tern peer dispatch not confirmed; inspect before any further action'); }
  });
}

export function connect(env = process.env) {
  requireThat(!env.OPENTERN_PANE && env.TERN_EXE?.startsWith('/') && env.TERN_PANE_SOCKET && env.XDG_RUNTIME_DIR, 'Requires native Tern, not OpenTern or a detached CLI');
  const exe = resolveExe(env.TERN_EXE);
  const socket = env.TERN_PANE_SOCKET;
  requireThat(lstatSync(socket).isSocket() && (!env.TERN_DAEMON_SOCKET || env.TERN_DAEMON_SOCKET === socket), 'Inconsistent Tern socket');
  function query(key, op, ...tail) {
    try {
      const data = execFileSync(exe, [op, '--window', key, '--json', ...tail.map(String)], {
        env: { ...env, TERN_DAEMON_SOCKET: socket }, encoding: 'utf8', maxBuffer: 16 << 20, timeout: 10000, stdio: 'pipe' });
      return JSON.parse(data);
    } catch { throw new Error(`Tern ${op} not confirmed; inspect before any further action`); }
  }
  const key = env.TERN_WINDOW_KEY ?? '';
  const first = query(key, 'inspect');
  const views = new Map([[key, first]]);
  for (const c of first.clients) if (c.kind === 'window' && typeof c.window === 'string' && !views.has(c.window)) views.set(c.window, query(c.window, 'inspect'));
  const home = homedir();
  const stateRoot = env.TERN_CONFIG_DIR || join(env.XDG_STATE_HOME || join(home, '.local/state'), 'tern');
  const manifest = socket === join(env.XDG_RUNTIME_DIR, 'tern/daemon.sock') ? join(stateRoot, 'daemon.state') : `${socket}.state`;
  const proto = join(home, 'dev/qol/workflow/tern/app/tern/proto');
  const readState = () => decodeState(readFileSync(manifest), proto);
  return { views, query, exe, manifest, readState };
}

function cli(args) {
  const [action, proof, blockArg, file] = args;
  const { PI_SESSION_ID: sid, PI_SESSION_FILE: journal } = process.env;
  requireThat(sid && journal && basename(journal).endsWith(`_${sid}.jsonl`) && existsSync(journal), 'Run from a journalled OMP session');
  if (action === 'mark' && args.length === 1) return report({ proof: marker(sid) });
  requireThat(['anchor', 'status', 'wait', 'talk'].includes(action) && proof && args.length === (action === 'anchor' ? 2 : action === 'status' ? 3 : 4), 'Usage: peer.js mark | anchor PROOF | status PROOF BLOCK | wait PROOF BLOCK BRIEF | talk PROOF BLOCK UUID');
  const { views, query, exe, manifest, readState } = connect();
  const anchor = locate(views, sid, journal, proof, query);
  const call = (op, ...tail) => query(anchor.windowKey, op, ...tail);
  const home = homedir();
  const agy = join(home, '.gemini/antigravity-cli');
  if (action === 'anchor') {
    const state = readState();
    return report(planOpen(views.get(anchor.windowKey), anchor, id => binding(state, id)));
  }
  const block = Number(blockArg);
  requireThat(Number.isSafeInteger(block) && block > 0 && String(block) === blockArg, 'Supply the numeric block receipt from spawn_agy');
  function inspect() {
    const view = call('inspect');
    const peer = sameTab(view, anchor, block);
    confirmOmpAnchor(view, anchor, call('process', anchor.pane).foreground, journal);
    const target = binding(readState(), block);
    if (!target) return null;
    const argv = validatePeer(target, call('process', block), proc, exe);
    const pinned = ['acp', 'agy', '--model', 'gemini-4-neon', '--effort', 'high'].every((value, i) => argv[i] === value)
      && (argv.length === 6 || (argv.length === 8 && argv[6] === '--prompt'));
    const { guarded } = launchInfo(peer, home);
    return { ...target, pinned, guarded, working: peer.working };
  }
  const summary = agySummary;
  const trace = id => join(agy, 'brain', id, '.system_generated/logs/transcript_full.jsonl');
  if (action === 'talk') {
    const brief = readFileSync(0, 'utf8').trim();
    requireThat(brief && brief.length <= 32768 && !/^[!/@-]|[\x00-\x08\x0b-\x1f\x7f]|<\/?USER_REQUEST>/.test(brief), 'Expected one public question');
    const target = inspect();
    requireThat(target && target.id === file && target.working === false, 'Wrong conversation or busy AGY');
    const path = trace(target.id);
    const prefix = existsSync(path) ? readFileSync(path, 'utf8') : '';
    const state = summary(target.id);
    requireThat(!state ? !prefix : !state.killed && state.not_fully_idle === 0 && state.status === 'CASCADE_RUN_STATUS_IDLE',
      'AGY is not idle');
    nextTurn(prefix, prefix);
    return submit(call, anchor, block, target, proof, brief).then(() =>
      observe({ action, block, manifest, agy, inspect, summary, trace, brief, prefix, expected: target }));
  }
  const brief = file && readFileSync(resolve(file), 'utf8').trim();
  return observe({ action, block, manifest, agy, inspect, summary, trace, brief });
}

// Watch the ACP commit, never treat quiet output or process exit as a completed review.
export function observe({ action, block, manifest, agy, inspect, summary, trace, brief, prefix = '', expected, emit = report }) {
  return new Promise((resolve, reject) => {
    const watchers = new Map();
    let target, timer, tick, received = false, ended = false;
    function done(error) {
      if (ended) return;
      ended = true;
      clearTimeout(timer); clearTimeout(tick);
      for (const w of watchers.values()) w.close();
      if (error) reject(error); else resolve();
    }
    function monitor(path) {
      if (watchers.has(path)) return;
      const w = watch(path, (_, name) => {
        if (ended || tick || (name && path === dirname(manifest) && name !== basename(manifest))) return;
        if (name && path === agy && !['conversation_summaries.db', 'conversation_summaries.db-wal', 'brain'].includes(name)) return;
        tick = setTimeout(() => { tick = null; update(); }, 120);
      });
      w.on('error', done); watchers.set(path, w);
    }
    function update() {
      try {
        const live = inspect();
        if (expected) requireThat(live?.id === expected.id && live.pid === expected.pid && live.started === expected.started,
          'AGY replaced during dispatch; do not resend');
        if (!live && !target) return;
        if (target) requireThat(live?.id === target.id && live.pid === target.pid && live.started === target.started, 'AGY session replaced; do not resend');
        if (!target) {
          target = live;
          const { id, pinned, guarded, working } = live;
          emit({ phase: 'bound', block, conversation: id, pinned, guarded, working, modelVerified: false });
          if (action === 'status') return done();
          requireThat(brief, 'Provide the exact approved brief');
          monitor(agy);
        }
        const path = trace(target.id);
        let parent = dirname(path);
        while (!existsSync(parent) && parent !== agy) parent = dirname(parent);
        monitor(parent);
        if (!existsSync(path)) return;
        const state = summary(target.id);
        if (received && state?.status === 'CASCADE_RUN_STATUS_RUNNING' && !state.killed) return;
        const reply = finalReply(nextTurn(readFileSync(path, 'utf8'), prefix), brief, state);
        if (reply.phase === 'unconfirmed') return;
        if (!received) {
          received = true; clearTimeout(timer);
          emit({ phase: 'received', block, conversation: target.id, sha256: digest(brief) });
        }
        if (reply.phase === 'answered' && live.working === false) {
          emit({ ...reply, conversation: target.id, authority: false });
          done();
        }
      } catch (e) { done(e); }
    }
    timer = setTimeout(() => done(new Error('ACP startup or delivery unconfirmed; review is not cancelled. Inspect; wait only, never replay.')), 145000);
    try { monitor(dirname(manifest)); update(); } catch (e) { done(e); }
  });
}

if (import.meta.main) {
  try { await cli(process.argv.slice(2)); }
  catch (error) {
    const reason = error instanceof SyntaxError ? 'Malformed response; no fallback' : error.message;
    report({ error: reason, retry: false }); process.exitCode = 1;
  }
}
