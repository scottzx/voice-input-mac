/**
 * Browser WebAudio microphone capture and streaming 16kHz PCM16 encoder.
 * Works across iOS Safari, Android Chrome, desktop browsers, and Electron.
 */

export const TARGET_SAMPLE_RATE = 16000;
export const CHUNK_SAMPLES = 2560; // 160ms @ 16kHz (~5.1 KB raw PCM16)

/**
 * Stateful linear resampler from an arbitrary AudioContext sample rate to 16kHz.
 */
export function createResampler(sourceSampleRate, targetSampleRate = TARGET_SAMPLE_RATE) {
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
      const s0 = idx < 0 ? (hasLast ? lastSample : input[0]) : input[idx];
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

/**
 * Convert mono Float32 samples [-1, 1] to little-endian Int16 PCM base64.
 */
export function float32ToPcm16Base64(samples) {
  const bytes = new Uint8Array(samples.length * 2);
  const view = new DataView(bytes.buffer);
  for (let i = 0; i < samples.length; i++) {
    const clamped = Math.max(-1, Math.min(1, samples[i]));
    const int16 = Math.round(clamped * (clamped < 0 ? 32768 : 32767));
    view.setInt16(i * 2, int16, true);
  }
  let binary = '';
  for (let i = 0; i < bytes.length; i += 8192) {
    binary += String.fromCharCode(...bytes.subarray(i, i + 8192));
  }
  return btoa(binary);
}

export function computeRms(samples) {
  if (!samples || samples.length === 0) return 0;
  let sum = 0;
  for (let i = 0; i < samples.length; i++) {
    const s = samples[i];
    sum += s * s;
  }
  return Math.sqrt(sum / samples.length);
}

export function isWebMicAvailable() {
  return typeof navigator !== 'undefined'
    && Boolean(navigator.mediaDevices)
    && typeof navigator.mediaDevices.getUserMedia === 'function';
}

/**
 * Acquire the browser microphone and stream 16kHz PCM16 base64 chunks.
 * Must be invoked directly from a user click/tap gesture for iOS Safari support.
 */
export async function startWebMicStream({ onChunk, onLevel, onError } = {}) {
  if (!isWebMicAvailable()) {
    const err = new Error('当前页面不支持浏览器麦克风');
    err.code = 'MIC_UNAVAILABLE';
    throw err;
  }

  const AudioCtx = window.AudioContext || window.webkitAudioContext;
  if (!AudioCtx) {
    const err = new Error('当前浏览器不支持 WebAudio');
    err.code = 'MIC_UNAVAILABLE';
    throw err;
  }

  let stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({
      audio: {
        channelCount: 1,
        echoCancellation: true,
        noiseSuppression: true,
        autoGainControl: true,
      },
      video: false,
    });
  } catch (error) {
    const name = error?.name || '';
    const err = new Error(
      name === 'NotAllowedError' || name === 'PermissionDeniedError'
        ? '浏览器麦克风权限被拒绝，请在浏览器或系统设置中允许访问麦克风。'
        : name === 'NotFoundError' || name === 'DevicesNotFoundError'
          ? '未检测到可用的麦克风设备。'
          : (error instanceof Error ? error.message : '无法打开浏览器麦克风'),
    );
    err.code = name === 'NotAllowedError' || name === 'PermissionDeniedError' ? 'MIC_DENIED' : 'MIC_ERROR';
    throw err;
  }

  const context = new AudioCtx();
  if (context.state === 'suspended') {
    try { await context.resume(); } catch { /* ignore */ }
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
    track.addEventListener('ended', () => {
      if (!stopped) {
        onError?.(new Error('麦克风输入已中断'));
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
    try { processor.disconnect(); } catch { /* ignore */ }
    try { source.disconnect(); } catch { /* ignore */ }
    try { silentGain.disconnect(); } catch { /* ignore */ }
    for (const t of stream.getTracks()) {
      try { t.stop(); } catch { /* ignore */ }
    }
    try { await context.close(); } catch { /* ignore */ }
  }

  return {
    sampleRate: context.sampleRate,
    stop,
  };
}
