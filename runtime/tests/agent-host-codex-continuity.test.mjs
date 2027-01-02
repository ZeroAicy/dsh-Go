// Exercise Host commands through the bundled adapter and capture native RPCs.
// No CLI, user profile, credentials or model provider is used.
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setImmediate as tick } from 'node:timers/promises';
import { test } from 'node:test';

const sessionId = '01a2ad1a-5aba-7000-8000-000000000000';
const nativeTurn = number => ({
  id: 'turn-' + number, status: 'completed',
  items: [
    { type: 'userMessage', id: 'user-' + number, content: [{ type: 'text', text: 'prompt-' + number }] },
    { type: 'agentMessage', id: 'answer-' + number, text: 'reply-' + number, phase: 'final_answer' },
  ],
});
const prompts = events => events.filter(event => event.type === 'user.message').map(event => event.text);

for (const dir of ['agent-host', 'bridge/dsh-go-bridge']) {
  const { AgentHub } = await import(`../${dir}/lib/agents/hub.js`);
  const { createAgentCommands } = await import(`../${dir}/lib/agents/commands.js`);
  const { codexBackend, closeAllCodexHubs } = await import(`../${dir}/lib/vendor/agent-backends/agent-backends.mjs`);

  async function fixture(t, { turns = 0, replies = 0, largeAt = [] } = {}) {
    const root = await mkdtemp(join(tmpdir(), 'codex-continuity-'));
    const home = join(root, 'channel-home');
    const path = join(home, 'sessions', '2026', '12', '25', 'rollout-fixture-' + sessionId + '.jsonl');
    await mkdir(join(home, 'sessions', '2026', '12', '25'), { recursive: true });
    await writeFile(path, Array(replies).fill(JSON.stringify({ type: 'token_usage_record' })).join(String.fromCharCode(10)));
    const profile = { id: 'fixture', name: 'Offline fixture', baseUrl: 'http://127.0.0.1:1/v1', env: { CODEX_HOME: home } };
    const env = { HOME: root, CODEX_HOME: join(root, 'host-home') };
    const calls = [];
    let connection, session, historyGate;
    const history = Array.from({ length: turns }, (_, i) => nativeTurn(i + 1));
    for (const number of largeAt) history[number - 1].items[0].content[0].text += 'x'.repeat(2300000);
    const backend = { ...codexBackend, async open(target, host, options) {
      const childHost = Object.create(host);
      Object.defineProperty(childHost, 'tokenStore', { value: { read: () => undefined, declared: () => false } });
      session = await codexBackend.open(target, childHost, {
        ...options, executable: { path: join(root, 'mock-codex'), version: '0.177.4' },
        channels: { read: () => ({ active: profile.id, channels: [profile] }) },
        hubDeps: { transportFactory(options) {
          connection = options;
          assert.equal(options.env.CODEX_HOME, home);
          return {
            write(line) {
              const { id, method, params } = JSON.parse(line);
              if (id === undefined) return;
              calls.push({ method, params });
              const thread = { id: sessionId, cwd: root, path, status: { type: 'idle' } };
              const page = (before, limit = 20) => ({
                data: history.slice(Math.max(0, before - limit), before).reverse(),
                nextCursor: before > limit ? String(before - limit) : null,
              });
              const result = method === 'initialize' ? { codexHome: home }
                : method === 'thread/read' ? { thread }
                : method === 'thread/resume' ? { thread, model: 'fixture-model', initialTurnsPage: page(history.length) }
                : method === 'thread/start' ? { thread, model: 'fixture-model' }
                : method === 'thread/turns/list' ? page(Number(params.cursor), params.limit)
                : method === 'config/read' ? { config: {} } : {};
              const answer = () => options.onLine(JSON.stringify({ id, result }));
              if (method === 'thread/turns/list' && historyGate) void historyGate.then(answer);
              else queueMicrotask(answer);
            },
            async close() {},
          };
        } },
      });
      return session;
    } };
    const hub = new AgentHub({
      dataRoot: join(root, 'host'),
      cliEnv: { resolve: async () => ({ env }), cachedEnv: () => env, cachedDelta: () => ({}) },
      load: async () => ({ claudeBackend: { id: 'claude' }, codexBackend: backend, ACP_PRESETS: [] }),
    });
    t.after(async () => { await hub.dispose(); await closeAllCodexHubs(); await rm(root, { recursive: true, force: true }); });
    const commands = createAgentCommands(hub);
    return {
      hub, calls, commands,
      get session() { return session; },
      pauseHistory() {
        const gate = Promise.withResolvers();
        historyGate = gate.promise;
        return gate.resolve;
      },
      async open(kind = 'resume') {
        return commands.open({ backend: 'codex', lang: 'en', target: { kind, sessionId, cwd: root }, feed: true, historyTurns: 30, sourceHistory: true });
      },
      notify(method, params) { connection.onLine(JSON.stringify({ method, params: { threadId: sessionId, ...params } })); },
    };
  }

  test(`${dir}: the saved native token limit reaches new and resumed thread RPCs`, async t => {
    const f = await fixture(t);
    await f.hub.settings({ codexCompaction: { enabled: false, compactAt: 90, stopAt: 95, tokenLimit: 80000 } });
    const created = await f.open('create');
    await f.hub.close(created.key);
    await f.open();
    for (const method of ['thread/start', 'thread/resume']) {
      assert.equal(f.calls.find(call => call.method === method).params.config?.model_auto_compact_token_limit, 80000, method);
    }
    await f.hub.close(created.key);
    await f.hub.settings({ codexCompaction: { enabled: false, compactAt: 90, stopAt: 95, tokenLimit: null } });
    await f.open();
    assert.equal(f.calls.findLast(call => call.method === 'thread/resume').params.config?.model_auto_compact_token_limit, undefined);
  });

  test(`${dir}: reply recovery reads the rollout used by the channel process`, async t => {
    const f = await fixture(t, { replies: 89 });
    assert.equal((await f.open()).codexReplies, 89);
  });

  test(`${dir}: native older pages reach the App without consuming another observer's cursor`, async t => {
    const f = await fixture(t, { turns: 65 });
    const view = await f.open();
    await tick();
    assert.equal(f.session.capabilities.transcript.hasOlder(), true);
    assert.ok(view.history);
    assert.deepEqual(view.history.seed, []);
    const legacy = await f.commands.attach({ key: view.key, feed: true, historyTurns: 30 });
    assert.equal(legacy.history, undefined);
    let events = f.hub.attach(view.key, () => {}, { snapshot: true }).events;
    assert.equal(prompts(events).length, 20);
    f.notify('turn/started', { turn: { id: 'live-turn', status: 'inProgress', items: [] } });
    const active = f.hub.liveSessions().find(row => row.key === view.key).activeTurn;
    const read = history => f.commands['session-earlier']({ key: view.key, instanceId: view.instanceId, ...history, feed: true, sourceHistory: true });
    const first = await read(view.history);
    const secondObserver = await read(view.history);
    assert.deepEqual(secondObserver, first);
    let page = first;
    for (;;) {
      events = [...page.events, ...events];
      if (!page.history) break;
      page = await read(page.history);
    }
    assert.deepEqual(prompts(events), Array.from({ length: 65 }, (_, i) => 'prompt-' + (i + 1)));
    assert.equal(events.filter(event => event.type === 'assistant.message').length, 65);
    assert.deepEqual(f.hub.liveSessions().find(row => row.key === view.key).activeTurn, active);
    assert.equal(f.session.status, 'running');
    assert.equal(f.calls.some(call => call.method === 'turn/start'), false);
    await assert.rejects(read({ ...view.history, instanceId: 'stale' }), { code: 'history-expired' });
    f.notify('turn/completed', { turn: { id: 'live-turn', status: 'completed', items: [] } });
  });

  test(`${dir}: a native page in flight expires when the Host records a conversation reset`, async t => {
    const f = await fixture(t, { turns: 65 });
    const view = await f.open();
    const read = history => f.commands['session-earlier']({ key: view.key, instanceId: view.instanceId, ...history, feed: true });
    const first = await read(view.history);
    const release = f.pauseHistory();
    const pending = read(first.history);
    const expired = assert.rejects(pending, { code: 'history-expired' });
    await tick();
    f.hub.node.feed(`s/${view.key}`).append({ type: 'session.reset' });
    release();
    await expired;
  });

  test(`${dir}: oversized native pages reduce the turn count without consuming skipped history`, async t => {
    const f = await fixture(t, { turns: 65, largeAt: [30, 31] });
    const view = await f.open();
    const fields = { key: view.key, instanceId: view.instanceId, ...view.history, feed: true };
    const page = await f.commands['session-earlier'](fields);
    assert.deepEqual(prompts(page.events), Array.from({ length: 7 }, (_, i) => 'prompt-' + (i + 39)));
    assert.equal(page.history.sourceCursor, '38');
    assert.ok(f.calls.some(call => call.method === 'thread/turns/list' && call.params.limit === 7));
    const again = await f.commands['session-earlier'](fields);
    assert.deepEqual(prompts(again.events), prompts(page.events));
    assert.deepEqual(again.history, page.history);
  });

  test(`${dir}: closing a session fences an older native page already in flight`, async t => {
    const f = await fixture(t, { turns: 65 });
    const view = await f.open();
    const read = history => f.commands['session-earlier']({ key: view.key, instanceId: view.instanceId, ...history, feed: true });
    const first = await read(view.history);
    const release = f.pauseHistory();
    const expired = assert.rejects(read(first.history), { code: 'history-expired' });
    await tick();
    await f.hub.close(view.key);
    release();
    await expired;
  });
}
