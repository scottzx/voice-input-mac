import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';

export const BUNDLE_ID = 'work.1agents.VoiceInputMac';

export function defaultDiscoveryPath() {
  if (process.env.VOICE_INPUT_MAC_BRIDGE_FILE) {
    return process.env.VOICE_INPUT_MAC_BRIDGE_FILE;
  }
  return join(homedir(), 'Library', 'Application Support', 'VoiceInputMac', 'bridge.json');
}

export function defaultAppCandidates() {
  const candidates = [];
  if (process.env.VOICE_INPUT_MAC_APP) candidates.push(process.env.VOICE_INPUT_MAC_APP);
  candidates.push(
    join(homedir(), 'Applications', 'VoiceInputMac.app'),
    '/Applications/VoiceInputMac.app',
  );
  return candidates;
}

export async function readDiscovery(filePath = defaultDiscoveryPath()) {
  let raw;
  try {
    raw = await readFile(filePath, 'utf8');
  } catch {
    return null;
  }
  try {
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== 'object') return null;
    const port = Number(parsed.port);
    const token = typeof parsed.token === 'string' ? parsed.token : '';
    if (!Number.isInteger(port) || port < 1 || port > 65535 || !token) return null;
    return { port, token, pid: parsed.pid ?? null, version: parsed.version ?? 1 };
  } catch {
    return null;
  }
}

function combineSignals(signal, timeoutMs) {
  const signals = [];
  if (timeoutMs > 0) signals.push(AbortSignal.timeout(timeoutMs));
  if (signal) signals.push(signal);
  if (signals.length === 0) return undefined;
  if (signals.length === 1) return signals[0];
  return AbortSignal.any(signals);
}

export async function bridgeRequest(discovery, method, pathAndQuery, body, { signal, timeoutMs = 5000 } = {}) {
  const headers = {
    Authorization: `Bearer ${discovery.token}`,
    Accept: 'application/json',
  };
  const init = {
    method,
    headers,
    signal: combineSignals(signal, timeoutMs),
  };
  if (body !== undefined) {
    headers['Content-Type'] = 'application/json';
    init.body = JSON.stringify(body);
  }
  const response = await fetch(`http://127.0.0.1:${discovery.port}${pathAndQuery}`, init);
  const text = await response.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    json = null;
  }
  if (!response.ok) {
    const message = json?.error || `VoiceInputMac 桥接返回 HTTP ${response.status}`;
    const err = new Error(message);
    err.status = response.status;
    err.code = response.status === 401 ? 'UNAUTHORIZED' : 'BRIDGE_HTTP_ERROR';
    throw err;
  }
  return json ?? { ok: true };
}

function runOpen(args) {
  return new Promise((resolve) => {
    const child = spawn('/usr/bin/open', args, { stdio: 'ignore' });
    child.on('error', () => resolve(false));
    child.on('exit', (code) => resolve(code === 0));
  });
}

export async function launchVoiceInputMac(candidates = defaultAppCandidates()) {
  for (const appPath of candidates) {
    if (appPath && existsSync(appPath)) {
      if (await runOpen(['-g', '-a', appPath])) return true;
    }
  }
  if (await runOpen(['-g', '-b', BUNDLE_ID])) return true;
  return await runOpen(['-g', '-a', 'VoiceInputMac']);
}

function sleep(ms, signal) {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(signal.reason ?? new Error('Aborted'));
      return;
    }
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', onAbort);
      resolve();
    }, ms);
    const onAbort = () => {
      clearTimeout(timer);
      reject(signal.reason ?? new Error('Aborted'));
    };
    signal?.addEventListener('abort', onAbort, { once: true });
  });
}

export function createBridgeClient({
  discoveryPath = defaultDiscoveryPath(),
  launcher = launchVoiceInputMac,
  launchWaitMs = 6000,
  pollIntervalMs = 200,
} = {}) {
  let cachedDiscovery = null;

  async function probe(signal) {
    const info = await readDiscovery(discoveryPath);
    if (!info) return null;
    try {
      const health = await bridgeRequest(info, 'GET', '/v1/health', undefined, { signal, timeoutMs: 1500 });
      if (health && health.ok) {
        cachedDiscovery = info;
        return { discovery: info, health };
      }
    } catch {
      // Stale discovery file or restarting app.
    }
    return null;
  }

  async function ensureReady({ autoLaunch = true, signal } = {}) {
    const immediate = await probe(signal);
    if (immediate) return { ok: true, ...immediate };
    if (!autoLaunch) {
      return {
        ok: false,
        error: {
          code: 'APP_NOT_RUNNING',
          message: 'VoiceInputMac 未运行。请先启动 VoiceInputMac.app。',
        },
      };
    }

    const launched = await launcher();
    if (!launched) {
      return {
        ok: false,
        error: {
          code: 'APP_NOT_FOUND',
          message: '未找到 VoiceInputMac.app。请先安装到 ~/Applications 或 /Applications。',
        },
      };
    }

    const deadline = Date.now() + launchWaitMs;
    while (Date.now() < deadline) {
      if (signal?.aborted) {
        return { ok: false, error: { code: 'ABORTED', message: '已取消' } };
      }
      const found = await probe(signal);
      if (found) return { ok: true, ...found };
      try {
        await sleep(pollIntervalMs, signal);
      } catch {
        return { ok: false, error: { code: 'ABORTED', message: '已取消' } };
      }
    }

    return {
      ok: false,
      error: {
        code: 'BRIDGE_TIMEOUT',
        message: 'VoiceInputMac 已尝试启动，但未能在超时内建立本机桥接。请确认已升级到支持 DSH 桥接的版本。',
      },
    };
  }

  async function resolveDiscovery(signal, { autoLaunch = false } = {}) {
    if (cachedDiscovery) {
      const fresh = await readDiscovery(discoveryPath);
      if (fresh && fresh.port === cachedDiscovery.port && fresh.token === cachedDiscovery.token) {
        return { ok: true, discovery: cachedDiscovery };
      }
      cachedDiscovery = fresh;
      if (cachedDiscovery) return { ok: true, discovery: cachedDiscovery };
    }
    const ready = await ensureReady({ autoLaunch, signal });
    if (!ready.ok) return ready;
    return { ok: true, discovery: ready.discovery };
  }

  return {
    async health(input, signal) {
      const ready = await ensureReady({ autoLaunch: input?.autoLaunch === true, signal });
      if (!ready.ok) return ready;
      return { ok: true, health: ready.health };
    },

    async start(input, signal) {
      const ready = await ensureReady({ autoLaunch: true, signal });
      if (!ready.ok) return ready;
      try {
        const res = await bridgeRequest(
          ready.discovery,
          'POST',
          '/v1/dictation/start',
          {
            clientId: input?.clientId ?? 'dsh-web',
            audioSource: input?.audioSource === 'client' ? 'client' : 'mac',
          },
          { signal, timeoutMs: 8000 },
        );
        if (!res.ok) {
          return { ok: false, error: { code: 'START_FAILED', message: res.error || '启动听写失败' } };
        }
        return { ok: true, sessionId: res.sessionId, seq: res.seq ?? 0, health: ready.health };
      } catch (error) {
        cachedDiscovery = null;
        return {
          ok: false,
          error: {
            code: error?.code || 'START_FAILED',
            message: error instanceof Error ? error.message : String(error),
          },
        };
      }
    },

    async pushAudio(input, signal) {
      const resolved = await resolveDiscovery(signal, { autoLaunch: false });
      if (!resolved.ok) return resolved;
      try {
        return await bridgeRequest(
          resolved.discovery,
          'POST',
          '/v1/dictation/audio',
          {
            sessionId: String(input?.sessionId ?? ''),
            pcm16Base64: String(input?.pcm16Base64 ?? ''),
          },
          { signal, timeoutMs: 5000 },
        );
      } catch (error) {
        return {
          ok: false,
          error: {
            code: error?.code || 'AUDIO_FAILED',
            message: error instanceof Error ? error.message : String(error),
          },
        };
      }
    },

    async stop(input, signal) {
      const resolved = await resolveDiscovery(signal, { autoLaunch: false });
      if (!resolved.ok) return { ok: true };
      try {
        return await bridgeRequest(
          resolved.discovery,
          'POST',
          '/v1/dictation/stop',
          { sessionId: input?.sessionId ?? '' },
          { signal, timeoutMs: 5000 },
        );
      } catch (error) {
        return {
          ok: false,
          error: { code: 'STOP_FAILED', message: error instanceof Error ? error.message : String(error) },
        };
      }
    },

    async cancel(input, signal) {
      const resolved = await resolveDiscovery(signal, { autoLaunch: false });
      if (!resolved.ok) return { ok: true };
      try {
        return await bridgeRequest(
          resolved.discovery,
          'POST',
          '/v1/dictation/cancel',
          { sessionId: input?.sessionId ?? '' },
          { signal, timeoutMs: 5000 },
        );
      } catch (error) {
        return {
          ok: false,
          error: { code: 'CANCEL_FAILED', message: error instanceof Error ? error.message : String(error) },
        };
      }
    },

    async poll(input, signal) {
      const resolved = await resolveDiscovery(signal, { autoLaunch: false });
      if (!resolved.ok) return resolved;
      const sessionId = encodeURIComponent(String(input?.sessionId ?? ''));
      const after = encodeURIComponent(String(input?.after ?? 0));
      const waitMs = Math.min(Math.max(Number(input?.waitMs ?? 12000) || 12000, 100), 20000);
      try {
        return await bridgeRequest(
          resolved.discovery,
          'GET',
          `/v1/events?sessionId=${sessionId}&after=${after}&waitMs=${waitMs}`,
          undefined,
          { signal, timeoutMs: waitMs + 5000 },
        );
      } catch (error) {
        if (signal?.aborted) {
          return { ok: false, error: { code: 'ABORTED', message: '已取消' } };
        }
        cachedDiscovery = null;
        return {
          ok: false,
          error: {
            code: error?.code || 'POLL_FAILED',
            message: error instanceof Error ? error.message : String(error),
          },
        };
      }
    },

    async setDevice(input, signal) {
      const ready = await ensureReady({ autoLaunch: true, signal });
      if (!ready.ok) return ready;
      try {
        return await bridgeRequest(
          ready.discovery,
          'POST',
          '/v1/device',
          { uid: String(input?.uid ?? '') },
          { signal, timeoutMs: 5000 },
        );
      } catch (error) {
        return {
          ok: false,
          error: { code: 'DEVICE_FAILED', message: error instanceof Error ? error.message : String(error) },
        };
      }
    },

    async openSettings(_input, signal) {
      const ready = await ensureReady({ autoLaunch: true, signal });
      if (!ready.ok) return ready;
      try {
        return await bridgeRequest(
          ready.discovery,
          'POST',
          '/v1/settings/open',
          {},
          { signal, timeoutMs: 5000 },
        );
      } catch (error) {
        return {
          ok: false,
          error: { code: 'SETTINGS_FAILED', message: error instanceof Error ? error.message : String(error) },
        };
      }
    },
  };
}
