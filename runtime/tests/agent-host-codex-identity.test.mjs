// Inspect the real adapters' initialize messages without contacting a provider.
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

for (const dir of ['agent-host', 'bridge/dsh-go-bridge']) {
  const { codexBackend, closeAllCodexHubs, createAcpBackend } = await import(`../${dir}/lib/vendor/agent-backends/agent-backends.mjs`);

  function fixture(t) {
    const cwd = mkdtempSync(join(tmpdir(), 'codex-identity-'));
    const initialized = [], sessions = [];
    t.after(async () => {
      await Promise.all(sessions.map(session => session.dispose()));
      await closeAllCodexHubs();
      rmSync(cwd, { recursive: true, force: true });
    });
    const profile = { id: 'fixture', name: 'Local fixture', baseUrl: 'http://127.0.0.1:1/v1', tokenRef: 'fixture' };
    const host = { cwd, appVersion: '2.3.3', locale: () => 'en', debug() {}, warn() {}, tokenStore: { read: () => 'local-fixture-key' } };
    async function open(id, { version = '0.180.0', clientInfo } = {}) {
      const session = await codexBackend.open({ kind: 'resume', sessionId: id, cwd }, host, {
        executable: { path: join(cwd, 'mock-codex'), version },
        clientInfo, env: { HOME: cwd, CODEX_HOME: cwd },
        channels: { read: () => ({ active: profile.id, channels: [profile] }) },
        hubDeps: { transportFactory({ onLine }) {
          return {
            write(line) {
              const { id, method, params } = JSON.parse(line);
              if (id === undefined) return;
              if (method === 'initialize') initialized.push(params.clientInfo);
              const thread = { id: params?.threadId, cwd, status: { type: 'idle' } };
              const result = method === 'initialize' ? { codexHome: cwd }
                : method === 'thread/read' ? { thread }
                  : method === 'thread/resume' ? { thread, model: 'fixture-model', initialTurnsPage: { data: [] } }
                    : method === 'config/read' ? { config: {} } : {};
              queueMicrotask(() => onLine(JSON.stringify({ id, result })));
            },
            async close() {},
          };
        } },
      });
      sessions.push(session);
      return session;
    }
    return { initialized, open };
  }

  test(`${dir}: Codex identifies its own backend and executable version, including after an upgrade`, async t => {
    const { initialized, open } = fixture(t);
    await open('first');
    await open('second', { version: '0.181.0' });
    assert.deepEqual(initialized, [
      { name: 'codex-tui', title: 'Codex CLI', version: '0.180.0' },
      { name: 'codex-tui', title: 'Codex CLI', version: '0.181.0' },
    ]);
  });

  test(`${dir}: caller identities remain distinct when sharing the same Codex executable`, async t => {
    const { initialized, open } = fixture(t);
    const one = { name: 'editor-one', title: 'Editor One', version: '1.0.0' };
    const two = { name: 'editor-two', title: 'Editor Two', version: '2.0.0' };
    await open('one', { clientInfo: one });
    await open('two', { clientInfo: two });
    await open('one-again', { clientInfo: one });
    assert.deepEqual(initialized, [one, two]);
  });

  test(`${dir}: an ACP backend keeps its own handshake identity`, async t => {
    const cwd = mkdtempSync(join(tmpdir(), 'acp-identity-'));
    const script = join(cwd, 'peer.cjs');
    const capture = join(cwd, 'client.json');
    writeFileSync(script, `
      const fs = require('node:fs');
      require('node:readline').createInterface({ input: process.stdin }).on('line', line => {
        const { id, method, params } = JSON.parse(line);
        if (id === undefined) return;
        if (method === 'initialize') fs.writeFileSync(process.argv[2], JSON.stringify(params.clientInfo));
        const result = method === 'initialize' ? { protocolVersion: 1, agentCapabilities: { loadSession: true } } : {};
        console.log(JSON.stringify({ jsonrpc: '2.0', id, result }));
      });
    `);
    t.after(() => rmSync(cwd, { recursive: true, force: true }));
    const backend = createAcpBackend({ key: 'custom', label: 'Custom', command: process.execPath, args: [script, capture] });
    const session = await backend.open({ kind: 'resume', sessionId: 'saved', cwd }, {
      cwd, dataDir: cwd, appVersion: '2.3.3', debug() {}, warn() {}, locale: () => 'en',
    });
    try {
      assert.deepEqual(JSON.parse(readFileSync(capture, 'utf8')), { name: 'dsh-agent-backends', version: '2.3.3' });
    } finally {
      await session.dispose();
    }
  });
}
