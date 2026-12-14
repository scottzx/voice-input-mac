// src/bridge.js
import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
var BUNDLE_ID = "work.1agents.VoiceInputMac";
function defaultDiscoveryPath() {
  if (process.env.VOICE_INPUT_MAC_BRIDGE_FILE) {
    return process.env.VOICE_INPUT_MAC_BRIDGE_FILE;
  }
  return join(homedir(), "Library", "Application Support", "VoiceInputMac", "bridge.json");
}
function defaultAppCandidates() {
  const candidates = [];
  if (process.env.VOICE_INPUT_MAC_APP) candidates.push(process.env.VOICE_INPUT_MAC_APP);
  candidates.push(
    join(homedir(), "Applications", "VoiceInputMac.app"),
    "/Applications/VoiceInputMac.app"
  );
  return candidates;
}
async function readDiscovery(filePath = defaultDiscoveryPath()) {
  let raw;
  try {
    raw = await readFile(filePath, "utf8");
  } catch {
    return null;
  }
  try {
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object") return null;
    const port = Number(parsed.port);
    const token = typeof parsed.token === "string" ? parsed.token : "";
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
  if (signals.length === 0) return void 0;
  if (signals.length === 1) return signals[0];
  return AbortSignal.any(signals);
}
async function bridgeRequest(discovery, method, pathAndQuery, body, { signal, timeoutMs = 5e3 } = {}) {
  const headers = {
    Authorization: `Bearer ${discovery.token}`,
    Accept: "application/json"
  };
  const init = {
    method,
    headers,
    signal: combineSignals(signal, timeoutMs)
  };
  if (body !== void 0) {
    headers["Content-Type"] = "application/json";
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
    const message = json?.error || `VoiceInputMac \u6865\u63A5\u8FD4\u56DE HTTP ${response.status}`;
    const err = new Error(message);
    err.status = response.status;
    err.code = response.status === 401 ? "UNAUTHORIZED" : "BRIDGE_HTTP_ERROR";
    throw err;
  }
  return json ?? { ok: true };
}
function runOpen(args) {
  return new Promise((resolve) => {
    const child = spawn("/usr/bin/open", args, { stdio: "ignore" });
    child.on("error", () => resolve(false));
    child.on("exit", (code) => resolve(code === 0));
  });
}
async function launchVoiceInputMac(candidates = defaultAppCandidates()) {
  for (const appPath of candidates) {
    if (appPath && existsSync(appPath)) {
      if (await runOpen(["-g", "-a", appPath])) return true;
    }
  }
  if (await runOpen(["-g", "-b", BUNDLE_ID])) return true;
  return await runOpen(["-g", "-a", "VoiceInputMac"]);
}
function sleep(ms, signal) {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(signal.reason ?? new Error("Aborted"));
      return;
    }
    const timer = setTimeout(() => {
      signal?.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    const onAbort = () => {
      clearTimeout(timer);
      reject(signal.reason ?? new Error("Aborted"));
    };
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}
function createBridgeClient({
  discoveryPath = defaultDiscoveryPath(),
  launcher = launchVoiceInputMac,
  launchWaitMs = 6e3,
  pollIntervalMs = 200
} = {}) {
  let cachedDiscovery = null;
  async function probe(signal) {
    const info = await readDiscovery(discoveryPath);
    if (!info) return null;
    try {
      const health = await bridgeRequest(info, "GET", "/v1/health", void 0, { signal, timeoutMs: 1500 });
      if (health && health.ok) {
        cachedDiscovery = info;
        return { discovery: info, health };
      }
    } catch {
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
          code: "APP_NOT_RUNNING",
          message: "VoiceInputMac \u672A\u8FD0\u884C\u3002\u8BF7\u5148\u542F\u52A8 VoiceInputMac.app\u3002"
        }
      };
    }
    const launched = await launcher();
    if (!launched) {
      return {
        ok: false,
        error: {
          code: "APP_NOT_FOUND",
          message: "\u672A\u627E\u5230 VoiceInputMac.app\u3002\u8BF7\u5148\u5B89\u88C5\u5230 ~/Applications \u6216 /Applications\u3002"
        }
      };
    }
    const deadline = Date.now() + launchWaitMs;
    while (Date.now() < deadline) {
      if (signal?.aborted) {
        return { ok: false, error: { code: "ABORTED", message: "\u5DF2\u53D6\u6D88" } };
      }
      const found = await probe(signal);
      if (found) return { ok: true, ...found };
      try {
        await sleep(pollIntervalMs, signal);
      } catch {
        return { ok: false, error: { code: "ABORTED", message: "\u5DF2\u53D6\u6D88" } };
      }
    }
    return {
      ok: false,
      error: {
        code: "BRIDGE_TIMEOUT",
        message: "VoiceInputMac \u5DF2\u5C1D\u8BD5\u542F\u52A8\uFF0C\u4F46\u672A\u80FD\u5728\u8D85\u65F6\u5185\u5EFA\u7ACB\u672C\u673A\u6865\u63A5\u3002\u8BF7\u786E\u8BA4\u5DF2\u5347\u7EA7\u5230\u652F\u6301 DSH \u6865\u63A5\u7684\u7248\u672C\u3002"
      }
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
          "POST",
          "/v1/dictation/start",
          {
            clientId: input?.clientId ?? "dsh-web",
            audioSource: input?.audioSource === "client" ? "client" : "mac"
          },
          { signal, timeoutMs: 8e3 }
        );
        if (!res.ok) {
          return { ok: false, error: { code: "START_FAILED", message: res.error || "\u542F\u52A8\u542C\u5199\u5931\u8D25" } };
        }
        return { ok: true, sessionId: res.sessionId, seq: res.seq ?? 0, health: ready.health };
      } catch (error) {
        cachedDiscovery = null;
        return {
          ok: false,
          error: {
            code: error?.code || "START_FAILED",
            message: error instanceof Error ? error.message : String(error)
          }
        };
      }
    },
    async pushAudio(input, signal) {
      const resolved = await resolveDiscovery(signal, { autoLaunch: false });
      if (!resolved.ok) return resolved;
      try {
        return await bridgeRequest(
          resolved.discovery,
          "POST",
          "/v1/dictation/audio",
          {
            sessionId: String(input?.sessionId ?? ""),
            pcm16Base64: String(input?.pcm16Base64 ?? "")
          },
          { signal, timeoutMs: 5e3 }
        );
      } catch (error) {
        return {
          ok: false,
          error: {
            code: error?.code || "AUDIO_FAILED",
            message: error instanceof Error ? error.message : String(error)
          }
        };
      }
    },
    async stop(input, signal) {
      const resolved = await resolveDiscovery(signal, { autoLaunch: false });
      if (!resolved.ok) return { ok: true };
      try {
        return await bridgeRequest(
          resolved.discovery,
          "POST",
          "/v1/dictation/stop",
          { sessionId: input?.sessionId ?? "" },
          { signal, timeoutMs: 5e3 }
        );
      } catch (error) {
        return {
          ok: false,
          error: { code: "STOP_FAILED", message: error instanceof Error ? error.message : String(error) }
        };
      }
    },
    async cancel(input, signal) {
      const resolved = await resolveDiscovery(signal, { autoLaunch: false });
      if (!resolved.ok) return { ok: true };
      try {
        return await bridgeRequest(
          resolved.discovery,
          "POST",
          "/v1/dictation/cancel",
          { sessionId: input?.sessionId ?? "" },
          { signal, timeoutMs: 5e3 }
        );
      } catch (error) {
        return {
          ok: false,
          error: { code: "CANCEL_FAILED", message: error instanceof Error ? error.message : String(error) }
        };
      }
    },
    async poll(input, signal) {
      const resolved = await resolveDiscovery(signal, { autoLaunch: false });
      if (!resolved.ok) return resolved;
      const sessionId = encodeURIComponent(String(input?.sessionId ?? ""));
      const after = encodeURIComponent(String(input?.after ?? 0));
      const waitMs = Math.min(Math.max(Number(input?.waitMs ?? 12e3) || 12e3, 100), 2e4);
      try {
        return await bridgeRequest(
          resolved.discovery,
          "GET",
          `/v1/events?sessionId=${sessionId}&after=${after}&waitMs=${waitMs}`,
          void 0,
          { signal, timeoutMs: waitMs + 5e3 }
        );
      } catch (error) {
        if (signal?.aborted) {
          return { ok: false, error: { code: "ABORTED", message: "\u5DF2\u53D6\u6D88" } };
        }
        cachedDiscovery = null;
        return {
          ok: false,
          error: {
            code: error?.code || "POLL_FAILED",
            message: error instanceof Error ? error.message : String(error)
          }
        };
      }
    },
    async setDevice(input, signal) {
      const ready = await ensureReady({ autoLaunch: true, signal });
      if (!ready.ok) return ready;
      try {
        return await bridgeRequest(
          ready.discovery,
          "POST",
          "/v1/device",
          { uid: String(input?.uid ?? "") },
          { signal, timeoutMs: 5e3 }
        );
      } catch (error) {
        return {
          ok: false,
          error: { code: "DEVICE_FAILED", message: error instanceof Error ? error.message : String(error) }
        };
      }
    },
    async openSettings(_input, signal) {
      const ready = await ensureReady({ autoLaunch: true, signal });
      if (!ready.ok) return ready;
      try {
        return await bridgeRequest(
          ready.discovery,
          "POST",
          "/v1/settings/open",
          {},
          { signal, timeoutMs: 5e3 }
        );
      } catch (error) {
        return {
          ok: false,
          error: { code: "SETTINGS_FAILED", message: error instanceof Error ? error.message : String(error) }
        };
      }
    }
  };
}

// src/contract.js
var PACKAGE = "@1agents/dsh-plugin-voice-input-mac";
var SERVICE = "voiceInputMac";
var METHODS = ["health", "start", "pushAudio", "stop", "cancel", "poll", "setDevice", "openSettings"];
function objectOf(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return {};
  return value;
}
function resultOf(value) {
  if (value && typeof value === "object" && (value.ok === true || value.ok === false)) return value;
  throw new Error("VoiceInputMac \u8FD4\u56DE\u4E86\u65E0\u6CD5\u8BC6\u522B\u7684\u7ED3\u679C");
}
var codec = (label, parse) => ({
  mode: "strict",
  typeSymbol: `${PACKAGE}#${label}`,
  create: () => ({ parse })
});
var contribution = {
  package: PACKAGE,
  descriptors: METHODS.map((method) => ({
    id: `${PACKAGE}#${method}`,
    service: SERVICE,
    namespace: SERVICE,
    method,
    invocation: { kind: "direct" },
    cancellation: { parameter: "signal" },
    parameters: [
      { name: "input", wire: "input", source: "json", codec: codec("Input", objectOf) }
    ],
    result: codec("Result", resultOf)
  }))
};

// src/host.js
var name = "voice-input-mac";
var inject = ["typert"];
function apply(ctx) {
  const client = createBridgeClient();
  const service = {};
  for (const method of METHODS) {
    service[method] = (input, signal) => client[method](input, signal);
  }
  service.typertRemote = Object.freeze({ service, serviceKey: SERVICE, namespace: SERVICE });
  ctx.effect(() => ctx.reflect.provide(SERVICE, service));
  ctx.effect(() => ctx.typert.register({
    ...contribution,
    face: "host",
    schemas: [],
    model: { services: [], events: [], objects: [] },
    invocations: contribution.descriptors
  }));
}
export {
  apply,
  inject,
  name
};
