// The phone bridge and the independent host must act once per live Codex
// session, even when nobody is watching or a turn contains many model calls.
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setImmediate as tick } from 'node:timers/promises';
import { test } from 'node:test';
import { CodexCompaction } from '../bridge/dsh-go-bridge/lib/agents/codex-compaction.js';
import { AgentHub as Host } from '../agent-host/lib/agents/hub.js';
import { AgentHub as Bridge } from '../bridge/dsh-go-bridge/lib/agents/hub.js';

const usage = seq => ({ type: 'usage', seq, turn: 1, usage: { input: 120, output: 20 } });
const replies = n => Array.from({ length: n }, (_, i) => usage(i + 1));
const child = total => ({ type: 'subagent.progress', agentId: 'sub', usage: { total } });
const compacting = () => ({ type: 'compaction.start', trigger: 'manual' });
const replaced = { type: 'compaction.end', ok: true, contextReplaced: true };

async function fixture(t, Hub, id = 'codex', locale = 'en') {
  const root = mkdtempSync(join(tmpdir(), 'agent-compact-'));
  const calls = [];
  let session, emit, key, tokenLimit;
  const backend = {
    id, descriptor: { label: id }, async open(target, host) {
      tokenLimit = host.codexTokenLimit;
      session = {
        ref: { backendId: id, sessionId: 's1' }, cwd: root, status: 'idle',
        capabilities: { compact: { async run() { calls.push('compact'); } } },
        history: async () => [], subscribe(listener) { emit = listener; return () => {}; },
        async cancel() { calls.push('cancel'); return { outcome: 'confirmed', stillQueued: [] }; },
        async submit() { calls.push('submit'); return { accepted: true }; },
        async dispose() { this.status = 'disposed'; },
      };
      return session;
    },
  };
  const hub = new Hub({ dataRoot: root, load: async () => ({
    claudeBackend: id === 'claude' ? backend : { id: 'claude' },
    codexBackend: id === 'codex' ? backend : { id: 'codex' }, ACP_PRESETS: [],
  }) });
  t.after(async () => { await hub.dispose(); rmSync(root, { recursive: true, force: true }); });
  const open = kind => hub.start({ backendId: id, target: { kind, sessionId: 's1', cwd: root }, locale });
  key = await open('create');
  return {
    get tokenLimit() { return tokenLimit; },
    configure: (compactAt, stopAt, enabled = true) => hub.settings({ codexCompaction: { enabled, compactAt, stopAt, forceStop: true } }),
    count: () => hub.liveSessions().find(live => live.key === key).codexReplies,
    hub, key, calls, get session() { return session; }, emit: (...events) => emit(events),
    start(turn = 1) { session.status = 'running'; emit([{ type: 'turn.start', turn }]); },
    end(turn = 1, kind = 'completed') {
      session.status = 'idle';
      emit([{ type: 'turn.end', turn, reason: { kind } }, { type: 'session.status', status: 'idle' }]);
    },
    async reopen() { await hub.close(key); await open('resume'); },
    send: clientMessageId => hub.submit(key, { text: 'continue', clientMessageId }),
    watch: () => hub.attach(key, () => {}),
  };
}

for (const [name, Hub] of [['bridge', Bridge], ['host', Host]]) {
  const resumePolicy = { enabled: true, compactAt: 90, stopAt: 95, autoResume: true };

  test(name + ': auto-resume starts exactly one new turn after successful compaction', async t => {
    const f = await fixture(t, Hub);
    await f.hub.settings({ codexCompaction: resumePolicy });
    f.session.submit = async input => { f.calls.push(input.text); return { accepted: true }; };
    f.start(); f.emit(...replies(89)); await tick();
    assert.deepEqual(f.calls, []);
    f.emit(usage(90)); await tick();
    assert.deepEqual(f.calls, ['cancel']);
    f.end(1, 'interrupted'); await tick();
    f.start(2); f.emit(compacting(), replaced); await tick();
    assert.deepEqual(f.calls, ['cancel', 'compact']);
    f.end(2); await tick();
    f.emit({ type: 'session.status', status: 'idle' }); await tick();
    assert.deepEqual(f.calls, ['cancel', 'compact', 'Continue']);
    assert.equal(f.watch().events.find(event => event.type === 'input.delivery').placement, 'followup');
  });

  test(name + ': a standalone compaction success sends one follow-up on idle without a system turn', async t => {
    const { hub, session, start, end, emit, calls } = await fixture(t, Hub, 'codex', 'zh');
    await hub.settings({ codexCompaction: resumePolicy });
    session.submit = async (input, placement) => {
      calls.push([input.text, placement]);
      return { accepted: true };
    };
    start(); emit(...replies(90)); await tick();
    end(1, 'interrupted'); await tick();
    session.status = 'running';
    emit({ type: 'session.status', status: 'running' }, replaced);
    await tick();
    assert.deepEqual(calls, ['cancel', 'compact']);
    session.status = 'idle';
    emit({ type: 'session.status', status: 'idle' }); await tick();
    emit(replaced, { type: 'session.status', status: 'idle' }); await tick();
    assert.deepEqual(calls, ['cancel', 'compact', ['继续', 'followup']]);
  });

  test(name + ': early idle does not bypass a failed compaction turn', async t => {
    const { hub, session, start, end, emit, calls } = await fixture(t, Hub);
    await hub.settings({ codexCompaction: resumePolicy });
    start(); emit(...replies(90)); await tick();
    end(1, 'interrupted'); await tick();
    start(2); emit(compacting(), replaced);
    session.status = 'idle';
    emit({ type: 'session.status', status: 'idle' }); await tick();
    end(2, 'error'); await tick();
    assert.deepEqual(calls, ['cancel', 'compact']);
  });

  for (const scenario of ['late system turn', 'duplicate success', 'user turn']) {
    test(name + ': compaction notification before ' + scenario, async t => {
      const fixtureState = await fixture(t, Hub);
      const { hub, session, calls, start, end, emit } = fixtureState;
      await hub.settings({ codexCompaction: resumePolicy });
      session.submit = async input => { calls.push(input.text); return { accepted: true }; };
      start(); emit(...replies(90)); await tick();
      end(1, 'interrupted'); await tick();
      session.status = 'running';
      emit({ type: 'session.status', status: 'running' });
      if (scenario === 'duplicate success') start(2);
      emit(replaced); await tick();
      assert.deepEqual(calls, ['cancel', 'compact']);
      if (scenario === 'duplicate success') emit(replaced);
      else emit({ type: 'turn.start', turn: 2, origin: scenario === 'user turn' ? 'user' : 'system' });
      end(2); await tick(); await tick();
      assert.deepEqual(calls, scenario === 'user turn' ? ['cancel', 'compact'] : ['cancel', 'compact', 'Continue']);
    });
  }

  test(name + ': an unconfirmed continuation is never retried', async t => {
    const f = await fixture(t, Hub);
    await f.hub.settings({ codexCompaction: resumePolicy });
    f.session.submit = async input => { f.calls.push(input.text); throw new Error('unknown'); };
    f.start(); f.emit(...replies(90)); await tick();
    f.end(1, 'interrupted'); await tick();
    f.start(2); f.emit(compacting(), replaced); f.end(2); await tick();
    f.emit({ type: 'session.status', status: 'idle' }); await tick();
    assert.deepEqual(f.calls, ['cancel', 'compact', 'Continue']);
    assert.ok(f.watch().events.some(event => event.type === 'notice' && event.text.includes('confirm continuation')));
  });

  for (const scenario of ['manual', 'completed', 'failed', 'not replaced', 'disabled', 'queued', 'pending follow-up', 'new input']) {
    test(name + ': no automatic continuation after ' + scenario, async t => {
      const f = await fixture(t, Hub);
      await f.hub.settings({ codexCompaction: resumePolicy });
      if (scenario === 'queued') f.session.cancel = async () => {
        f.calls.push('cancel'); return { outcome: 'confirmed', stillQueued: ['pending'] };
      };
      f.start(); f.emit(...replies(90)); await tick();
      if (scenario === 'manual') {
        const view = f.watch();
        await f.hub.cancel(f.key, 'user', { instanceId: view.instanceId, turnToken: view.activeTurn.turnToken });
      }
      f.end(1, scenario === 'completed' ? 'completed' : 'interrupted'); await tick();
      f.start(2); f.emit(compacting(), scenario === 'not replaced' ? { ...replaced, contextReplaced: false } : replaced);
      if (scenario === 'disabled') await f.configure(90, 95, false);
      if (scenario === 'pending follow-up') f.emit({ type: 'pending.changed', items: [{ id: 'pending', text: 'user', placement: 'followup' }] });
      f.end(2, scenario === 'failed' ? 'error' : 'completed');
      if (scenario === 'new input') await f.send('new');
      await tick(); await tick();
      assert.deepEqual(f.calls, scenario === 'new input' ? ['cancel', 'compact', 'submit'] : ['cancel', 'compact']);
    });
  }

  test(name + ': long turns wait for idle unless forced stop is enabled', async t => {
    const f = await fixture(t, Hub);
    f.start(); f.emit(...replies(110)); await tick();
    assert.deepEqual(f.calls, []);
    f.end(); await tick();
    assert.deepEqual(f.calls, ['compact']);
  });

  test(name + ': native limit applies on reopen independently of reply counting', async t => {
    const f = await fixture(t, Hub);
    const policy = { enabled: false, compactAt: 90, stopAt: 95, tokenLimit: 80000 };
    await f.hub.settings({ codexCompaction: policy });
    assert.equal(f.tokenLimit, null);
    await f.reopen();
    assert.equal(f.tokenLimit, 80000);
    await f.hub.settings({ codexCompaction: { ...policy, tokenLimit: null } });
    await f.reopen();
    assert.equal(f.tokenLimit, null);
  });

  test(name + ': custom thresholds take effect mid-turn, including the stop notice and feed count', async t => {
    const f = await fixture(t, Hub);
    const pushes = [];
    const watch = f.hub.attach(f.key, frame => pushes.push(frame));
    assert.equal(watch.codexReplies, 0);
    f.start(); f.emit(usage(1), child(100), child(100));
    assert.equal(pushes.at(-1).codexReplies, 2);
    await f.configure(2, 4); await tick();
    assert.deepEqual(f.calls, []);
    assert.ok(pushes.some(frame => frame.events.some(e => e.type === 'notice' && e.text.includes('4 replies'))));
    f.emit(usage(2)); await tick();
    assert.deepEqual(f.calls, []);
    await f.configure(2, 3); await tick();
    assert.deepEqual(f.calls, ['cancel']);
    f.end(1, 'interrupted'); await tick();
    assert.deepEqual(f.calls, ['cancel', 'compact']);
    f.start(2); f.emit(compacting(), usage(3), replaced); f.end(2);
    assert.equal(pushes.at(-1).codexReplies, 0);
    assert.equal((await f.hub.view(f.key)).codexReplies, 0);
    const feed = f.hub.node.feeds.get('s/' + f.key);
    assert.equal([...feed.entries.values()].find(([, e]) => e.type === 'host.state')[1].codexReplies, 0);
    watch.detach();
  });

  test(name + ': disabled keeps counting across reopen, manual compact works, re-enabling evaluates idle now', async t => {
    const f = await fixture(t, Hub);
    await f.configure(1, 2, false);
    f.start(); f.emit(...replies(101)); await tick(); f.end(); await tick();
    assert.deepEqual(f.calls, []);
    await f.reopen();
    assert.equal(f.watch().codexReplies, 101);
    assert.equal((await f.send('disabled')).accepted, true);
    await f.hub.compact(f.key);
    f.start(); f.emit(compacting(), usage(1), replaced); f.end();
    assert.equal(f.count(), 0);
    f.start(2); f.emit(usage(2)); f.end(2); await tick();
    assert.deepEqual(f.calls, ['submit', 'compact']);
    await f.configure(1, 2); await tick();
    assert.deepEqual(f.calls, ['submit', 'compact', 'compact']);
  });

  test(name + ': raising the thresholds allows more than 100 replies and re-enables automatic compaction', async t => {
    const f = await fixture(t, Hub);
    f.session.capabilities.compact.run = async () => { f.calls.push('failed'); throw new Error('failed'); };
    await f.configure(1, 3);
    f.start(); f.emit(usage(1)); f.end(); await tick();
    assert.equal(f.count(), 1);
    await f.configure(110, 120);
    assert.equal((await f.send('now-allowed')).accepted, true);
    f.start(2); f.emit(...replies(109)); await tick();
    assert.equal(f.count(), 109);
    assert.deepEqual(f.calls, ['failed', 'submit']);
    f.emit(usage(110)); f.end(2); await tick();
    assert.deepEqual(f.calls, ['failed', 'submit', 'failed']);
    await f.configure(110, 120, false);
    assert.equal((await f.send('after-disable')).accepted, true);
  });

  test(name + ': disabling during a stop suppresses the follow-up, an in-flight compact still settles', async t => {
    const f = await fixture(t, Hub);
    const receipt = Promise.withResolvers();
    f.session.cancel = async () => { f.calls.push('cancel'); return receipt.promise; };
    await f.configure(1, 2);
    f.start(); f.emit(...replies(2)); await tick();
    await f.configure(1, 2, false);
    f.end(1, 'interrupted'); receipt.resolve({ outcome: 'confirmed', stillQueued: [] }); await tick(); await tick();
    assert.deepEqual(f.calls, ['cancel']);
    await f.configure(1, 2); await tick();
    assert.deepEqual(f.calls, ['cancel', 'compact']);
    await f.configure(1, 2, false);
    assert.equal((await f.send('in-flight')).dropped, true);
    f.start(2); f.emit(compacting(), replaced); f.end(2); await tick();
    assert.equal(f.count(), 0);
    assert.equal((await f.send('finished')).accepted, true);
  });

  test(name + ': 90 individual replies, not turns, token totals or replays', async t => {
    const f = await fixture(t, Hub);
    f.start();
    f.emit(...replies(88), usage(88), child(10), child(10), { type: 'context.usage', used: 99999 });
    f.end();
    f.watch().detach(); f.watch().detach();
    await tick();
    assert.deepEqual(f.calls, []);
    f.start(2); f.emit(child(20)); await tick();
    assert.deepEqual(f.calls, []);
    f.end(2); await tick();
    assert.deepEqual(f.calls, ['compact']);
    assert.equal((await f.send('while-compact')).dropped, true);
    await assert.rejects(f.hub.compact(f.key), { code: 'compact-pending' });
    f.start(3); f.emit(compacting(), usage(89), usage(90), replaced); f.end(3);
    f.start(4); f.emit(usage(91)); f.end(4); await tick();
    assert.deepEqual(f.calls, ['compact']);
    assert.equal(f.watch().events.find(e => e.type === 'compaction.start').trigger, 'auto');
  });

  test(name + ': waits for the stop receipt and the matching turn end in either order', async t => {
    for (const receiptFirst of [true, false]) {
      const f = await fixture(t, Hub);
      const receipt = Promise.withResolvers();
      f.session.cancel = async () => { f.calls.push('cancel'); return receipt.promise; };
      await f.configure(90, 95);
      f.start(); f.emit(...replies(94)); await tick();
      assert.deepEqual(f.calls, []);
      f.emit(usage(95)); await tick(); f.emit(usage(96)); await tick();
      const confirm = () => receipt.resolve({ outcome: 'confirmed', stillQueued: [] });
      const finish = () => f.end(1, 'interrupted');
      if (receiptFirst) confirm(); else finish();
      await tick(); await tick();
      assert.deepEqual(f.calls, ['cancel']);
      if (receiptFirst) finish(); else confirm();
      await tick(); await tick();
      assert.deepEqual(f.calls, ['cancel', 'compact']);
    }
  });

  test(name + ': failure without compaction.end closes progress, manual recovery resets the count', async t => {
    const f = await fixture(t, Hub);
    f.start(); f.emit(...replies(95)); f.end(); await tick();
    f.start(2); f.emit(compacting()); f.end(2, 'error'); await tick();
    assert.equal(f.watch().events.find(e => e.type === 'compaction.end').ok, false);
    assert.equal(f.count(), 95);
    assert.equal((await f.send('after-failure')).accepted, true);
    assert.deepEqual(f.calls, ['compact', 'submit']);
    await f.hub.compact(f.key); f.start(3); f.emit(compacting(), replaced); f.end(3); await tick();
    assert.equal((await f.send('retry')).accepted, true);
    assert.deepEqual(f.calls, ['compact', 'submit', 'compact', 'submit']);
  });

  test(name + ': an unknown cancellation outcome never starts compaction', async t => {
    const f = await fixture(t, Hub);
    f.session.cancel = async () => { f.calls.push('cancel'); return { outcome: 'unknown' }; };
    await f.configure(90, 95);
    f.start(); f.emit(...replies(95)); await tick(); await tick();
    f.end(); await tick();
    assert.deepEqual(f.calls, ['cancel']);
    assert.ok(f.watch().events.some(e => e.type === 'notice' && e.level === 'error'));
  });

  test(name + ': reopening restores the count, a native compaction starts a new window', async t => {
    const f = await fixture(t, Hub);
    f.start(); f.emit(...replies(88), child(10)); f.end(); await f.reopen();
    f.start(); f.emit(child(10), usage(1)); f.end(); await tick();
    assert.deepEqual(f.calls, ['compact']);
    f.start(2); f.emit(compacting(), replaced); f.end(2); await f.reopen();
    f.start(); f.emit(...replies(89), { type: 'compaction.start', trigger: 'auto' }, usage(90), replaced, usage(91));
    f.end(); await tick(); assert.deepEqual(f.calls, ['compact']);
  });

  test(name + ': a close before the scheduled check cannot compact a stale instance', async t => {
    const f = await fixture(t, Hub);
    f.start(); f.emit(...replies(90)); f.end(); await f.hub.close(f.key); await tick();
    assert.deepEqual(f.calls, []);
  });

  test(name + ': RPC failure is surfaced once, and a busy manual command cannot disable protection', async t => {
    const f = await fixture(t, Hub);
    f.start();
    await assert.rejects(f.hub.compact(f.key), { code: 'session-busy' });
    f.session.capabilities.compact.run = async () => { f.calls.push('failed'); throw new Error('unavailable'); };
    f.emit(...replies(90)); f.end(); await tick(); await tick();
    f.emit({ type: 'session.status', status: 'idle' }); await tick();
    assert.deepEqual(f.calls, ['failed']);
    assert.ok(f.watch().events.some(e => e.type === 'notice' && e.level === 'error'));
    assert.equal((await f.send('after-error')).accepted, true);
    await f.reopen(); await tick();
    assert.equal(f.count(), 90);
    assert.equal((await f.send('after-reopen')).accepted, true);
    assert.deepEqual(f.calls, ['failed', 'submit', 'submit']);
  });

  test(name + ': other backends keep their own policies', async t => {
    const f = await fixture(t, Hub, 'claude');
    await f.configure(1, 2);
    assert.equal(f.count(), undefined);
    f.start(); f.emit(...replies(100)); await tick(); f.end(); await tick();
    assert.deepEqual(f.calls, []);
  });
}

test('first resume of an older Codex thread counts only records after the last compaction', async t => {
  const root = mkdtempSync(join(tmpdir(), 'agent-compact-log-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const dir = join(root, 'sessions', '2026', '12', '25');
  mkdirSync(dir, { recursive: true });
  const sessionId = '01a2ad1a-5aba-7000-8000-000000000000';
  const record = JSON.stringify({ type: 'token_usage_record' });
  const rows = [...Array(95).fill(record), JSON.stringify({ type: 'compacted' }), ...Array(89).fill(record), '{'];
  writeFileSync(join(dir, 'rollout-test-' + sessionId + '.jsonl'), rows.join(String.fromCharCode(10)));
  const calls = [];
  const session = { ref: { sessionId }, status: 'idle', capabilities: { compact: { run: () => calls.push('compact') } } };
  const guard = new CodexCompaction({ key: 'codex/' + sessionId, session }, {
    dataRoot: root, current: () => true, publish: () => {},
  });
  await guard.restore({ CODEX_HOME: root });
  guard.check(); await tick(); assert.deepEqual(calls, []);
  guard.accept([usage(1)]); await tick(); await guard.pending;
  assert.deepEqual(calls, ['compact']);
});
