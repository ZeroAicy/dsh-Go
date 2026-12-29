import assert from 'node:assert/strict';
import { registerHooks } from 'node:module';
import { test } from 'node:test';

const bundle = new URL('../agent-host/lib/vendor/agent-backends/agent-backends.mjs', import.meta.url);
const hooks = registerHooks({
  load(url, context, next) {
    const result = next(url, context);
    if (url === bundle.href) result.source += '\nexport { createInputQueue, CodexRpcError };';
    return result;
  },
});
const { createInputQueue, CodexRpcError } = await import(bundle.href);
hooks.deregister();

function fixture(steer = async () => {}) {
  const pending = [], calls = [];
  const queue = createInputQueue({
    threadId: 'test', closed: () => false, ended: () => false, overrides: () => ({}), debug() {},
    emit: events => pending.push(...events.filter(event => event.type === 'pending.changed')),
    async call(method, params) {
      calls.push([method, params.clientUserMessageId]);
      if (method === 'turn/steer') await steer();
      return { turn: { id: 'next' } };
    },
  });
  const submit = (id, placement) => queue.submit({ clientMessageId: id, text: id }, placement);
  return { queue, pending, calls, submit };
}

test('Codex: a busy send announces the whole queue, then claims only the message taken', async () => {
  const { queue, pending, calls, submit } = fixture();
  queue.onTurnStarted('current');
  await submit('later', 'followup');
  const later = { id: 'later', text: 'later', placement: 'followup' };
  assert.deepEqual(pending.at(-1)?.items, [later]);
  await submit('insert', 'steer');
  assert.deepEqual(pending.at(-1)?.items, [{ id: 'insert', text: 'insert', placement: 'steer' }, later]);
  assert.deepEqual(calls, [['turn/steer', 'insert']]);
  assert.deepEqual(queue.claim('insert'), { type: 'pending.changed', items: [later], claimed: ['insert'] });
  queue.onTurnCompleted('current', false);
  assert.deepEqual(calls, [['turn/steer', 'insert'], ['turn/start', 'later']]);
  assert.deepEqual(queue.claim('later')?.items, []);
});

test('Codex: refused steering is displayed as a follow-up, not an insertion', async () => {
  const { queue, pending, calls, submit } = fixture(async () => { throw new CodexRpcError('busy', -32600); });
  queue.onTurnStarted('current');
  await submit('later', 'steer');
  assert.deepEqual(pending.at(-1)?.items, [{ id: 'later', text: 'later', placement: 'followup' }]);
  assert.deepEqual(calls, [['turn/steer', 'later']]);
});

test('Codex: interruption moves an unclaimed insertion to the next turn', async () => {
  const { queue, pending, submit } = fixture();
  queue.onTurnStarted('current');
  await submit('insert', 'steer');
  queue.onTurnCompleted('current', true);
  assert.deepEqual(pending.at(-1)?.items, [{ id: 'insert', text: 'insert', placement: 'followup' }]);
});

test('Codex: an insertion claimed before the receipt never reappears as pending', async () => {
  const { queue, pending, submit } = fixture(async () => { queue.claim('insert'); });
  queue.onTurnStarted('current');
  await submit('insert', 'steer');
  assert.deepEqual(pending, []);
});

test('Codex: an uncertain insertion is not queued or retried', async () => {
  const { queue, pending, calls, submit } = fixture(async () => { throw new Error('disconnected'); });
  queue.onTurnStarted('current');
  assert.equal((await submit('insert', 'steer')).accepted, false);
  assert.deepEqual(pending, [{ type: 'pending.changed', items: [], discarded: ['insert'] }]);
  queue.onTurnCompleted('current', false);
  assert.deepEqual(calls, [['turn/steer', 'insert']]);
});

test('Codex: idle input starts directly and is never shown as waiting', async () => {
  const { pending, calls, submit } = fixture();
  await submit('now', 'turn');
  assert.deepEqual(calls, [['turn/start', 'now']]);
  assert.deepEqual(pending, []);
});
