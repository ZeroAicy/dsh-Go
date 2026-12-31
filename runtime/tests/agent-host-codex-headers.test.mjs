// Preserve Codex wire semantics without forwarding loopback credentials or
// applying Responses-only feature negotiation to translated protocols.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';

const identity = {
  'user-agent': 'dsh-tui/0.180.0 (Linux; aarch64) terminal (dsh-tui; test)',
  originator: 'dsh-tui',
  accept: 'text/event-stream',
};
const responsesHeaders = {
  'thread-id': 'thread-test',
  'x-client-request-id': 'request-test',
  'x-codex-beta-features': 'remote_compaction_v2',
  'x-codex-exclude': 'tools,usage.attribution',
  'x-codex-exclude-stream-fields': 'delta.sequence_number,reasoning.added.encrypted_content',
  'x-codex-turn-metadata': JSON.stringify({ thread_id: 'thread-test', turn_id: 'turn-test' }),
  'x-codex-window-id': 'thread-test:0',
};

for (const dir of ['agent-host', 'bridge/dsh-go-bridge']) {
  const { createChannelGateway } = await import('../' + dir + '/lib/agents/gateway.js');

  async function fixture(t) {
    const seen = [];
    const server = createServer(async (req, res) => {
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      seen.push({ path: req.url, headers: req.headers, body: Buffer.concat(chunks).toString() });
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(req.method === 'GET'
        ? { data: [{ id: 'mock-model' }] }
        : { id: 'mock-response', output: [], choices: [{ message: { role: 'assistant', content: 'ok' } }] }));
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    t.after(() => new Promise(resolve => { server.close(resolve); server.closeAllConnections(); }));
    const url = 'http://127.0.0.1:' + server.address().port + '/v1';
    const channel = { id: 'mock', endpoints: { responses: url }, models: ['mock-model'] };
    const gw = createChannelGateway({ resolveRoute: () => ({
      backendId: 'codex', nativeProtocol: 'responses', token: 'mock-upstream-key', channel, fallbacks: [],
    }) });
    t.after(() => gw.close());
    await gw.ensureStarted();
    const endpoint = gw.endpointFor('codex');
    const raw = ' { "model": "mock-model", "input": "hello", "stream": false, "prompt_cache_key": "cache-test" } ';
    const send = async (path = '/responses', headers = {}) => {
      const response = await fetch(endpoint.v1Url + path, {
        method: path === '/models' ? 'GET' : 'POST',
        headers: {
          authorization: 'Bearer ' + endpoint.token,
          'content-type': 'application/json',
          ...identity, ...responsesHeaders, ...headers,
        },
        ...(path === '/models' ? {} : { body: raw }),
      });
      assert.equal(response.status, 200);
      await response.text();
      return seen.at(-1);
    };
    return { channel, send, raw };
  }

  test(dir + ': Codex Responses preserves headers and raw JSON with upstream-owned authentication', async t => {
    const { send, raw } = await fixture(t);
    const request = await send('/responses', {
      cookie: 'local-cookie', 'x-private': 'local-only', 'x-api-key': 'local-key',
      'proxy-authorization': 'Basic local-proxy', 'x-codex-private-key': 'local-only',
    });
    assert.equal(request.path, '/v1/responses');
    assert.equal(request.body, raw);
    for (const [name, value] of Object.entries({ ...identity, ...responsesHeaders })) {
      assert.equal(request.headers[name], value, name);
    }
    assert.equal(request.headers.authorization, 'Bearer mock-upstream-key');
    assert.equal(request.headers['session-id'], 'cache-test');
    for (const name of ['cookie', 'x-private', 'x-api-key', 'proxy-authorization', 'x-codex-private-key']) {
      assert.equal(request.headers[name], undefined, name);
    }
  });

  test(dir + ': Codex model listing retains its requested representation and client identity', async t => {
    const { send } = await fixture(t);
    const request = await send('/models', { accept: 'application/json' });
    assert.equal(request.path, '/v1/models');
    assert.equal(request.headers.accept, 'application/json');
    assert.equal(request.headers.originator, identity.originator);
    assert.equal(request.headers['user-agent'], identity['user-agent']);
    assert.equal(request.headers.authorization, 'Bearer mock-upstream-key');
  });

  test(dir + ': translating Codex to Chat omits Responses feature negotiation', async t => {
    const { channel, send } = await fixture(t);
    channel.endpoints = { openai: channel.endpoints.responses };
    const request = await send();
    assert.equal(request.path, '/v1/chat/completions');
    for (const [name, value] of Object.entries(identity)) assert.equal(request.headers[name], value, name);
    for (const name of Object.keys(responsesHeaders)) assert.equal(request.headers[name], undefined, name);
  });

  test(dir + ': explicit channel headers override the original Codex headers', async t => {
    const { channel, send } = await fixture(t);
    channel.headers = { Accept: 'application/json', Originator: 'configured-client', 'X-Codex-Beta-Features': 'configured-beta' };
    const request = await send();
    assert.equal(request.headers.accept, 'application/json');
    assert.equal(request.headers.originator, 'configured-client');
    assert.equal(request.headers['x-codex-beta-features'], 'configured-beta');
  });
}
