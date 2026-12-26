// A surface becoming idle is a wakeup, not a completion receipt. Read only
// the journal bytes appended after the question's reservation, never a full chat.
import { createHash } from 'node:crypto';
import { closeSync, constants, existsSync, fstatSync, openSync, readSync, watch } from 'node:fs';
import { dirname } from 'node:path';

export const hash = data => createHash('sha256').update(data).digest('hex');
const maxBytes = 8 * 1024 * 1024;
const check = (ok, message) => { if (!ok) throw new Error(message); };

function bytes(fd, from, size) {
  const data = Buffer.alloc(size);
  let done = 0;
  while (done < size) {
    const n = readSync(fd, data, done, size - done, from + done);
    check(n > 0, 'Journal changed while reading');
    done += n;
  }
  return data;
}

export function journalWindow(path, cursor) {
  let fd;
  try { fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK); }
  catch (error) {
    if (error.code === 'ENOENT' && !cursor) return { offset: 0, anchor: hash('') };
    if (error.code === 'ENOENT' && cursor?.offset === 0) throw pendingWrite();
    throw new Error('Peer journal unavailable; do not resend');
  }
  try {
    const stat = fstatSync(fd);
    check(stat.isFile() && stat.uid === process.getuid(), 'Untrusted peer journal');
    const offset = cursor?.offset ?? stat.size;
    check(Number.isSafeInteger(offset) && offset >= 0 && offset <= stat.size, 'Peer journal truncated');
    const size = Math.min(offset, 512);
    const tail = bytes(fd, offset - size, size);
    check(!size || tail.at(-1) === 10, 'Incomplete journal boundary');
    const anchor = hash(tail);
    if (!cursor) return { offset, anchor };
    // AGY may atomically replace its JSONL. Match the bytes across the boundary.
    check(cursor.anchor === anchor, 'Peer journal changed at the turn boundary');
    check(stat.size - offset <= maxBytes, 'Turn exceeds verification limit');
    const data = bytes(fd, offset, stat.size - offset);
    if (data.at(-1) !== 10) throw pendingWrite();
    return data.toString('utf8');
  } finally { closeSync(fd); }
}

function pendingWrite() {
  return Object.assign(new Error('No complete journal answer yet; use wait, not ask'), { code: 'PENDING_WRITE' });
}

// Tern can become idle just before the journal flush. Subscribe first, then
// read; if AGY creates its directory lazily, move the watch down as it appears.
export function afterFlush(path, receipt, kind) {
  return new Promise((resolve, reject) => {
    let watcher, watched, ended = false;
    const timeout = setTimeout(() => finish(pendingWrite()), 3500);
    function finish(error, reply) {
      if (ended) return;
      ended = true;
      clearTimeout(timeout);
      watcher?.close();
      if (error) reject(error); else resolve(reply);
    }
    function update() {
      if (ended) return;
      try {
        let dir = dirname(path);
        while (!existsSync(dir) && dir !== dirname(dir)) dir = dirname(dir);
        if (dir !== watched) {
          watcher?.close();
          watched = dir;
          watcher = watch(dir, (_, name) => {
            if (!name || path.startsWith(`${dir}/${name}/`) || path === `${dir}/${name}`) update();
          });
          watcher.on('error', finish);
        }
        finish(null, verifiedTurn(journalWindow(path, receipt.cursor), kind, receipt.digest, {
          coldStart: Boolean(receipt.coldStart && (receipt.cursor?.offset ?? 0) === 0),
          cursorOffset: receipt.cursor?.offset ?? 0,
          expectedSessionId: receipt.expectedSessionId,
          expectedModel: receipt.expectedModel,
        }));
      } catch (error) { if (error.code !== 'PENDING_WRITE') finish(error); }
    }
    update();
  });
}

function text(message) {
  if (typeof message.content === 'string') return message.content;
  return (message.content ?? []).filter(p => p.type === 'text' && typeof p.text === 'string').map(p => p.text).join('\n');
}

function modelMatches(actual, expected, provider) {
  if (!expected) return undefined;
  if (actual === expected) return true;
  const slash = expected.indexOf('/');
  if (slash > 0) {
    const expProvider = expected.slice(0, slash);
    const expModel = expected.slice(slash + 1);
    if (actual === expModel && (!provider || provider === expProvider)) return true;
  }
  return false;
}

const peerPrefix = /^\[peer:[A-Za-z0-9_-]{8,64}:[a-f0-9]{24}\]\s/;

export function verifiedTurn(log, kind, digest, opts = {}) {
  let seen = false, terminal, recordIndex = 0, sawSessionHeader = false;
  const pending = new Set();
  const allowColdHeader = Boolean(opts?.coldStart && (!opts.cursorOffset || opts.cursorOffset === 0));
  const accept = value => {
    check(!seen && typeof value === 'string' && hash(value) === digest, 'Different or additional peer question; refusing attribution');
    seen = true;
  };
  for (const line of log.split('\n')) {
    if (!line) continue;
    const row = JSON.parse(line);
    const idx = recordIndex++;
    if (kind === 'agy') {
      if (row.type === 'USER_INPUT') {
        check(row.source === 'USER_EXPLICIT', 'Unexpected AGY request source');
        accept(row.content?.match(/^<USER_REQUEST>\n([\s\S]*?)\n<\/USER_REQUEST>(?:\n|$)/)?.[1]);
      } else if (seen && row.type === 'PLANNER_RESPONSE') {
        terminal = row.source === 'MODEL' && row.status === 'DONE' && !row.tool_calls?.length &&
          !row.truncated_fields?.includes('content') ? { model: row.model, answer: row.content, step: row.step_index } : null;
      } else if (seen && (row.type === 'ERROR_MESSAGE' || /CANCEL|FAILED|ERROR/.test(row.status ?? ''))) {
        throw new Error('AGY failed or cancelled');
      }
      continue;
    }
    if (row.type === 'session') {
      check(allowColdHeader && idx === 0 && !sawSessionHeader, 'OMP session replaced');
      if (opts?.expectedSessionId) check(row.id === opts.expectedSessionId, 'OMP session replaced');
      sawSessionHeader = true;
      continue;
    }
    if (row.type !== 'message') continue;
    const m = row.message;
    if (m.role === 'user') {
      const content = text(m).trim();
      if (m.attribution === 'agent') {
        check(peerPrefix.test(content) && !seen && hash(content) === digest, 'Unexpected OMP request source');
        seen = true;
      } else {
        check(!m.attribution || m.attribution === 'user', 'Unexpected OMP request source');
        accept(content);
      }
    } else if (seen && m.role === 'assistant') {
      check(['stop', 'toolUse'].includes(m.stopReason), 'OMP failed or cancelled');
      for (const block of Array.isArray(m.content) ? m.content : []) {
        if (block.type === 'toolCall') pending.add(block.id);
      }
      terminal = m.stopReason === 'stop' && !pending.size
        ? { model: m.model, provider: m.provider ?? null, answer: text(m), step: row.id }
        : null;
    } else if (seen && m.role === 'toolResult') {
      pending.delete(m.toolCallId);
      terminal = null;
    }
  }
  if (!seen || !terminal?.model || !terminal.answer?.trim()) throw pendingWrite();
  const result = {
    phase: 'answered',
    model: terminal.model,
    answer: terminal.answer,
    step: terminal.step,
    sha256: hash(terminal.answer),
  };
  if (opts?.expectedModel) {
    result.verified_model = modelMatches(terminal.model, opts.expectedModel, terminal.provider);
  }
  return result;
}
