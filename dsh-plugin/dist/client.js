window.__ModuleLoader__.load({
  id: "@1agents/dsh-plugin-voice-input-mac",
  dependencies: ["react", "react/jsx-runtime", "@deepseek-ai/dsh-client-ui-primitives"],
  factory: (require) => {
    var module = { exports: {} };
    var exports = module.exports;
var __defProp = Object.defineProperty;
var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
var __getOwnPropNames = Object.getOwnPropertyNames;
var __hasOwnProp = Object.prototype.hasOwnProperty;
var __export = (target, all) => {
  for (var name in all)
    __defProp(target, name, { get: all[name], enumerable: true });
};
var __copyProps = (to, from, except, desc) => {
  if (from && typeof from === "object" || typeof from === "function") {
    for (let key of __getOwnPropNames(from))
      if (!__hasOwnProp.call(to, key) && key !== except)
        __defProp(to, key, { get: () => from[key], enumerable: !(desc = __getOwnPropDesc(from, key)) || desc.enumerable });
  }
  return to;
};
var __toCommonJS = (mod) => __copyProps(__defProp({}, "__esModule", { value: true }), mod);

// src/client.jsx
var client_exports = {};
__export(client_exports, {
  apply: () => apply,
  inject: () => inject
});
module.exports = __toCommonJS(client_exports);
var import_react = require("react");
var import_dsh_client_ui_primitives = require("@deepseek-ai/dsh-client-ui-primitives");

// src/contract.js
var PACKAGE = "@1agents/dsh-plugin-voice-input-mac";
var SERVICE = "voiceInputMac";
var NS = "voice-input-mac";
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

// src/draft-sync.js
function createDraftSync() {
  let spans = [];
  let lastRev = null;
  let pendingFallback = "";
  function trimOldFinalized() {
    while (spans.length > 12 && spans[0].finalized) {
      spans.shift();
    }
  }
  function applyUtterance(event, inputActions) {
    const utteranceId = String(event?.utteranceId || "");
    const stage = String(event?.stage || "final");
    const rawText = typeof event?.text === "string" ? event.text : "";
    const glue = typeof event?.glue === "string" ? event.glue : "";
    const payload = rawText ? `${glue}${rawText}` : "";
    if (!utteranceId) return { applied: false, pendingFallback };
    const existingIndex = spans.findIndex((item) => item.utteranceId === utteranceId);
    const caret = inputActions.captureInsertion();
    const unmodifiedSinceUs = lastRev !== null && caret.draftRev === lastRev;
    if (existingIndex !== -1) {
      const entry = spans[existingIndex];
      if (payload === entry.text) {
        if (stage === "final") entry.finalized = true;
        trimOldFinalized();
        return { applied: true, pendingFallback };
      }
      if (unmodifiedSinceUs) {
        const oldEnd = entry.end;
        const ok2 = inputActions.insertText(payload, {
          start: entry.start,
          end: entry.end,
          draftRev: caret.draftRev
        });
        if (ok2) {
          const delta = payload.length - (entry.end - entry.start);
          entry.end = entry.start + payload.length;
          entry.text = payload;
          if (stage === "final") entry.finalized = true;
          for (let i = existingIndex + 1; i < spans.length; i++) {
            if (spans[i].start >= oldEnd) {
              spans[i].start += delta;
              spans[i].end += delta;
            }
          }
          lastRev = inputActions.captureInsertion().draftRev;
          trimOldFinalized();
          return { applied: true, pendingFallback };
        }
        return { applied: false, pendingFallback };
      }
      spans = [];
      lastRev = null;
      return { applied: false, pendingFallback };
    }
    if (!payload) return { applied: true, pendingFallback };
    let targetSpan;
    if (unmodifiedSinceUs && spans.length > 0) {
      const tailEnd = spans[spans.length - 1].end;
      targetSpan = { start: tailEnd, end: tailEnd, draftRev: caret.draftRev };
    } else {
      spans = [];
      lastRev = null;
      targetSpan = caret;
    }
    const ok = inputActions.insertText(payload, targetSpan);
    if (ok) {
      spans.push({
        utteranceId,
        start: targetSpan.start,
        end: targetSpan.start + payload.length,
        text: payload,
        finalized: stage === "final"
      });
      lastRev = inputActions.captureInsertion().draftRev;
      trimOldFinalized();
      return { applied: true, pendingFallback };
    }
    if (stage === "final") {
      pendingFallback = pendingFallback ? `${pendingFallback}${payload}` : payload;
    }
    return { applied: false, pendingFallback };
  }
  function flushPendingFallback(inputActions) {
    if (!pendingFallback) return true;
    const ok = inputActions.insertText(pendingFallback, inputActions.captureInsertion());
    if (ok) {
      pendingFallback = "";
      spans = [];
      lastRev = inputActions.captureInsertion().draftRev;
    }
    return ok;
  }
  function reset() {
    spans = [];
    lastRev = null;
    pendingFallback = "";
  }
  function resetSpans() {
    spans = [];
    lastRev = null;
  }
  return {
    applyUtterance,
    flushPendingFallback,
    reset,
    resetSpans,
    getPendingFallback: () => pendingFallback,
    getSpans: () => spans.map((item) => ({ ...item }))
  };
}

// src/web-audio.js
var TARGET_SAMPLE_RATE = 16e3;
var CHUNK_SAMPLES = 2560;
function createResampler(sourceSampleRate, targetSampleRate = TARGET_SAMPLE_RATE) {
  const ratio = sourceSampleRate / targetSampleRate;
  let offset = 0;
  let lastSample = 0;
  let hasLast = false;
  return function resample(input) {
    if (!input || input.length === 0) return new Float32Array(0);
    if (sourceSampleRate === targetSampleRate) {
      return new Float32Array(input);
    }
    const out = [];
    let pos = offset;
    const n = input.length;
    while (pos < n) {
      const idx = Math.floor(pos);
      const frac = pos - idx;
      const s0 = idx < 0 ? hasLast ? lastSample : input[0] : input[idx];
      const s1 = idx + 1 < n ? input[idx + 1] : input[n - 1];
      out.push(s0 + (s1 - s0) * frac);
      pos += ratio;
    }
    offset = pos - n;
    lastSample = input[n - 1];
    hasLast = true;
    return Float32Array.from(out);
  };
}
function float32ToPcm16Base64(samples) {
  const bytes = new Uint8Array(samples.length * 2);
  const view = new DataView(bytes.buffer);
  for (let i = 0; i < samples.length; i++) {
    const clamped = Math.max(-1, Math.min(1, samples[i]));
    const int16 = Math.round(clamped * (clamped < 0 ? 32768 : 32767));
    view.setInt16(i * 2, int16, true);
  }
  let binary = "";
  for (let i = 0; i < bytes.length; i += 8192) {
    binary += String.fromCharCode(...bytes.subarray(i, i + 8192));
  }
  return btoa(binary);
}
function computeRms(samples) {
  if (!samples || samples.length === 0) return 0;
  let sum = 0;
  for (let i = 0; i < samples.length; i++) {
    const s = samples[i];
    sum += s * s;
  }
  return Math.sqrt(sum / samples.length);
}
function isWebMicAvailable() {
  return typeof navigator !== "undefined" && Boolean(navigator.mediaDevices) && typeof navigator.mediaDevices.getUserMedia === "function";
}
async function startWebMicStream({ onChunk, onLevel, onError } = {}) {
  if (!isWebMicAvailable()) {
    const err = new Error("\u5F53\u524D\u9875\u9762\u4E0D\u652F\u6301\u6D4F\u89C8\u5668\u9EA6\u514B\u98CE");
    err.code = "MIC_UNAVAILABLE";
    throw err;
  }
  const AudioCtx = window.AudioContext || window.webkitAudioContext;
  if (!AudioCtx) {
    const err = new Error("\u5F53\u524D\u6D4F\u89C8\u5668\u4E0D\u652F\u6301 WebAudio");
    err.code = "MIC_UNAVAILABLE";
    throw err;
  }
  let stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({
      audio: {
        channelCount: 1,
        echoCancellation: true,
        noiseSuppression: true,
        autoGainControl: true
      },
      video: false
    });
  } catch (error) {
    const name = error?.name || "";
    const err = new Error(
      name === "NotAllowedError" || name === "PermissionDeniedError" ? "\u6D4F\u89C8\u5668\u9EA6\u514B\u98CE\u6743\u9650\u88AB\u62D2\u7EDD\uFF0C\u8BF7\u5728\u6D4F\u89C8\u5668\u6216\u7CFB\u7EDF\u8BBE\u7F6E\u4E2D\u5141\u8BB8\u8BBF\u95EE\u9EA6\u514B\u98CE\u3002" : name === "NotFoundError" || name === "DevicesNotFoundError" ? "\u672A\u68C0\u6D4B\u5230\u53EF\u7528\u7684\u9EA6\u514B\u98CE\u8BBE\u5907\u3002" : error instanceof Error ? error.message : "\u65E0\u6CD5\u6253\u5F00\u6D4F\u89C8\u5668\u9EA6\u514B\u98CE"
    );
    err.code = name === "NotAllowedError" || name === "PermissionDeniedError" ? "MIC_DENIED" : "MIC_ERROR";
    throw err;
  }
  const context = new AudioCtx();
  if (context.state === "suspended") {
    try {
      await context.resume();
    } catch {
    }
  }
  const source = context.createMediaStreamSource(stream);
  const processor = context.createScriptProcessor(4096, 1, 1);
  const silentGain = context.createGain();
  silentGain.gain.value = 0;
  const resample = createResampler(context.sampleRate, TARGET_SAMPLE_RATE);
  let pending = [];
  let pendingCount = 0;
  let stopped = false;
  const emitBuffered = (minSamples) => {
    if (pendingCount < minSamples) return;
    const merged = new Float32Array(pendingCount);
    let writeAt = 0;
    for (const part of pending) {
      merged.set(part, writeAt);
      writeAt += part.length;
    }
    pending = [];
    pendingCount = 0;
    onChunk?.(float32ToPcm16Base64(merged), merged.length);
  };
  processor.onaudioprocess = (event) => {
    if (stopped) return;
    const channel = event.inputBuffer.getChannelData(0);
    if (!channel || channel.length === 0) return;
    const rms = computeRms(channel);
    onLevel?.(rms);
    const resampled = resample(channel);
    if (resampled.length === 0) return;
    pending.push(resampled);
    pendingCount += resampled.length;
    if (pendingCount >= CHUNK_SAMPLES) {
      emitBuffered(CHUNK_SAMPLES);
    }
  };
  const track = stream.getAudioTracks()[0];
  if (track) {
    track.addEventListener("ended", () => {
      if (!stopped) {
        onError?.(new Error("\u9EA6\u514B\u98CE\u8F93\u5165\u5DF2\u4E2D\u65AD"));
      }
    }, { once: true });
  }
  source.connect(processor);
  processor.connect(silentGain);
  silentGain.connect(context.destination);
  async function stop({ flush = true } = {}) {
    if (stopped) return;
    stopped = true;
    if (flush) {
      emitBuffered(160);
    } else {
      pending = [];
      pendingCount = 0;
    }
    try {
      processor.disconnect();
    } catch {
    }
    try {
      source.disconnect();
    } catch {
    }
    try {
      silentGain.disconnect();
    } catch {
    }
    for (const t of stream.getTracks()) {
      try {
        t.stop();
      } catch {
      }
    }
    try {
      await context.close();
    } catch {
    }
  }
  return {
    sampleRate: context.sampleRate,
    stop
  };
}

// src/client.jsx
var import_jsx_runtime = require("react/jsx-runtime");
var STYLE_ID = "dsh-plugin-voice-input-mac-style";
var ACTIVITY_SLOT_PRIORITY = -1;
var STYLE_CSS = `
.vim-trigger { width: 28px; padding: 0; flex: none; }
.vim-trigger-anchor { display: inline-flex; flex: none; }
.vim-capture-row { display: flex; align-items: center; gap: 10px; width: 100%; min-width: 0; min-height: 34px; }
.vim-round-btn { width: 32px; height: 32px; padding: 0; border-radius: 50%; flex: none; background: var(--dsw-specific-selector); }
@media (hover: hover) {
  .vim-round-btn:hover:not(:disabled) { background: var(--dsw-alias-interactive-bg-hover-solid); }
}
.vim-stop-btn { width: 32px; height: 32px; padding: 0; border-radius: 50%; flex: none; background: var(--dsw-alias-state-error-primary, #e5484d); color: #fff; }
.vim-waveform-wrap { display: flex; align-items: center; gap: 8px; flex: 1; min-width: 0; }
.vim-waveform { display: block; flex: 1; width: 0; height: 24px; min-width: 36px; color: var(--dsw-alias-label-secondary); }
.vim-waveform[data-capturing='true'] { color: var(--dsw-alias-state-business-primary, #4d6bfe); }
.vim-status-pill { display: inline-flex; align-items: center; gap: 6px; flex: none; max-width: 150px; font-size: 12px; color: var(--dsw-alias-label-secondary); overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
.vim-message { display: flex; align-items: center; gap: 8px; flex: 1; min-width: 0; font-size: 12px; color: var(--dsw-alias-label-secondary); overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
.vim-message[data-error='true'] { color: var(--dsw-alias-state-error-primary, var(--dsw-alias-label-primary)); }
.vim-inline-action { flex: none; }
`;
var zh = {
  tooltip: "Mac \u79BB\u7EBF\u8BED\u97F3\u8F93\u5165\uFF08Metal \u5B9E\u65F6\u542C\u5199\uFF09",
  start: "\u5F00\u59CB Mac \u79BB\u7EBF\u8BED\u97F3\u8F93\u5165",
  stop: "\u505C\u6B62\u542C\u5199",
  cancel: "\u53D6\u6D88\u542C\u5199",
  dismiss: "\u5173\u95ED\u63D0\u793A",
  retry: "\u91CD\u8BD5",
  useMacMic: "\u7528 Mac \u9EA6\u514B\u98CE",
  openSettings: "\u6253\u5F00\u8BBE\u7F6E",
  insert: "\u63D2\u5165",
  requestingMic: "\u6B63\u5728\u8BF7\u6C42\u9EA6\u514B\u98CE\u2026",
  preparing: "\u51C6\u5907 VoiceInputMac\u2026",
  listening: "\u7B49\u5F85\u8BF4\u8BDD\u2026",
  capturing: "\u8BF4\u8BDD\u4E2D",
  transcribing: "\u8BC6\u522B\u4E2D\u2026",
  stopping: "\u5904\u7406\u5C3E\u53E5\u2026",
  conflict: "\u8F93\u5165\u6846\u521A\u88AB\u4FEE\u6539\uFF0C\u70B9\u51FB\u300C\u63D2\u5165\u300D\u8865\u5168\u672A\u5199\u5165\u6587\u5B57\u3002",
  unavailable: "\u672A\u8FDE\u63A5\u5230\u672C\u673A\u8BED\u97F3\u670D\u52A1\u3002",
  hostOutdated: "\u5BBF\u4E3B\u63D2\u4EF6\u5C1A\u672A\u70ED\u91CD\u8F7D\u97F3\u9891\u6D41\u63A5\u53E3\uFF0C\u8BF7\u5728\u300C\u63D2\u4EF6\u300D\u9875\u91CD\u5F00\u672C\u63D2\u4EF6\u6216\u91CD\u542F DSH\u3002"
};
var en = {
  tooltip: "Mac offline voice input (Metal streaming)",
  start: "Start Mac offline voice input",
  stop: "Stop dictation",
  cancel: "Cancel dictation",
  dismiss: "Dismiss",
  retry: "Retry",
  useMacMic: "Use Mac mic",
  openSettings: "Settings",
  insert: "Insert",
  requestingMic: "Requesting microphone\u2026",
  preparing: "Starting VoiceInputMac\u2026",
  listening: "Listening\u2026",
  capturing: "Speaking",
  transcribing: "Transcribing\u2026",
  stopping: "Finishing\u2026",
  conflict: "Draft changed during dictation; click Insert to append remaining text.",
  unavailable: "Not connected to local Mac voice service.",
  hostOutdated: "Host plugin needs reload for Web mic streaming. Toggle plugin or restart DSH."
};
async function invokeBridge(bridge, method, input, signal) {
  if (!bridge || typeof bridge[method] !== "function") {
    return { ok: false, error: { code: "UNAVAILABLE", message: "" } };
  }
  const effectiveSignal = signal ?? new AbortController().signal;
  const envelope = await bridge[method](input ?? {}, effectiveSignal);
  if (!envelope || typeof envelope !== "object") {
    return { ok: false, error: { code: "INVALID_RESPONSE", message: "" } };
  }
  if (!envelope.ok) {
    return { ok: false, error: envelope.error ?? { code: "REMOTE_FAILED", message: "" } };
  }
  return envelope.value && typeof envelope.value === "object" ? envelope.value : envelope;
}
function LiveWaveform({ levelRef, capturing, label }) {
  const canvasRef = (0, import_react.useRef)(null);
  const barsRef = (0, import_react.useRef)(new Array(28).fill(0.08));
  (0, import_react.useEffect)(() => {
    let rafId = 0;
    let lastDraw = 0;
    const draw = (now) => {
      rafId = requestAnimationFrame(draw);
      if (now - lastDraw < 48) return;
      lastDraw = now;
      const canvas = canvasRef.current;
      if (!canvas) return;
      const rect = canvas.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) return;
      const dpr = window.devicePixelRatio || 1;
      const width = Math.max(1, Math.round(rect.width * dpr));
      const height = Math.max(1, Math.round(rect.height * dpr));
      if (canvas.width !== width || canvas.height !== height) {
        canvas.width = width;
        canvas.height = height;
      }
      const raw = Math.min(1, Math.max(0, (levelRef.current || 0) / 0.16));
      const shaped = raw > 0.02 ? Math.pow(raw, 0.65) : 0.08;
      const bars = barsRef.current;
      bars.shift();
      bars.push(shaped);
      const ctx = canvas.getContext("2d");
      if (!ctx) return;
      ctx.clearRect(0, 0, width, height);
      ctx.fillStyle = getComputedStyle(canvas).color || "currentColor";
      const count = bars.length;
      const gap = Math.max(2 * dpr, width / (count * 2.4));
      const barW = Math.max(2 * dpr, (width - gap * (count - 1)) / count);
      const midY = height / 2;
      const maxH = height * 0.88;
      for (let i = 0; i < count; i++) {
        const h = Math.max(3 * dpr, bars[i] * maxH);
        const x = i * (barW + gap);
        const y = midY - h / 2;
        const r = Math.min(barW / 2, h / 2);
        ctx.beginPath();
        ctx.roundRect(x, y, barW, h, r);
        ctx.fill();
      }
    };
    rafId = requestAnimationFrame(draw);
    return () => cancelAnimationFrame(rafId);
  }, [levelRef]);
  return /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
    "canvas",
    {
      ref: canvasRef,
      className: "vim-waveform",
      "data-capturing": capturing ? "true" : "false",
      role: "img",
      "aria-label": label
    }
  );
}
function MacVoiceInput({ sessionId, inputActions, locked, onActiveChange, bridge, t }) {
  const [phase, setPhase] = (0, import_react.useState)("idle");
  const [statusText, setStatusText] = (0, import_react.useState)("");
  const [errorMessage, setErrorMessage] = (0, import_react.useState)("");
  const [errorCode, setErrorCode] = (0, import_react.useState)("");
  const [pendingText, setPendingText] = (0, import_react.useState)("");
  const levelRef = (0, import_react.useRef)(0);
  const runIdRef = (0, import_react.useRef)(0);
  const activeSessionRef = (0, import_react.useRef)(null);
  const pollAbortRef = (0, import_react.useRef)(null);
  const webMicRef = (0, import_react.useRef)(null);
  const usingWebMicRef = (0, import_react.useRef)(false);
  const sendChainRef = (0, import_react.useRef)(Promise.resolve());
  const queuedChunksRef = (0, import_react.useRef)(0);
  const syncRef = (0, import_react.useRef)(createDraftSync());
  const inputActionsRef = (0, import_react.useRef)(inputActions);
  inputActionsRef.current = inputActions;
  const expanded = phase !== "idle";
  (0, import_react.useLayoutEffect)(() => {
    onActiveChange(expanded);
    return () => {
      onActiveChange(false);
    };
  }, [expanded, onActiveChange]);
  const stopWebMic = (flush) => {
    const mic = webMicRef.current;
    webMicRef.current = null;
    if (!mic) return Promise.resolve();
    return mic.stop({ flush }).catch(() => {
    });
  };
  const stopLocally = () => {
    runIdRef.current += 1;
    pollAbortRef.current?.abort();
    pollAbortRef.current = null;
    usingWebMicRef.current = false;
    queuedChunksRef.current = 0;
    levelRef.current = 0;
  };
  const cancelSession = () => {
    const bridgeSessionId = activeSessionRef.current;
    activeSessionRef.current = null;
    void stopWebMic(false);
    stopLocally();
    syncRef.current.reset();
    setPendingText("");
    setErrorMessage("");
    setErrorCode("");
    setStatusText("");
    setPhase("idle");
    if (bridgeSessionId && bridge) {
      void invokeBridge(bridge, "cancel", { sessionId: bridgeSessionId }).catch(() => {
      });
    }
  };
  const finishSession = async () => {
    const bridgeSessionId = activeSessionRef.current;
    if (!bridgeSessionId || !bridge) {
      cancelSession();
      return;
    }
    setPhase("stopping");
    setStatusText(t("stopping"));
    try {
      await stopWebMic(true);
      await sendChainRef.current;
      await invokeBridge(bridge, "stop", { sessionId: bridgeSessionId });
    } catch {
      cancelSession();
    }
  };
  (0, import_react.useEffect)(() => {
    cancelSession();
    return () => {
      const bridgeSessionId = activeSessionRef.current;
      activeSessionRef.current = null;
      void stopWebMic(false);
      stopLocally();
      if (bridgeSessionId && bridge) {
        void invokeBridge(bridge, "cancel", { sessionId: bridgeSessionId }).catch(() => {
        });
      }
    };
  }, [sessionId]);
  const lockedRef = (0, import_react.useRef)(locked);
  (0, import_react.useEffect)(() => {
    const wasLocked = lockedRef.current;
    lockedRef.current = locked;
    if (!wasLocked || locked) return;
    if (!activeSessionRef.current) return;
    syncRef.current.resetSpans();
    if (syncRef.current.flushPendingFallback(inputActionsRef.current)) {
      setPendingText("");
      setErrorMessage("");
      setErrorCode("");
    }
  }, [locked]);
  (0, import_react.useEffect)(() => {
    if (!expanded) return void 0;
    const onKeyDown = (event) => {
      if (event.key === "Escape") {
        event.preventDefault();
        if (phase === "feedback") cancelSession();
        else void finishSession();
      }
    };
    document.addEventListener("keydown", onKeyDown);
    return () => document.removeEventListener("keydown", onKeyDown);
  }, [expanded, phase]);
  const startSession = async (preferredSource = "auto") => {
    if (locked || activeSessionRef.current) return;
    if (!bridge) {
      setErrorCode("UNAVAILABLE");
      setErrorMessage(t("unavailable"));
      setPhase("feedback");
      return;
    }
    const runId = ++runIdRef.current;
    syncRef.current.reset();
    levelRef.current = 0;
    queuedChunksRef.current = 0;
    sendChainRef.current = Promise.resolve();
    setPendingText("");
    setErrorMessage("");
    setErrorCode("");
    const abort = new AbortController();
    pollAbortRef.current = abort;
    const canTryWebMic = preferredSource !== "mac" && isWebMicAvailable() && typeof bridge.pushAudio === "function";
    let useWebMic = false;
    const earlyChunks = [];
    let pushAudioFailed = false;
    const enqueueChunk = (pcm16Base64) => {
      if (runId !== runIdRef.current || pushAudioFailed) return;
      const sid = activeSessionRef.current;
      if (!sid) {
        if (earlyChunks.length < 24) earlyChunks.push(pcm16Base64);
        return;
      }
      if (queuedChunksRef.current >= 10) return;
      queuedChunksRef.current += 1;
      sendChainRef.current = sendChainRef.current.then(async () => {
        queuedChunksRef.current = Math.max(0, queuedChunksRef.current - 1);
        if (runId !== runIdRef.current || pushAudioFailed) return;
        const res = await invokeBridge(bridge, "pushAudio", { sessionId: sid, pcm16Base64 }, abort.signal);
        if (!res?.ok && runId === runIdRef.current && !abort.signal.aborted) {
          const code = String(res?.error?.code || "");
          if (code.includes("not-found") || code === "UNAVAILABLE") {
            pushAudioFailed = true;
            activeSessionRef.current = null;
            void stopWebMic(false);
            abort.abort();
            setErrorCode("HOST_OUTDATED");
            setErrorMessage(t("hostOutdated"));
            setPhase("feedback");
          }
        }
      }).catch(() => {
        queuedChunksRef.current = Math.max(0, queuedChunksRef.current - 1);
      });
    };
    if (canTryWebMic) {
      setStatusText(t("requestingMic"));
      setPhase("preparing");
      try {
        const mic = await startWebMicStream({
          onLevel: (rms) => {
            if (runId === runIdRef.current) levelRef.current = rms;
          },
          onChunk: (pcm16Base64) => {
            enqueueChunk(pcm16Base64);
          },
          onError: (err) => {
            if (runId !== runIdRef.current) return;
            setErrorCode("MIC_ERROR");
            setErrorMessage(err.message);
            void finishSession();
          }
        });
        if (runId !== runIdRef.current) {
          await mic.stop({ flush: false });
          return;
        }
        webMicRef.current = mic;
        useWebMic = true;
        usingWebMicRef.current = true;
      } catch (micError) {
        if (runId !== runIdRef.current) return;
        if (micError?.code === "MIC_UNAVAILABLE") {
          useWebMic = false;
          usingWebMicRef.current = false;
        } else {
          setErrorCode(micError?.code || "MIC_DENIED");
          setErrorMessage(micError instanceof Error ? micError.message : t("unavailable"));
          setPhase("feedback");
          return;
        }
      }
    }
    setStatusText(t("preparing"));
    setPhase("preparing");
    try {
      const started = await invokeBridge(
        bridge,
        "start",
        {
          clientId: `dsh:${sessionId}`,
          audioSource: useWebMic ? "client" : "mac"
        },
        abort.signal
      );
      if (runId !== runIdRef.current) {
        if (started?.ok && started.sessionId) {
          void invokeBridge(bridge, "cancel", { sessionId: started.sessionId }).catch(() => {
          });
        }
        await stopWebMic(false);
        return;
      }
      if (!started?.ok || !started.sessionId) {
        await stopWebMic(false);
        setErrorCode(started?.error?.code || "START_FAILED");
        setErrorMessage(started?.error?.message || t("unavailable"));
        setPhase("feedback");
        return;
      }
      const bridgeSessionId = started.sessionId;
      activeSessionRef.current = bridgeSessionId;
      let cursor = Number(started.seq || 0);
      setPhase("listening");
      setStatusText(t("listening"));
      while (earlyChunks.length > 0) {
        enqueueChunk(earlyChunks.shift());
      }
      while (runId === runIdRef.current && activeSessionRef.current === bridgeSessionId) {
        const res = await invokeBridge(
          bridge,
          "poll",
          { sessionId: bridgeSessionId, after: cursor, waitMs: 12e3 },
          abort.signal
        );
        if (runId !== runIdRef.current) return;
        if (!res?.ok) {
          if (res?.error?.code === "ABORTED" || abort.signal.aborted) return;
          activeSessionRef.current = null;
          await stopWebMic(false);
          setErrorCode(res?.error?.code || "POLL_FAILED");
          setErrorMessage(res?.error?.message || t("unavailable"));
          setPhase("feedback");
          return;
        }
        if (!usingWebMicRef.current && typeof res.level === "number") {
          levelRef.current = res.level;
        }
        if (typeof res.seq === "number" && res.seq > cursor) cursor = res.seq;
        let terminalError = "";
        let sawStopped = false;
        for (const ev of Array.isArray(res.events) ? res.events : []) {
          if (typeof ev.seq === "number" && ev.seq > cursor) cursor = ev.seq;
          if (ev.type === "utterance") {
            if (syncRef.current.getPendingFallback() && syncRef.current.flushPendingFallback(inputActionsRef.current)) {
              setPendingText("");
            }
            const outcome = syncRef.current.applyUtterance(ev, inputActionsRef.current);
            if (outcome.pendingFallback) {
              setPendingText(outcome.pendingFallback);
            }
          } else if (ev.type === "phase") {
            if (ev.phase === "capturing") {
              setPhase("capturing");
              setStatusText(ev.statusLine || t("capturing"));
            } else if (ev.phase === "transcribing") {
              setPhase("transcribing");
              setStatusText(ev.statusLine || t("transcribing"));
            } else if (ev.phase === "preparing") {
              setPhase("preparing");
              setStatusText(ev.statusLine || t("preparing"));
            } else if (ev.phase === "listening") {
              setPhase("listening");
              setStatusText(ev.statusLine || t("listening"));
            }
          } else if (ev.type === "error") {
            terminalError = ev.message || t("unavailable");
          } else if (ev.type === "stopped") {
            sawStopped = true;
          }
        }
        if (sawStopped || res.active === false) {
          activeSessionRef.current = null;
          await stopWebMic(false);
          levelRef.current = 0;
          const remaining = syncRef.current.getPendingFallback();
          if (terminalError) {
            setErrorCode("VOICE_ERROR");
            setErrorMessage(terminalError);
            setPhase("feedback");
          } else if (remaining) {
            setPendingText(remaining);
            setErrorMessage(t("conflict"));
            setPhase("feedback");
          } else {
            setPhase("idle");
            setStatusText("");
          }
          return;
        }
      }
    } catch (error) {
      if (runId !== runIdRef.current) return;
      activeSessionRef.current = null;
      await stopWebMic(false);
      levelRef.current = 0;
      setErrorCode("FAILED");
      setErrorMessage(error instanceof Error ? error.message : String(error));
      setPhase("feedback");
    }
  };
  if (!expanded) {
    return /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_dsh_client_ui_primitives.Tooltip, { label: t("tooltip"), side: "top", portal: true, children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)("span", { className: "vim-trigger-anchor", children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
      import_dsh_client_ui_primitives.Button,
      {
        type: "button",
        className: "vim-trigger",
        size: "sm",
        disabled: locked,
        "aria-label": t("start"),
        onMouseDown: (event) => {
          event.preventDefault();
        },
        onClick: () => {
          void startSession("auto");
        },
        children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_dsh_client_ui_primitives.IconMicrophoneOutlineRegular, { size: 18 })
      }
    ) }) });
  }
  const isWavePhase = phase === "listening" || phase === "capturing";
  const showMacMicFallback = phase === "feedback" && !pendingText && (errorCode === "MIC_DENIED" || errorCode === "MIC_ERROR" || errorCode === "HOST_OUTDATED");
  const showSettingsBtn = phase === "feedback" && !pendingText && !showMacMicFallback && errorCode !== "APP_NOT_FOUND";
  return /* @__PURE__ */ (0, import_jsx_runtime.jsxs)("div", { className: "vim-capture-row", "data-voice-mac-phase": phase, children: [
    /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_dsh_client_ui_primitives.Tooltip, { label: phase === "feedback" ? t("dismiss") : t("cancel"), side: "top", portal: true, children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
      import_dsh_client_ui_primitives.Button,
      {
        type: "button",
        className: "vim-round-btn",
        size: "sm",
        "aria-label": phase === "feedback" ? t("dismiss") : t("cancel"),
        onMouseDown: (event) => {
          event.preventDefault();
        },
        onClick: cancelSession,
        children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_dsh_client_ui_primitives.IconCloseOutlineRegular, { size: 14 })
      }
    ) }),
    isWavePhase ? /* @__PURE__ */ (0, import_jsx_runtime.jsxs)("div", { className: "vim-waveform-wrap", children: [
      /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
        LiveWaveform,
        {
          levelRef,
          capturing: phase === "capturing",
          label: statusText || t("listening")
        }
      ),
      /* @__PURE__ */ (0, import_jsx_runtime.jsx)("span", { className: "vim-status-pill", role: "status", title: statusText, children: statusText })
    ] }) : /* @__PURE__ */ (0, import_jsx_runtime.jsxs)(
      "span",
      {
        className: "vim-message",
        role: "status",
        "data-error": phase === "feedback" && !pendingText ? "true" : "false",
        title: pendingText || errorMessage || statusText,
        children: [
          (phase === "preparing" || phase === "transcribing" || phase === "stopping") && /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_dsh_client_ui_primitives.StateDot, { state: "ongoing" }),
          phase === "feedback" ? errorMessage || t("unavailable") : statusText || t("preparing")
        ]
      }
    ),
    phase !== "feedback" && phase !== "stopping" && /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_dsh_client_ui_primitives.Tooltip, { label: t("stop"), side: "top", portal: true, children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
      import_dsh_client_ui_primitives.Button,
      {
        type: "button",
        className: "vim-stop-btn",
        size: "sm",
        "aria-label": t("stop"),
        onMouseDown: (event) => {
          event.preventDefault();
        },
        onClick: () => {
          void finishSession();
        },
        children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_dsh_client_ui_primitives.IconStopFillRegular, { size: 14 })
      }
    ) }),
    phase === "feedback" && pendingText && /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
      import_dsh_client_ui_primitives.Button,
      {
        type: "button",
        className: "vim-inline-action",
        size: "sm",
        onMouseDown: (event) => {
          event.preventDefault();
        },
        onClick: () => {
          if (syncRef.current.flushPendingFallback(inputActions)) {
            setPendingText("");
            setErrorMessage("");
            setPhase("idle");
          }
        },
        children: t("insert")
      }
    ),
    showMacMicFallback && /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
      import_dsh_client_ui_primitives.Button,
      {
        type: "button",
        className: "vim-inline-action",
        size: "sm",
        onMouseDown: (event) => {
          event.preventDefault();
        },
        onClick: () => {
          void startSession("mac");
        },
        children: t("useMacMic")
      }
    ),
    showSettingsBtn && /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
      import_dsh_client_ui_primitives.Button,
      {
        type: "button",
        className: "vim-inline-action",
        size: "sm",
        onMouseDown: (event) => {
          event.preventDefault();
        },
        onClick: () => {
          void invokeBridge(bridge, "openSettings", {});
        },
        children: t("openSettings")
      }
    ),
    phase === "feedback" && !pendingText && /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_dsh_client_ui_primitives.Tooltip, { label: t("retry"), side: "top", portal: true, children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(
      import_dsh_client_ui_primitives.Button,
      {
        type: "button",
        className: "vim-round-btn",
        size: "sm",
        "aria-label": t("retry"),
        disabled: locked,
        onMouseDown: (event) => {
          event.preventDefault();
        },
        onClick: () => {
          void startSession("auto");
        },
        children: /* @__PURE__ */ (0, import_jsx_runtime.jsx)(import_dsh_client_ui_primitives.IconMicrophoneOutlineRegular, { size: 18 })
      }
    ) })
  ] });
}
function ensureStyles() {
  if (typeof document === "undefined") return () => {
  };
  let style = document.getElementById(STYLE_ID);
  if (!style) {
    style = document.createElement("style");
    style.id = STYLE_ID;
    style.textContent = STYLE_CSS;
    document.head.appendChild(style);
  }
  return () => {
    const existing = document.getElementById(STYLE_ID);
    if (existing) existing.remove();
  };
}
var inject = ["remote", "slots", "locale"];
async function apply(ctx) {
  const releaseRemote = await ctx.remote.$mount(contribution);
  ctx.effect(() => releaseRemote);
  ctx.effect(() => ensureStyles());
  ctx.effect(() => ctx.locale.register(NS, { zh, en }));
  await ctx.plugin({
    name: `${contribution.package}/ui`,
    inject: ["slots", "locale", `remote.${SERVICE}`],
    apply(uiCtx) {
      const bridge = uiCtx.remote[SERVICE];
      uiCtx.effect(() => uiCtx.slots.inject("conversation.input.activity", () => uiCtx.slots.register({
        name: "conversation.input.activity",
        locale: NS,
        priority: ACTIVITY_SLOT_PRIORITY,
        inject: () => ({ bridge })
      }, MacVoiceInput)));
    }
  });
}

    return module.exports;
  },
});
