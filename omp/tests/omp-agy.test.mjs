import assert from 'node:assert/strict';
import { test } from 'node:test';
import agy, { peerCommand } from '../extensions/agy/index.js';

const env = { TERN_EXE: '/opt/tern', TERN_PANE_SOCKET: '/run/tern', TERN_PANE: '77' };
const anchor = { pane: '123', windowKey: '' };

test('split the explicit block, never the stale daemon anchor; launch an interactive ACP without a prompt', () => {
  const [exe, args] = peerCommand(anchor, '/tmp/my project', env);
  assert.equal(exe, env.TERN_EXE);
  assert.deepEqual(args.slice(0, 9), ['split', '123', 'right', '--window', '', '--json', '--cwd', '/tmp/my project', '--']);
  assert.match(args[9], /\/guarded-run$/);
  assert.deepEqual(args.slice(-7), [exe, 'acp', 'agy', '--model', 'gemini-4-neon', '--effort', 'high']);
  assert.ok(!args.includes('--print') && !args.includes('--prompt'));
});

test('do not guess a missing target, use the focused pane, or start with direct networking', () => {
  for (const pane of ['', '@focused', '0', '-1', '123; exit', '9999999999999999999']) {
    assert.throws(() => peerCommand({ ...anchor, pane }, '/work', env));
  }
  assert.throws(() => peerCommand(anchor, '/work', { ...env, TERN_PROXY_US: '0' }));
  assert.throws(() => peerCommand(anchor, '/work', {}));
});

test('all AGY tools are revoked on switch to Gemini and for nested agents', async () => {
  let tools = ['bash', 'task'];
  const handlers = {}, registered = {};
  agy({ arktype: s => s, registerTool: t => { registered[t.name] = t; }, getActiveTools: () => tools,
    setActiveTools: async names => { tools = names; }, on: (name, f) => { handlers[name] = f; } });
  const main = { agent: { kind: 'main' }, model: { id: 'gpt' } };
  for (const ctx of [{ ...main, model: { id: 'gemini-4-neon' } }, { ...main, agent: { kind: 'sub' } }]) {
    await handlers.session_start({}, main);
    assert.ok(tools.includes('ask_gemini'));
    if (process.env.TERN_PANE_SOCKET && process.env.TERN_EXE) {
      assert.ok(tools.includes('spawn_agy') && tools.includes('talk_agy'));
    }
    await handlers.before_agent_start({}, ctx);
    assert.deepEqual(tools, ['bash', 'task']);
    for (const tool of Object.values(registered)) await assert.rejects(tool.execute('id', {}, undefined, undefined, ctx), /not available/);
  }
});
