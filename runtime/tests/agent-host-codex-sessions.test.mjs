import assert from 'node:assert/strict';
import { test } from 'node:test';
import { closeAllCodexHubs, codexBackend } from '../agent-host/lib/vendor/agent-backends/agent-backends.mjs';

function fixture(context, { recorded = 'dshtui-old', refusal } = {}) {
  const calls = [], closed = [];
  const cwd = process.cwd();
  const profile = { id: 'next', name: 'Next', baseUrl: 'https://next.invalid/v1', tokenRef: 'current' };
  const host = {
    cwd, debug() {}, warn() {}, locale: () => 'en',
    tokenStore: { read(ref) { assert.equal(ref, 'current'); return 'offline-value'; }, declared: () => true },
  };
  const options = {
    executable: { version: '0.180.0', path: 'mock-only' }, env: { CODEX_HOME: cwd },
    channels: { read: () => ({ active: profile.id, channels: [profile] }) },
    hubDeps: { transportFactory({ onLine, env, args }) {
      assert.equal(env.DSH_TUI_CODEX_CHANNEL_TOKEN, 'offline-value');
      assert.ok(!JSON.stringify(args).includes('offline-value'));
      return {
        write(line) {
          const { id, method, params } = JSON.parse(line);
          if (id === undefined) return;
          calls.push([method, params]);
          const thread = { id: params?.threadId, modelProvider: recorded, cwd, status: { type: 'idle' } };
          const result = method === 'thread/read' ? { thread }
            : method === 'thread/resume' ? { thread, model: 'test-model', initialTurnsPage: { data: [] } }
            : method === 'config/read' ? { config: {} } : {};
          const error = method === 'thread/resume' && refusal ? { code: -32600, message: refusal } : undefined;
          queueMicrotask(() => onLine(JSON.stringify(error ? { id, error } : { id, result })));
        },
        async close() { closed.push(true); },
      };
    } },
  };
  context.after(closeAllCodexHubs);
  return {
    calls, closed,
    resume: sessionId => codexBackend.open({ kind: 'resume', sessionId, cwd }, host, options),
  };
}

test('Codex restores the original id and provider using only the selected channel, without sending a turn', async context => {
  const { calls, closed, resume } = fixture(context);
  const first = await resume('first');
  const second = await resume('second');
  const requests = calls.filter(([method]) => method === 'thread/resume').map(([, params]) => params);
  assert.deepEqual(requests.map(params => params.threadId), ['first', 'second']);
  assert.equal(requests[0].modelProvider, undefined);
  assert.equal(requests[0].config['model_providers.dshtui-old.base_url'], 'https://next.invalid/v1');
  assert.equal(requests[0].config['model_providers.dshtui-old.env_key'], 'DSH_TUI_CODEX_CHANNEL_TOKEN');
  assert.equal(requests[0].config['model_providers.dshtui-old.requires_openai_auth'], false);
  assert.ok(!JSON.stringify(calls).includes('offline-value'));
  assert.ok(!calls.some(([method]) => method === 'thread/start' || method === 'turn/start'));
  await first.dispose();
  assert.equal(closed.length, 0);
  await second.dispose();
  assert.equal(closed.length, 1);
});

for (const recorded of ['openai', 'dshtui-next', 'custom', 'dshtui-invalid.path']) {
  test('Codex does not remap ' + recorded, async context => {
    const { calls, resume } = fixture(context, { recorded });
    const session = await resume('saved');
    const config = calls.find(([method]) => method === 'thread/resume')[1].config;
    assert.ok(!Object.keys(config ?? {}).some(key => key.startsWith('model_providers.')));
    await session.dispose();
  });
}

test('Codex does not call an invalid configuration a missing conversation', async context => {
  const refusal = 'This chat uses a model provider which is no longer configured';
  await assert.rejects(fixture(context, { refusal }).resume('saved'), { message: refusal });
});
