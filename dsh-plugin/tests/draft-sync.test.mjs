import test from 'node:test';
import assert from 'node:assert/strict';
import { createDraftSync } from '../src/draft-sync.js';

function createMockComposer(initialText = '', initialCaret = initialText.length) {
  let text = initialText;
  let caretStart = initialCaret;
  let caretEnd = initialCaret;
  let rev = 1;
  let locked = false;

  const actions = {
    captureInsertion() {
      return { start: caretStart, end: caretEnd, draftRev: rev };
    },
    insertText(incoming, span) {
      if (locked) return false;
      if (span.draftRev !== rev) return false;
      text = text.slice(0, span.start) + incoming + text.slice(span.end);
      caretStart = span.start + incoming.length;
      caretEnd = caretStart;
      rev += 1;
      return true;
    },
  };

  return {
    actions,
    getText: () => text,
    getRev: () => rev,
    setLocked: (value) => { locked = value; },
    userTypeAtEnd(extra) {
      text += extra;
      caretStart = text.length;
      caretEnd = text.length;
      rev += 1;
    },
    setSelection(start, end = start) {
      caretStart = start;
      caretEnd = end;
    },
    sendDraft() {
      text = '';
      caretStart = 0;
      caretEnd = 0;
      rev += 1;
    },
  };
}

test('streams partial -> draft -> polished final in place inside existing text', () => {
  const composer = createMockComposer('前缀  后缀', 3);
  const sync = createDraftSync();

  sync.applyUtterance({ utteranceId: 'u1', stage: 'partial', text: '你好', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '前缀 你好 后缀');

  sync.applyUtterance({ utteranceId: 'u1', stage: 'partial', text: '你好世界', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '前缀 你好世界 后缀');

  sync.applyUtterance({ utteranceId: 'u1', stage: 'draft', text: '你好世界啊', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '前缀 你好世界啊 后缀');

  sync.applyUtterance({ utteranceId: 'u1', stage: 'final', text: '你好，世界！', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '前缀 你好，世界！ 后缀');
});

test('handles async out-of-order LLM polish for U1 after U2 starts, and appends U3 after U2', () => {
  const composer = createMockComposer('');
  const sync = createDraftSync();

  sync.applyUtterance({ utteranceId: 'u1', stage: 'draft', text: '第一句原始', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '第一句原始');

  sync.applyUtterance({ utteranceId: 'u2', stage: 'partial', text: '第二句', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '第一句原始第二句');

  // U1 polish returns after U2 already started streaming.
  sync.applyUtterance({ utteranceId: 'u1', stage: 'final', text: '第一句已润色。', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '第一句已润色。第二句');

  // U2 finishes cleanly at its shifted offset.
  sync.applyUtterance({ utteranceId: 'u2', stage: 'final', text: '第二句完整。', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '第一句已润色。第二句完整。');

  // U3 appends AFTER U2, not between U1 and U2.
  sync.applyUtterance({ utteranceId: 'u3', stage: 'final', text: '第三句。', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '第一句已润色。第二句完整。第三句。');
});

test('preserves manual user edits without overwriting mid-stream', () => {
  const composer = createMockComposer('');
  const sync = createDraftSync();

  sync.applyUtterance({ utteranceId: 'u1', stage: 'draft', text: '原始草稿', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '原始草稿');

  // User manually edits the draft while polish is in flight.
  composer.userTypeAtEnd('（手改）');
  assert.equal(composer.getText(), '原始草稿（手改）');

  const res = sync.applyUtterance({ utteranceId: 'u1', stage: 'final', text: '模型润色稿', glue: '' }, composer.actions);
  assert.equal(res.applied, false);
  assert.equal(composer.getText(), '原始草稿（手改）');

  // Subsequent new utterance appends cleanly at the user's current caret.
  sync.applyUtterance({ utteranceId: 'u2', stage: 'final', text: '下一句', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '原始草稿（手改）下一句');
});

test('removes cancelled partial when final text is empty', () => {
  const composer = createMockComposer('开头');
  const sync = createDraftSync();

  sync.applyUtterance({ utteranceId: 'u1', stage: 'partial', text: '杂音', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '开头杂音');

  sync.applyUtterance({ utteranceId: 'u1', stage: 'final', text: '', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '开头');
});

test('captures pending fallback when editor is locked and flushes once unlocked', () => {
  const composer = createMockComposer('已有');
  const sync = createDraftSync();
  composer.setLocked(true);

  const res = sync.applyUtterance({ utteranceId: 'u1', stage: 'final', text: '新内容', glue: '' }, composer.actions);
  assert.equal(res.applied, false);
  assert.equal(sync.getPendingFallback(), '新内容');

  composer.setLocked(false);
  assert.equal(sync.flushPendingFallback(composer.actions), true);
  assert.equal(sync.getPendingFallback(), '');
  assert.equal(composer.getText(), '已有新内容');
});

test('keeps dictating after Send and flushes the buffered text into the fresh draft', () => {
  const composer = createMockComposer('');
  const sync = createDraftSync();

  sync.applyUtterance({ utteranceId: 'u1', stage: 'final', text: '要发送的内容', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '要发送的内容');

  // Clicking Send locks the composer and replaces the sent draft with an empty one.
  composer.setLocked(true);
  composer.sendDraft();

  // Dictation is still running: text recognized while locked cannot be written yet.
  const locked = sync.applyUtterance({ utteranceId: 'u2', stage: 'final', text: '发送之后说的', glue: '' }, composer.actions);
  assert.equal(locked.applied, false);
  assert.equal(sync.getPendingFallback(), '发送之后说的');
  assert.equal(composer.getText(), '');

  // The composer unlocks: stale spans of the sent draft are dropped, the buffer is kept.
  composer.setLocked(false);
  sync.resetSpans();
  assert.equal(sync.getPendingFallback(), '发送之后说的');

  // The buffer lands in the new draft.
  assert.equal(sync.flushPendingFallback(composer.actions), true);
  assert.equal(composer.getText(), '发送之后说的');

  // The next utterance continues in the same new draft.
  sync.applyUtterance({ utteranceId: 'u3', stage: 'final', text: '再补一句', glue: '' }, composer.actions);
  assert.equal(composer.getText(), '发送之后说的再补一句');
});
