/**
 * Pure draft synchronization engine for continuous streaming dictation inside
 * DSH's Lexical composer (`inputActions.captureInsertion` / `insertText`).
 *
 * Supports:
 * - Real-time monotonic `.partial` updates in place
 * - Instant `.draft` replacement followed by asynchronous LLM `.final` polish
 * - Out-of-order `.final` polish for an earlier utterance even after a newer
 *   utterance has already begun streaming after it (adjusts trailing spans)
 * - User-edit preservation: if the user manually edits the draft mid-stream,
 *   existing spans are frozen instead of overwriting manual edits.
 */
export function createDraftSync() {
  /** @type {Array<{ utteranceId: string, start: number, end: number, text: string, finalized: boolean }>} */
  let spans = [];
  /** @type {number | null} */
  let lastRev = null;
  let pendingFallback = '';

  function trimOldFinalized() {
    while (spans.length > 12 && spans[0].finalized) {
      spans.shift();
    }
  }

  function applyUtterance(event, inputActions) {
    const utteranceId = String(event?.utteranceId || '');
    const stage = String(event?.stage || 'final');
    const rawText = typeof event?.text === 'string' ? event.text : '';
    const glue = typeof event?.glue === 'string' ? event.glue : '';
    const payload = rawText ? `${glue}${rawText}` : '';

    if (!utteranceId) return { applied: false, pendingFallback };

    const existingIndex = spans.findIndex((item) => item.utteranceId === utteranceId);
    const caret = inputActions.captureInsertion();
    const unmodifiedSinceUs = lastRev !== null && caret.draftRev === lastRev;

    if (existingIndex !== -1) {
      const entry = spans[existingIndex];
      if (payload === entry.text) {
        if (stage === 'final') entry.finalized = true;
        trimOldFinalized();
        return { applied: true, pendingFallback };
      }

      if (unmodifiedSinceUs) {
        const oldEnd = entry.end;
        const ok = inputActions.insertText(payload, {
          start: entry.start,
          end: entry.end,
          draftRev: caret.draftRev,
        });
        if (ok) {
          const delta = payload.length - (entry.end - entry.start);
          entry.end = entry.start + payload.length;
          entry.text = payload;
          if (stage === 'final') entry.finalized = true;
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

      // The user manually edited the draft; freeze existing spans so we never overwrite their edits.
      spans = [];
      lastRev = null;
      return { applied: false, pendingFallback };
    }

    // Brand new utterance.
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
        finalized: stage === 'final',
      });
      lastRev = inputActions.captureInsertion().draftRev;
      trimOldFinalized();
      return { applied: true, pendingFallback };
    }

    if (stage === 'final') {
      pendingFallback = pendingFallback ? `${pendingFallback}${payload}` : payload;
    }
    return { applied: false, pendingFallback };
  }

  function flushPendingFallback(inputActions) {
    if (!pendingFallback) return true;
    const ok = inputActions.insertText(pendingFallback, inputActions.captureInsertion());
    if (ok) {
      pendingFallback = '';
      spans = [];
      lastRev = inputActions.captureInsertion().draftRev;
    }
    return ok;
  }

  function reset() {
    spans = [];
    lastRev = null;
    pendingFallback = '';
  }

  /**
   * Drop the span anchors of a replaced draft (e.g. the user sent the message and the
   * composer started a new draft) without losing text buffered while the editor
   * refused edits. The next utterance re-anchors at the current caret.
   */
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
    getSpans: () => spans.map((item) => ({ ...item })),
  };
}
