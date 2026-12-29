// Serialized settings writes become visible only after the saved file is replaced.
import { randomUUID } from 'node:crypto';
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { AgentError } from './errors.js';

export const DEFAULT_CODEX_COMPACTION = Object.freeze({ enabled: true, compactAt: 90, stopAt: 95, forceStop: false, autoResume: false, tokenLimit: null });

function codexPolicy(value, previous = DEFAULT_CODEX_COMPACTION) {
  const { enabled, compactAt, stopAt, forceStop = previous.forceStop, autoResume = previous.autoResume, tokenLimit = previous.tokenLimit } = value ?? {};
  if (typeof enabled !== 'boolean' || !Number.isSafeInteger(compactAt) || !Number.isSafeInteger(stopAt) ||
      compactAt < 1 || stopAt <= compactAt) {
    throw new AgentError('bad-request', 'codexCompaction requires a boolean enabled and positive integers compactAt < stopAt');
  }
  if (typeof forceStop !== 'boolean' || typeof autoResume !== 'boolean' || (tokenLimit !== null && (!Number.isSafeInteger(tokenLimit) || tokenLimit < 1))) {
    throw new AgentError('bad-request', 'forceStop and autoResume must be boolean and tokenLimit must be null or a positive safe integer');
  }
  return Object.freeze({ enabled, compactAt, stopAt, forceStop, autoResume, tokenLimit });
}

export class SessionSettings {
  #file;
  #defaults;
  #value;
  #pending = Promise.resolve();

  constructor(dataRoot, defaults) {
    this.#file = join(dataRoot, 'session-settings.json');
    this.#defaults = { ...defaults, codexCompaction: DEFAULT_CODEX_COMPACTION };
  }

  get pending() { return this.#pending; }

  get codexCompaction() { return this.#value.codexCompaction; }

  update({ idleMinutes, maxLive, scanWsl, codexCompaction } = {}) {
    const result = this.#pending.then(async () => {
      if (this.#value === undefined) {
        try {
          const saved = JSON.parse(await readFile(this.#file, 'utf8'));
          if (saved.codexCompaction !== undefined) saved.codexCompaction = codexPolicy(saved.codexCompaction);
          this.#value = { ...this.#defaults, ...saved };
        } catch (error) {
          if (error.code !== 'ENOENT') throw error;
          this.#value = this.#defaults;
        }
      }
      const next = { ...this.#value };
      if (idleMinutes === undefined && maxLive === undefined && scanWsl === undefined && codexCompaction === undefined) return next;
      if (codexCompaction !== undefined) next.codexCompaction = codexPolicy(codexCompaction, next.codexCompaction);
      if (idleMinutes !== undefined) next.idleMinutes = idleMinutes;
      if (maxLive !== undefined) next.maxLive = maxLive;
      if (scanWsl !== undefined) next.scanWsl = scanWsl;
      await mkdir(dirname(this.#file), { recursive: true });
      const temporary = `${this.#file}.${randomUUID()}.tmp`;
      try {
        await writeFile(temporary, `${JSON.stringify(next)}\n`, { mode: 0o600 });
        await rename(temporary, this.#file);
      } catch (error) {
        await rm(temporary, { force: true });
        throw error;
      }
      this.#value = next;
      return { ...next };
    });
    this.#pending = result.catch(() => {});
    return result;
  }
}
