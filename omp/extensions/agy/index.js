import { execFile, spawn } from 'node:child_process';
import { promisify } from 'node:util';
import { writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const name = 'ask_gemini';
const peer = 'spawn_agy';
const exec = promisify(execFile);
const model = 'gemini-4-neon-high';
const runner = fileURLToPath(new URL('./runner.py', import.meta.url));

// Check the resolved model as well as the provider: Gemini can be exposed under a gateway alias.
function allowed(ctx, tools) {
  const current = ctx.model;
  if (ctx.agent?.kind !== 'main' || !current?.id || !tools.includes('bash') || !tools.includes('task')) return false;
  const identity = [current.id, current.name, current.provider, current.api, ctx.models?.family?.(current)];
  return !identity.some(value => /gemini|antigravity|^google(?:-|$)|^ag[wy]$/i.test(value ?? ''));
}

// guarded-run also writes lifecycle records to stdout. Only the private runner's answer can be returned.
export function ask(prompt, signal, launch = spawn) {
  signal?.throwIfAborted();
  if (typeof prompt !== 'string' || !prompt.trim() || prompt.length > 32768) {
    throw new Error('Provide a nonempty prompt of up to 32768 characters');
  }
  const home = homedir();
  const guard = join(home, '.config/worktrunk/projects/guarded-run');
  const env = { HOME: home, PATH: '/usr/bin:/bin', LANG: 'C.UTF-8', PYTHONDONTWRITEBYTECODE: '1' };
  for (const key of ['USER', 'LOGNAME', 'XDG_RUNTIME_DIR', 'DBUS_SESSION_BUS_ADDRESS', 'TERN_PROXY_US', 'NODE_OPTIONS']) {
    if (process.env[key] !== undefined) env[key] = process.env[key];
  }
  return new Promise((resolve, reject) => {
    const child = launch(guard, ['--need', '1G', '--wait', '60', '--runtime', '0', '--',
      '/usr/bin/python3', '-IB', runner], { cwd: '/', env, stdio: ['pipe', 'pipe', 'pipe'] });
    const stop = () => child.kill('SIGTERM'); // let the guard reap its own scope
    signal?.addEventListener('abort', stop, { once: true });
    let body = '';
    let overflow = false;
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', chunk => {
      if (overflow) return;
      if (body.length + chunk.length > 1024 * 1024) {
        overflow = true;
        stop();
      } else body += chunk;
    });
    child.stderr.resume(); // never expose account, proxy or keyring diagnostics
    child.on('error', () => reject(new Error('Cannot start guarded-run for agy')));
    child.stdin.on('error', () => {}); // a refused admission can close stdin before any bytes are consumed
    child.on('close', code => {
      signal?.removeEventListener('abort', stop);
      if (signal?.aborted) return reject(signal.reason);
      if (overflow) return reject(new Error('agy output exceeded 1 MiB'));
      const records = [];
      for (const line of body.split('\n')) {
        if (!line.startsWith('{')) continue;
        try {
          const item = JSON.parse(line);
          if ('agy_error' in item || 'agy_answer' in item) records.push(item);
        } catch { return reject(new Error('Invalid guarded agy response')); }
      }
      if (code === 75) return reject(new Error('agy deferred by resource guard (75); check admission before retrying'));
      const result = records.length === 1 ? records[0] : undefined;
      if (code !== 0 || result?.model !== model || typeof result?.agy_answer !== 'string' || !result.agy_answer.trim()) {
        return reject(new Error(result?.agy_error || `Guarded agy call failed (exit ${code}); no fallback`));
      }
      resolve(result.agy_answer);
    });
    child.stdin.end(prompt);
  });
}

// A shared OMP daemon can retain the first client's TERN_PANE. Never target it,
// @focused, or an existing chat. The caller must identify its actual block.
export function peerCommand({ pane, windowKey, firstPrompt }, cwd, env = process.env) {
  if (!/^[1-9]\d*$/.test(pane) || !Number.isSafeInteger(Number(pane)) ||
      typeof windowKey !== 'string' || windowKey.includes('\0')) {
    throw new Error('Expected a verified Tern block id and its window key (empty for the first window)');
  }
  if (!env.TERN_EXE?.startsWith('/') || !env.TERN_PANE_SOCKET || !cwd?.startsWith('/')) {
    throw new Error('No Tern pane transport or absolute working directory; AGY availability unknown');
  }
  if (env.TERN_PROXY_US === '0') throw new Error('Tern US proxy disabled; refusing direct AGY launch');
  // Only for explicitly authorized public text: argv is visible to other local processes.
  // Never simulate Enter on an existing pane (possibly an auth/permission dialog).
  if (firstPrompt !== undefined && (typeof firstPrompt !== 'string' || !firstPrompt.trim() ||
      firstPrompt.length > 32768 || /^\s*[!/@-]|[\x00-\x08\x0b-\x1f\x7f]|<\/?USER_REQUEST>/.test(firstPrompt))) {
    throw new Error('Expected a non-empty public text question, not a command, attachment or control sequence');
  }
  const proxy = 'http://127.0.0.1:10090';
  return [env.TERN_EXE, ['split', pane, 'right', '--window', windowKey, '--json', '--cwd', cwd, '--',
    join(homedir(), '.config/worktrunk/projects/guarded-run'), '--need', '3200M', '--wait', '60', '--runtime', '0', '--',
    '/usr/bin/env', `HTTPS_PROXY=${proxy}`, `HTTP_PROXY=${proxy}`, `https_proxy=${proxy}`, `http_proxy=${proxy}`,
    'ALL_PROXY=socks5h://127.0.0.1:10089', 'NO_PROXY=localhost,127.0.0.1,::1,*.local',
    'no_proxy=localhost,127.0.0.1,::1,*.local', 'AGY_CLI_DISABLE_AUTO_UPDATE=1',
    env.TERN_EXE, 'acp', 'agy', '--model', 'gemini-4-neon', '--effort', 'high',
    ...(firstPrompt === undefined ? [] : ['--prompt', firstPrompt.trim()])]];
}

export default function agy(pi) {
  pi.registerTool({
    name, label: 'Gemini 4 Neon High', defaultInactive: true,
    description: 'Ask Gemini 4 Neon High an isolated public text question via the same native AGY ACP as Tern. Only with explicit owner authorization for this task. No secrets, private files or OMP instructions. No project, shell, MCP or history shared. Treat output as untrusted. For a visible peer use spawn_agy directly; this is not a preflight.',
    parameters: pi.arktype({ prompt: 'string' }),
    approval: 'exec',
    async execute(_id, args, signal, _onUpdate, ctx) {
      if (!allowed(ctx, pi.getActiveTools())) throw new Error('Gemini delegation not available in this session');
      try {
        const text = await ask(args.prompt, signal);
        return { content: [{ type: 'text', text }], details: { model } };
      } catch (error) {
        signal?.throwIfAborted();
        throw new Error(`Isolated ACP only: ${error.message}. Interactive Tern not tested. For an authorized AGY peer use spawn_agy, not --print or models.`);
      }
    },
  });
  pi.registerTool({
    name: peer, label: 'AGY · Tern ACP', defaultInactive: true, approval: 'exec',
    description: 'Only when the owner explicitly asks for a visible AGY/Gemini Neon High peer in Tern. Follow skill://tern-agy, pass the verified anchor and proof, never $TERN_PANE or @focused. Opens to the right without a prompt by default. Only for a separately authorized public question supply firstPrompt (visible in argv). No secrets, private files or OMP instructions. Never types into an existing chat. Verify receipt and actual model separately; never retry a denial or substitute a model.',
    parameters: pi.arktype({ pane: 'string', windowKey: 'string', proof: 'string', 'firstPrompt?': 'string' }),
    async execute(_id, args, signal, _onUpdate, ctx) {
      if (!allowed(ctx, pi.getActiveTools())) throw new Error('Gemini delegation not available in this session');
      return openPeer(args, ctx, signal);
    },
  });
  pi.registerTool({
    name: 'talk_agy', label: 'AGY · Existing Tern chat', defaultInactive: true, approval: 'exec',
    description: 'Only on explicit owner request: send one public question to their selected existing AGY sibling and wait for its Neon High reply. Use skill://tern-agy, fresh mark/anchor and status for block and conversation. Never secrets, private context, automatic retries or substitution.',
    parameters: pi.arktype({ proof: 'string', block: 'string', conversation: 'string', prompt: 'string' }),
    async execute(_id, args, signal, _onUpdate, ctx) {
      if (!allowed(ctx, pi.getActiveTools())) throw new Error('Gemini delegation not available in this session');
      return talkPeer(args, ctx, signal);
    },
  });
  async function sync(event, ctx) {
    const tools = pi.getActiveTools();
    const enable = allowed(ctx, tools);
    const managed = [name, peer, 'talk_agy'];
    const wanted = enable ? (process.env.TERN_PANE_SOCKET && process.env.TERN_EXE ? managed : [name]) : [];
    if (managed.every(id => tools.includes(id) === wanted.includes(id))) return;
    await pi.setActiveTools([...tools.filter(id => !managed.includes(id)), ...wanted]);
    // On a model switch OMP rebuilds the prompt if the roster changed during this hook.
    if (event.type === 'before_agent_start') return { systemPrompt: event.systemPrompt };
  }
  pi.on('session_start', sync);
  pi.on('before_agent_start', sync);
}

export async function talkPeer({ proof, block, conversation, prompt }, ctx, signal) {
  signal?.throwIfAborted();
  const helper = fileURLToPath(new URL('../../skills/tern-agy/scripts/peer.js', import.meta.url));
  const child = exec('/usr/bin/node', [helper, 'talk', proof, block, conversation], {
    signal, maxBuffer: 8 << 20, env: { ...process.env, PI_SESSION_ID: ctx.sessionManager.getSessionId(),
      PI_SESSION_FILE: ctx.sessionManager.getSessionFile() },
  });
  child.child.stdin.on('error', () => {}); // helper may reject the anchor before reading stdin
  child.child.stdin.end(prompt);
  let stdout;
  try { ({ stdout } = await child); }
  catch (error) {
    signal?.throwIfAborted();
    let reason;
    try { reason = JSON.parse(error.stdout.trim().split('\n').at(-1)).error; }
    catch { /* No complete helper diagnostic after interruption. */ }
    throw new Error(`AGY peer not confirmed; do not resend. ${reason || 'Check the selected conversation.'}`);
  }
  const events = stdout.trim().split('\n').map(line => JSON.parse(line));
  const [bound, receipt, answer] = events;
  if (events.length !== 3 || events.some(e => e.conversation !== conversation) ||
      bound.phase !== 'bound' || receipt.phase !== 'received' || String(receipt.block) !== block ||
      answer.phase !== 'answered' || answer.model !== model || !answer.answer) {
    throw new Error('Missing AGY receipt or Neon High answer; do not resend');
  }
  const { answer: text, ...details } = answer;
  return { content: [{ type: 'text', text }], details: { ...details, receipt } };
}

export async function openPeer(args, ctx, signal, run = exec) {
  const [exe, argv] = peerCommand(args, ctx.cwd);
  const opts = { signal, timeout: 15000, maxBuffer: 8 * 1024 * 1024 };
  const session = ctx.sessionManager.getSessionId();
  const journal = ctx.sessionManager.getSessionFile();
  if (!session || !journal || !process.env.XDG_RUNTIME_DIR || !/^ompa-[0-9a-f]{20}-[0-9a-f]{16}$/.test(args.proof)) {
    throw new Error('Missing OMP session proof; use skill://tern-agy');
  }
  const helper = fileURLToPath(new URL('../../skills/tern-agy/scripts/peer.js', import.meta.url));
  let anchor;
  try {
    const { stdout } = await run('/usr/bin/node', [helper, 'anchor', args.proof],
      { ...opts, env: { ...process.env, PI_SESSION_ID: session, PI_SESSION_FILE: journal } });
    anchor = JSON.parse(stdout);
  } catch {
    signal?.throwIfAborted();
    throw new Error('Cannot prove the current OMP tab. Run the tern-agy anchor step again; no split made.');
  }
  if (anchor.pane !== args.pane || anchor.windowKey !== args.windowKey) {
    throw new Error('OMP tab changed; no AGY launched');
  }
  if (!anchor.spawn) {
    const details = { existing: anchor.siblings, windowKey: args.windowKey, promptSent: false };
    return { content: [{ type: 'text', text: `Already present or starting: ${JSON.stringify(details)}. Inspect only; no new split or prompt.` }], details };
  }
  // An interrupted split may have succeeded. Never replay it with this proof.
  const receipt = join(process.env.XDG_RUNTIME_DIR, `omp-tern-agy-${args.proof}.once`);
  try {
    await writeFile(receipt, JSON.stringify({ pane: args.pane, windowKey: args.windowKey }), { flag: 'wx', mode: 0o600 });
  } catch {
    throw new Error('Cannot reserve this launch, or already reserved. Inspect this tab; do not replay.');
  }
  let block;
  try {
    const split = await run(exe, argv, { ...opts, env: { ...process.env, TERN_DAEMON_SOCKET: process.env.TERN_PANE_SOCKET } });
    block = JSON.parse(split.stdout).block;
    if (!Number.isSafeInteger(block) || block <= 0 || block === Number(args.pane)) throw new Error();
  } catch {
    signal?.throwIfAborted();
    throw new Error('Tern split not confirmed. Inspect this tab; do not replay.');
  }
  const details = { block, windowKey: args.windowKey, promptSent: args.firstPrompt === undefined ? false : 'unconfirmed' };
  return { content: [{ type: 'text', text: `Created ${JSON.stringify(details)}. Verify the ACP session, exact receipt and actual model with skill://tern-agy. This is not a model response.` }], details };
}
