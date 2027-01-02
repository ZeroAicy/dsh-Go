// Codex can sample many times inside one turn. Only the host sees the full
// live stream when a phone detaches or more than one client is watching.
import { createHash } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { mkdir, readFile, readdir, rename, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { createInterface } from 'node:readline';
import { AgentError } from './errors.js';
import { DEFAULT_CODEX_COMPACTION } from './session-settings.js';

async function repliesInFile(path) {
  let count = 0;
  const lines = createInterface({ input: createReadStream(path), crlfDelay: Infinity });
  for await (const line of lines) {
    if (!line.includes('token_usage_record') && !line.includes('compacted')) continue;
    let row;
    try { row = JSON.parse(line); } catch { continue; } // An unfinished last line is not a reply.
    if (row.type === 'compacted') count = 0;
    if (row.type === 'token_usage_record') count++;
  }
  return count;
}

// Older sessions have no checkpoint and Codex transcript replay omits usage.
// A UUIDv7 embeds the creation time. Check adjacent dates for local time zones.
async function previousReplies(id, home) {
  if (!/^[a-f0-9]{8}-[a-f0-9]{4}-7[a-f0-9]{3}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(id)) return 0;
  const born = Number.parseInt(id.slice(0, 13).replace('-', ''), 16);
  for (const offset of [0, -1, 1]) {
    const date = new Date(born + offset * 86400000).toISOString().slice(0, 10);
    const dir = join(home, 'sessions', ...date.split('-'));
    let files;
    try { files = await readdir(dir); } catch (error) {
      if (error.code === 'ENOENT') continue;
      throw error;
    }
    const name = files.find(file => file.endsWith('-' + id + '.jsonl'));
    if (!name) continue;
    return repliesInFile(join(dir, name));
  }
  return 0;
}

export class CodexCompaction {
  #live;
  #current;
  #cancel;
  #resume;
  #continuation;
  #publish;
  #en;
  #file;
  #writes = Promise.resolve();
  #policy = DEFAULT_CODEX_COMPACTION;
  #count = 0;
  #seq = -1;
  #children = new Map();
  #scheduled = false;
  #stopping = false;
  #request;
  #compacting = false;
  #failed = false;
  #warned = false;

  constructor(live, { current, cancel, resume, publish, locale, dataRoot }) {
    this.#live = live;
    this.#current = current;
    this.#cancel = cancel;
    this.#resume = resume;
    this.#publish = publish;
    this.#en = locale === 'en';
    const id = createHash('sha256').update(live.key).digest('hex');
    this.#file = join(dataRoot, 'codex-replies', id + '.json');
  }

  async restore(env, source) {
    try {
      const saved = JSON.parse(await readFile(this.#file, 'utf8'));
      if (!Number.isSafeInteger(saved.count) || saved.count < 0) throw new Error('Invalid Codex reply count');
      this.#children = new Map(saved.children);
      this.#count = saved.count;
      this.#failed = saved.failed === true;
      return;
    } catch (error) {
      if (error.code !== 'ENOENT') this.#storageWarning();
    }
    try {
      const home = source?.home || env?.CODEX_HOME || process.env.CODEX_HOME || join(homedir(), '.codex');
      this.#count = source?.path && !source.path.endsWith('.zst')
        ? await repliesInFile(source.path)
        : await previousReplies(this.#live.session.ref.sessionId, home);
    } catch { this.#storageWarning(); }
  }

  get count() { return this.#count; }
  get #due() { return this.#policy.enabled && this.#count >= this.#policy.compactAt; }
  get pending() { return this.#writes; }
  get reserved() { return !!this.#continuation || this.busy || (this.#scheduled && this.#due); }
  get busy() { return this.#request !== undefined || this.#compacting || this.#stopping; }

  configure(policy) {
    const { enabled, compactAt, stopAt, forceStop, autoResume } = this.#policy;
    if (!policy.enabled || !policy.autoResume || compactAt !== policy.compactAt) this.cancelResume();
    this.#policy = policy;
    // A failed attempt pauses automatic retries across reopen. An explicit policy
    // change may release it, but cannot retract an RPC already in flight.
    const changed = enabled !== policy.enabled || compactAt !== policy.compactAt || stopAt !== policy.stopAt || forceStop !== policy.forceStop || autoResume !== policy.autoResume;
    if (this.#failed && (!this.#due || (changed && this.#current()))) {
      this.#failed = false;
      this.#save();
    }
    if (!changed || !this.#current()) return;
    if (this.#due && this.#live.activeTurn && !this.busy) this.#warn();
    this.check();
  }

  #warn() {
    const { stopAt, forceStop } = this.#policy;
    if (this.#policy.autoResume) return this.#notice(
      'Codex will stop this turn, compact, then send “Continue” in a new turn.',
      '即将停止当前回合，压缩成功后会在新回合发送“继续”。',
    );
    if (!forceStop) return this.#notice('Codex will compact after this turn.', 'Codex 将在本回合结束后压缩上下文。');
    this.#notice(
      `Codex will compact after this turn. At ${stopAt} replies it will stop the turn first.`,
      `Codex 将在本回合结束后压缩上下文。若达到 ${stopAt} 次回复，将先停止当前回合。`,
    );
  }

  #storageWarning() {
    if (this.#warned) return;
    this.#warned = true;
    setImmediate(() => this.#notice('Codex reply count may be lost on reopen.', '重新打开会话时可能无法恢复 Codex 回复计数。'));
  }

  #save() {
    const data = JSON.stringify({ count: this.#count, children: [...this.#children], failed: this.#failed });
    this.#writes = this.#writes.then(async () => {
      await mkdir(dirname(this.#file), { recursive: true });
      const tmp = this.#file + '.' + this.#live.instanceId + '.tmp';
      await writeFile(tmp, data, { mode: 0o600 });
      await rename(tmp, this.#file);
    }).catch(() => this.#storageWarning());
  }

  #notice(en, zh, level = 'warning') {
    this.#publish([{ type: 'notice', level, text: this.#en ? en : zh }]);
  }

  refusal() {
    // Only reserve input for an actual stop/compaction or its scheduled idle check.
    // A failed attempt keeps the count but must not lock out the next user turn.
    if (this.busy || (this.#scheduled && this.#due && !this.#failed && !this.#live.activeTurn && this.#live.session.status === 'idle')) {
      return this.#en ? 'Wait for Codex to finish compacting.' : '请等待 Codex 完成上下文压缩。';
    }
  }

  // The RPC acknowledges only the start. A failed compaction can end the
  // turn without a compaction.end, leaving the client's progress strip open.
  async compact(automatic = false) {
    if (this.busy) throw new AgentError('compact-pending', this.refusal());
    if (this.#live.activeTurn || this.#live.cancellation || this.#live.session.status !== 'idle') {
      throw new AgentError('session-busy', this.#en ? 'Finish or stop the turn first.' : '请先结束或停止当前回合。');
    }
    if (!automatic || !this.#continuation?.interrupted) this.cancelResume();
    const request = { automatic };
    this.#request = request;
    try { await this.#live.session.capabilities.compact.run(); }
    catch (error) {
      if (this.#current() && this.#request === request) this.#failure();
      throw error;
    }
  }

  cancelResume() { this.#continuation = undefined; }

  #failure() {
    this.cancelResume();
    this.#request = undefined;
    this.#failed = this.#due;
    this.#save();
    if (this.#compacting) {
      this.#compacting = false;
      this.#publish([{ type: 'compaction.end', ok: false, contextReplaced: false, time: Date.now() }]);
    }
    this.#notice('Codex compaction failed. You can keep chatting or retry with /compact.', 'Codex 压缩失败，计数已保留。可继续发送消息，或用 /compact 重试。', 'error');
  }

  accept(batch) {
    const before = this.#count;
    let replaced = false;
    for (const [index, event] of batch.entries()) {
      const next = this.#continuation;
      if (next && event.parentCallId === undefined) {
        if (event.type === 'turn.start') {
          const compacting = this.#request?.automatic || (next.replaced && event.origin === 'system');
          if (compacting && event.origin !== 'user' && next.compactTurn === undefined) next.compactTurn = event.turn;
          else this.cancelResume();
        } else if (event.type === 'turn.end' && next.replaced) {
          if (event.reason?.kind !== 'completed') this.cancelResume();
        } else if (event.type === 'turn.end' && event.turn === next.turn) {
          if (event.reason?.kind === 'interrupted') next.interrupted = true;
          else this.cancelResume();
        } else if (event.type === 'pending.changed' && event.items.length) this.cancelResume();
      }
      if (event.type === 'compaction.start' && event.parentCallId === undefined) {
        this.#compacting = true;
        if (this.#request?.automatic) batch[index] = { ...event, trigger: 'auto' };
      } else if (event.type === 'compaction.end' && event.parentCallId === undefined) {
        this.#compacting = false;
        if (event.ok && event.contextReplaced) {
          if (this.#request?.automatic && this.#continuation) this.#continuation.replaced = true;
          else if (!this.#continuation?.replaced) this.cancelResume();
          this.#request = undefined;
          this.#failed = false;
          this.#stopping = false;
          this.#count = 0;
          this.#children.clear();
          replaced = true;
        } else this.#failure();
      } else if (event.type === 'turn.end' && event.parentCallId === undefined && (this.#compacting || this.#request)) {
        this.#failure();
      } else if (event.type === 'usage' && event.seq > this.#seq) {
        this.#seq = event.seq;
        if (!this.#compacting && !this.#request) this.#count++;
      } else if (event.type === 'subagent.progress' && event.usage?.total > (this.#children.get(event.agentId) ?? 0)) {
        this.#children.set(event.agentId, event.usage.total);
        if (!this.#compacting && !this.#request) this.#count++;
      }
    }
    if (replaced || this.#count !== before) {
      this.#save();
      if (before < this.#policy.compactAt && this.#due && this.#live.activeTurn) this.#warn();
    }
    this.check();
  }

  check() {
    if (this.#scheduled || (!this.#due && !this.#continuation?.replaced) || this.busy || this.#failed) return;
    this.#scheduled = true;
    // Let the adapter finish turn bookkeeping and drain pending input before
    // checking idle. The idle notification alone can precede turn.end.
    setImmediate(() => {
      this.#scheduled = false;
      const live = this.#live;
      if (!this.#current() || live.cancellation || this.busy || this.#failed) return;
      if (this.#continuation?.replaced && !live.activeTurn && live.session.status === 'idle') {
        this.cancelResume();
        const failed = () => this.#notice('Could not confirm continuation. Check the chat before continuing.', '未确认续跑，请检查会话后再继续。', 'error');
        void this.#resume(this.#en ? 'Continue' : '继续').then(result => {
          if (!result.accepted) failed();
        }, failed);
        return;
      }
      if (!this.#due) return;
      if (!live.activeTurn && live.session.status === 'idle') {
        void this.compact(true).catch(() => {}); // compact publishes the failure.
      } else if (live.activeTurn && live.session.status !== 'idle' &&
          (this.#policy.autoResume ? live.session.status === 'running' : this.#policy.forceStop && this.#count >= this.#policy.stopAt)) {
        if (this.#policy.autoResume) this.#continuation = { turn: live.activeTurn.turn };
        this.#stopping = true;
        const target = { instanceId: live.instanceId, turnToken: live.activeTurn.turnToken };
        void this.#cancel(target).then(receipt => {
          this.#stopping = false;
          if (!this.#current()) return;
          if (receipt.outcome !== 'confirmed' || receipt.stillQueued?.length) this.cancelResume();
          if (receipt.outcome !== 'confirmed' && receipt.outcome !== 'skipped') throw new Error(receipt.outcome);
          this.check();
        }).catch(() => {
          this.cancelResume();
          this.#stopping = false;
          if (!this.#current()) return;
          this.#failed = this.#due;
          this.#save();
          this.#notice('Could not confirm the stop. Stop the turn and run /compact.', '未确认 Codex 已停止，请手动停止后执行 /compact。', 'error');
        });
      }
    });
  }
}
