import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import {
  Button,
  IconCloseOutlineRegular,
  IconMicrophoneOutlineRegular,
  IconStopFillRegular,
  StateDot,
  Tooltip,
} from '@deepseek-ai/dsh-client-ui-primitives';
import { contribution, NS, SERVICE } from './contract.js';
import { createDraftSync } from './draft-sync.js';
import { isWebMicAvailable, startWebMicStream } from './web-audio.js';

const STYLE_ID = 'dsh-plugin-voice-input-mac-style';

/**
 * `conversation.input.activity` 是一个 single 槽位：同一优先级只能有一条注册，
 * 重复注册会抛 `already has a registration at priority 0`。DSH 自带的
 * `@deepseek-ai/dsh-experimental-client-ui-voice-input` 用默认优先级 0 注册同一条
 * 槽位，因此这里用更低的优先级抢占：优先级数字越小越先渲染（lowest renders），
 * 低优先级会遮蔽（shadow）自带实现，Mac 版始终是输入框里唯一的话筒按钮。
 */
const ACTIVITY_SLOT_PRIORITY = -1;
const STYLE_CSS = `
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

const zh = {
  tooltip: 'Mac 离线语音输入（Metal 实时听写）',
  start: '开始 Mac 离线语音输入',
  stop: '停止听写',
  cancel: '取消听写',
  dismiss: '关闭提示',
  retry: '重试',
  useMacMic: '用 Mac 麦克风',
  openSettings: '打开设置',
  insert: '插入',
  requestingMic: '正在请求麦克风…',
  preparing: '准备 VoiceInputMac…',
  listening: '等待说话…',
  capturing: '说话中',
  transcribing: '识别中…',
  stopping: '处理尾句…',
  conflict: '输入框刚被修改，点击「插入」补全未写入文字。',
  unavailable: '未连接到本机语音服务。',
  hostOutdated: '宿主插件尚未热重载音频流接口，请在「插件」页重开本插件或重启 DSH。',
};

const en = {
  tooltip: 'Mac offline voice input (Metal streaming)',
  start: 'Start Mac offline voice input',
  stop: 'Stop dictation',
  cancel: 'Cancel dictation',
  dismiss: 'Dismiss',
  retry: 'Retry',
  useMacMic: 'Use Mac mic',
  openSettings: 'Settings',
  insert: 'Insert',
  requestingMic: 'Requesting microphone…',
  preparing: 'Starting VoiceInputMac…',
  listening: 'Listening…',
  capturing: 'Speaking',
  transcribing: 'Transcribing…',
  stopping: 'Finishing…',
  conflict: 'Draft changed during dictation; click Insert to append remaining text.',
  unavailable: 'Not connected to local Mac voice service.',
  hostOutdated: 'Host plugin needs reload for Web mic streaming. Toggle plugin or restart DSH.',
};

async function invokeBridge(bridge, method, input, signal) {
  if (!bridge || typeof bridge[method] !== 'function') {
    return { ok: false, error: { code: 'UNAVAILABLE', message: '' } };
  }
  const effectiveSignal = signal ?? new AbortController().signal;
  const envelope = await bridge[method](input ?? {}, effectiveSignal);
  if (!envelope || typeof envelope !== 'object') {
    return { ok: false, error: { code: 'INVALID_RESPONSE', message: '' } };
  }
  if (!envelope.ok) {
    return { ok: false, error: envelope.error ?? { code: 'REMOTE_FAILED', message: '' } };
  }
  return envelope.value && typeof envelope.value === 'object' ? envelope.value : envelope;
}

function LiveWaveform({ levelRef, capturing, label }) {
  const canvasRef = useRef(null);
  const barsRef = useRef(new Array(28).fill(0.08));

  useEffect(() => {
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

      const ctx = canvas.getContext('2d');
      if (!ctx) return;
      ctx.clearRect(0, 0, width, height);
      ctx.fillStyle = getComputedStyle(canvas).color || 'currentColor';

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

  return (
    <canvas
      ref={canvasRef}
      className="vim-waveform"
      data-capturing={capturing ? 'true' : 'false'}
      role="img"
      aria-label={label}
    />
  );
}

function MacVoiceInput({ sessionId, inputActions, locked, onActiveChange, bridge, t }) {
  // idle | preparing | listening | capturing | transcribing | stopping | feedback
  const [phase, setPhase] = useState('idle');
  const [statusText, setStatusText] = useState('');
  const [errorMessage, setErrorMessage] = useState('');
  const [errorCode, setErrorCode] = useState('');
  const [pendingText, setPendingText] = useState('');

  const levelRef = useRef(0);
  const runIdRef = useRef(0);
  const activeSessionRef = useRef(null);
  const pollAbortRef = useRef(null);
  const webMicRef = useRef(null);
  const usingWebMicRef = useRef(false);
  const sendChainRef = useRef(Promise.resolve());
  const queuedChunksRef = useRef(0);
  const syncRef = useRef(createDraftSync());
  const inputActionsRef = useRef(inputActions);
  inputActionsRef.current = inputActions;

  const expanded = phase !== 'idle';
  useLayoutEffect(() => {
    onActiveChange(expanded);
    return () => { onActiveChange(false); };
  }, [expanded, onActiveChange]);

  const stopWebMic = (flush) => {
    const mic = webMicRef.current;
    webMicRef.current = null;
    if (!mic) return Promise.resolve();
    return mic.stop({ flush }).catch(() => {});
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
    setPendingText('');
    setErrorMessage('');
    setErrorCode('');
    setStatusText('');
    setPhase('idle');
    if (bridgeSessionId && bridge) {
      void invokeBridge(bridge, 'cancel', { sessionId: bridgeSessionId }).catch(() => {});
    }
  };

  const finishSession = async () => {
    const bridgeSessionId = activeSessionRef.current;
    if (!bridgeSessionId || !bridge) {
      cancelSession();
      return;
    }
    setPhase('stopping');
    setStatusText(t('stopping'));
    try {
      await stopWebMic(true);
      await sendChainRef.current;
      await invokeBridge(bridge, 'stop', { sessionId: bridgeSessionId });
    } catch {
      cancelSession();
    }
  };

  // Reset cleanly on conversation switch or unmount.
  useEffect(() => {
    cancelSession();
    return () => {
      const bridgeSessionId = activeSessionRef.current;
      activeSessionRef.current = null;
      void stopWebMic(false);
      stopLocally();
      if (bridgeSessionId && bridge) {
        void invokeBridge(bridge, 'cancel', { sessionId: bridgeSessionId }).catch(() => {});
      }
    };
  }, [sessionId]);

  // Clicking Send locks the composer but must NOT stop dictation: the session keeps
  // running and the user ends it by hand (stop button, Escape). While the composer is
  // locked the editor refuses edits, so anything recognized in that window is buffered
  // by the draft sync; once the composer unlocks, the stale spans of the sent draft are
  // dropped and the buffered text is flushed into the fresh draft.
  const lockedRef = useRef(locked);
  useEffect(() => {
    const wasLocked = lockedRef.current;
    lockedRef.current = locked;
    if (!wasLocked || locked) return;
    if (!activeSessionRef.current) return;
    syncRef.current.resetSpans();
    if (syncRef.current.flushPendingFallback(inputActionsRef.current)) {
      setPendingText('');
      setErrorMessage('');
      setErrorCode('');
    }
  }, [locked]);

  // Escape stops/cancels active dictation.
  useEffect(() => {
    if (!expanded) return undefined;
    const onKeyDown = (event) => {
      if (event.key === 'Escape') {
        event.preventDefault();
        if (phase === 'feedback') cancelSession();
        else void finishSession();
      }
    };
    document.addEventListener('keydown', onKeyDown);
    return () => document.removeEventListener('keydown', onKeyDown);
  }, [expanded, phase]);

  const startSession = async (preferredSource = 'auto') => {
    if (locked || activeSessionRef.current) return;
    if (!bridge) {
      setErrorCode('UNAVAILABLE');
      setErrorMessage(t('unavailable'));
      setPhase('feedback');
      return;
    }

    const runId = ++runIdRef.current;
    syncRef.current.reset();
    levelRef.current = 0;
    queuedChunksRef.current = 0;
    sendChainRef.current = Promise.resolve();
    setPendingText('');
    setErrorMessage('');
    setErrorCode('');

    const abort = new AbortController();
    pollAbortRef.current = abort;

    const canTryWebMic = preferredSource !== 'mac'
      && isWebMicAvailable()
      && typeof bridge.pushAudio === 'function';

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
      sendChainRef.current = sendChainRef.current
        .then(async () => {
          queuedChunksRef.current = Math.max(0, queuedChunksRef.current - 1);
          if (runId !== runIdRef.current || pushAudioFailed) return;
          const res = await invokeBridge(bridge, 'pushAudio', { sessionId: sid, pcm16Base64 }, abort.signal);
          if (!res?.ok && runId === runIdRef.current && !abort.signal.aborted) {
            const code = String(res?.error?.code || '');
            if (code.includes('not-found') || code === 'UNAVAILABLE') {
              pushAudioFailed = true;
              activeSessionRef.current = null;
              void stopWebMic(false);
              abort.abort();
              setErrorCode('HOST_OUTDATED');
              setErrorMessage(t('hostOutdated'));
              setPhase('feedback');
            }
          }
        })
        .catch(() => {
          queuedChunksRef.current = Math.max(0, queuedChunksRef.current - 1);
        });
    };

    if (canTryWebMic) {
      setStatusText(t('requestingMic'));
      setPhase('preparing');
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
            setErrorCode('MIC_ERROR');
            setErrorMessage(err.message);
            void finishSession();
          },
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
        if (micError?.code === 'MIC_UNAVAILABLE') {
          useWebMic = false;
          usingWebMicRef.current = false;
        } else {
          setErrorCode(micError?.code || 'MIC_DENIED');
          setErrorMessage(micError instanceof Error ? micError.message : t('unavailable'));
          setPhase('feedback');
          return;
        }
      }
    }

    setStatusText(t('preparing'));
    setPhase('preparing');

    try {
      const started = await invokeBridge(
        bridge,
        'start',
        {
          clientId: `dsh:${sessionId}`,
          audioSource: useWebMic ? 'client' : 'mac',
        },
        abort.signal,
      );
      if (runId !== runIdRef.current) {
        if (started?.ok && started.sessionId) {
          void invokeBridge(bridge, 'cancel', { sessionId: started.sessionId }).catch(() => {});
        }
        await stopWebMic(false);
        return;
      }
      if (!started?.ok || !started.sessionId) {
        await stopWebMic(false);
        setErrorCode(started?.error?.code || 'START_FAILED');
        setErrorMessage(started?.error?.message || t('unavailable'));
        setPhase('feedback');
        return;
      }

      const bridgeSessionId = started.sessionId;
      activeSessionRef.current = bridgeSessionId;
      let cursor = Number(started.seq || 0);
      setPhase('listening');
      setStatusText(t('listening'));

      // Flush any audio captured during startup handshake.
      while (earlyChunks.length > 0) {
        enqueueChunk(earlyChunks.shift());
      }

      while (runId === runIdRef.current && activeSessionRef.current === bridgeSessionId) {
        const res = await invokeBridge(
          bridge,
          'poll',
          { sessionId: bridgeSessionId, after: cursor, waitMs: 12000 },
          abort.signal,
        );
        if (runId !== runIdRef.current) return;

        if (!res?.ok) {
          if (res?.error?.code === 'ABORTED' || abort.signal.aborted) return;
          activeSessionRef.current = null;
          await stopWebMic(false);
          setErrorCode(res?.error?.code || 'POLL_FAILED');
          setErrorMessage(res?.error?.message || t('unavailable'));
          setPhase('feedback');
          return;
        }

        if (!usingWebMicRef.current && typeof res.level === 'number') {
          levelRef.current = res.level;
        }
        if (typeof res.seq === 'number' && res.seq > cursor) cursor = res.seq;

        let terminalError = '';
        let sawStopped = false;

        for (const ev of Array.isArray(res.events) ? res.events : []) {
          if (typeof ev.seq === 'number' && ev.seq > cursor) cursor = ev.seq;

          if (ev.type === 'utterance') {
            // Text recognized while the composer was locked is buffered; flush it as
            // soon as the editor accepts edits again, before the new utterance lands.
            if (syncRef.current.getPendingFallback()
              && syncRef.current.flushPendingFallback(inputActionsRef.current)) {
              setPendingText('');
            }
            const outcome = syncRef.current.applyUtterance(ev, inputActionsRef.current);
            if (outcome.pendingFallback) {
              setPendingText(outcome.pendingFallback);
            }
          } else if (ev.type === 'phase') {
            if (ev.phase === 'capturing') {
              setPhase('capturing');
              setStatusText(ev.statusLine || t('capturing'));
            } else if (ev.phase === 'transcribing') {
              setPhase('transcribing');
              setStatusText(ev.statusLine || t('transcribing'));
            } else if (ev.phase === 'preparing') {
              setPhase('preparing');
              setStatusText(ev.statusLine || t('preparing'));
            } else if (ev.phase === 'listening') {
              setPhase('listening');
              setStatusText(ev.statusLine || t('listening'));
            }
          } else if (ev.type === 'error') {
            terminalError = ev.message || t('unavailable');
          } else if (ev.type === 'stopped') {
            sawStopped = true;
          }
        }

        if (sawStopped || res.active === false) {
          activeSessionRef.current = null;
          await stopWebMic(false);
          levelRef.current = 0;
          const remaining = syncRef.current.getPendingFallback();
          if (terminalError) {
            setErrorCode('VOICE_ERROR');
            setErrorMessage(terminalError);
            setPhase('feedback');
          } else if (remaining) {
            setPendingText(remaining);
            setErrorMessage(t('conflict'));
            setPhase('feedback');
          } else {
            setPhase('idle');
            setStatusText('');
          }
          return;
        }
      }
    } catch (error) {
      if (runId !== runIdRef.current) return;
      activeSessionRef.current = null;
      await stopWebMic(false);
      levelRef.current = 0;
      setErrorCode('FAILED');
      setErrorMessage(error instanceof Error ? error.message : String(error));
      setPhase('feedback');
    }
  };

  if (!expanded) {
    return (
      <Tooltip label={t('tooltip')} side="top" portal>
        <span className="vim-trigger-anchor">
          <Button
            type="button"
            className="vim-trigger"
            size="sm"
            disabled={locked}
            aria-label={t('start')}
            onMouseDown={(event) => { event.preventDefault(); }}
            onClick={() => { void startSession('auto'); }}
          >
            <IconMicrophoneOutlineRegular size={18} />
          </Button>
        </span>
      </Tooltip>
    );
  }

  const isWavePhase = phase === 'listening' || phase === 'capturing';
  const showMacMicFallback = phase === 'feedback' && !pendingText
    && (errorCode === 'MIC_DENIED' || errorCode === 'MIC_ERROR' || errorCode === 'HOST_OUTDATED');
  const showSettingsBtn = phase === 'feedback' && !pendingText
    && !showMacMicFallback && errorCode !== 'APP_NOT_FOUND';

  return (
    <div className="vim-capture-row" data-voice-mac-phase={phase}>
      <Tooltip label={phase === 'feedback' ? t('dismiss') : t('cancel')} side="top" portal>
        <Button
          type="button"
          className="vim-round-btn"
          size="sm"
          aria-label={phase === 'feedback' ? t('dismiss') : t('cancel')}
          onMouseDown={(event) => { event.preventDefault(); }}
          onClick={cancelSession}
        >
          <IconCloseOutlineRegular size={14} />
        </Button>
      </Tooltip>

      {isWavePhase ? (
        <div className="vim-waveform-wrap">
          <LiveWaveform
            levelRef={levelRef}
            capturing={phase === 'capturing'}
            label={statusText || t('listening')}
          />
          <span className="vim-status-pill" role="status" title={statusText}>
            {statusText}
          </span>
        </div>
      ) : (
        <span
          className="vim-message"
          role="status"
          data-error={phase === 'feedback' && !pendingText ? 'true' : 'false'}
          title={pendingText || errorMessage || statusText}
        >
          {(phase === 'preparing' || phase === 'transcribing' || phase === 'stopping') && (
            <StateDot state="ongoing" />
          )}
          {phase === 'feedback' ? (errorMessage || t('unavailable')) : (statusText || t('preparing'))}
        </span>
      )}

      {phase !== 'feedback' && phase !== 'stopping' && (
        <Tooltip label={t('stop')} side="top" portal>
          <Button
            type="button"
            className="vim-stop-btn"
            size="sm"
            aria-label={t('stop')}
            onMouseDown={(event) => { event.preventDefault(); }}
            onClick={() => { void finishSession(); }}
          >
            <IconStopFillRegular size={14} />
          </Button>
        </Tooltip>
      )}

      {phase === 'feedback' && pendingText && (
        <Button
          type="button"
          className="vim-inline-action"
          size="sm"
          onMouseDown={(event) => { event.preventDefault(); }}
          onClick={() => {
            if (syncRef.current.flushPendingFallback(inputActions)) {
              setPendingText('');
              setErrorMessage('');
              setPhase('idle');
            }
          }}
        >
          {t('insert')}
        </Button>
      )}

      {showMacMicFallback && (
        <Button
          type="button"
          className="vim-inline-action"
          size="sm"
          onMouseDown={(event) => { event.preventDefault(); }}
          onClick={() => { void startSession('mac'); }}
        >
          {t('useMacMic')}
        </Button>
      )}

      {showSettingsBtn && (
        <Button
          type="button"
          className="vim-inline-action"
          size="sm"
          onMouseDown={(event) => { event.preventDefault(); }}
          onClick={() => { void invokeBridge(bridge, 'openSettings', {}); }}
        >
          {t('openSettings')}
        </Button>
      )}

      {phase === 'feedback' && !pendingText && (
        <Tooltip label={t('retry')} side="top" portal>
          <Button
            type="button"
            className="vim-round-btn"
            size="sm"
            aria-label={t('retry')}
            disabled={locked}
            onMouseDown={(event) => { event.preventDefault(); }}
            onClick={() => { void startSession('auto'); }}
          >
            <IconMicrophoneOutlineRegular size={18} />
          </Button>
        </Tooltip>
      )}
    </div>
  );
}

function ensureStyles() {
  if (typeof document === 'undefined') return () => {};
  let style = document.getElementById(STYLE_ID);
  if (!style) {
    style = document.createElement('style');
    style.id = STYLE_ID;
    style.textContent = STYLE_CSS;
    document.head.appendChild(style);
  }
  return () => {
    const existing = document.getElementById(STYLE_ID);
    if (existing) existing.remove();
  };
}

export const inject = ['remote', 'slots', 'locale'];

export async function apply(ctx) {
  const releaseRemote = await ctx.remote.$mount(contribution);
  ctx.effect(() => releaseRemote);
  ctx.effect(() => ensureStyles());
  ctx.effect(() => ctx.locale.register(NS, { zh, en }));

  await ctx.plugin({
    name: `${contribution.package}/ui`,
    inject: ['slots', 'locale', `remote.${SERVICE}`],
    apply(uiCtx) {
      const bridge = uiCtx.remote[SERVICE];
      uiCtx.effect(() => uiCtx.slots.inject('conversation.input.activity', () => uiCtx.slots.register({
        name: 'conversation.input.activity',
        locale: NS,
        priority: ACTIVITY_SLOT_PRIORITY,
        inject: () => ({ bridge }),
      }, MacVoiceInput)));
    },
  });
}
