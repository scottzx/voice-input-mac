import XCTest
@testable import VoiceInputCore
@testable import VoiceInputShared

final class TextInserterTests: XCTestCase {
    func testVerifiedAXDirectWriteSkipsClipboard() {
        var axWritten: [String] = []
        XCTAssertTrue(TextInserter.insert("原生输入测试", isTrusted: true, viaAX: {
            axWritten.append($0)
            return true
        }, viaClipboard: { _ in
            XCTFail("验证通过的 AX 原生直写不应再触碰剪贴板")
            return true
        }))
        XCTAssertEqual(axWritten, ["原生输入测试"])
    }

    func testUnsupportedOrUnverifiedAXFallsBackToClipboard() {
        let text = "识别后的问题 👋\n第二行"
        var calls: [String] = []
        var pasted: [String] = []
        XCTAssertTrue(TextInserter.insert(text, isTrusted: true, viaAX: { _ in
            calls.append("AX")
            return false
        }, viaClipboard: {
            calls.append("paste")
            pasted.append($0)
            return true
        }))
        XCTAssertEqual(calls, ["AX", "paste"])
        XCTAssertEqual(pasted, [text])
    }

    func testEvaluateAXDirectWriteVerifiesNativeInsertAndReplace() {
        // Insert at caret with Emoji (UTF-16 surrogate pair length = 2)
        let insertOutcome = TextInserter.evaluateAXDirectWrite(
            writtenText: "你好👋",
            beforeValue: "前缀后缀",
            beforeRange: NSRange(location: 2, length: 0),
            afterValue: "前缀你好👋后缀",
            afterRange: NSRange(location: 6, length: 0)
        )
        XCTAssertEqual(insertOutcome, .verified)

        // Replace selected range via kAXSelectedTextAttribute
        let replaceOutcome = TextInserter.evaluateAXDirectWrite(
            writtenText: "润色后",
            beforeValue: "前面旧文本尾巴",
            beforeRange: NSRange(location: 2, length: 3),
            afterValue: "前面润色后尾巴",
            afterRange: NSRange(location: 5, length: 0)
        )
        XCTAssertEqual(replaceOutcome, .verified)

        // Chromium/Electron silent no-op -> must fall back to paste
        let silentNoOp = TextInserter.evaluateAXDirectWrite(
            writtenText: "网页输入测试",
            beforeValue: "已有内容",
            beforeRange: NSRange(location: 4, length: 0),
            afterValue: "已有内容",
            afterRange: NSRange(location: 4, length: 0)
        )
        XCTAssertEqual(silentNoOp, .unchangedFallbackToPaste)

        // App mutated/reformatted text -> must not double insert
        let reformatted = TextInserter.evaluateAXDirectWrite(
            writtenText: "hello",
            beforeValue: "",
            beforeRange: NSRange(location: 0, length: 0),
            afterValue: "Hello",
            afterRange: NSRange(location: 5, length: 0)
        )
        XCTAssertEqual(reformatted, .mutatedDoNotDoubleInsert)
    }

    func testClipboardFailureIsReported() {
        XCTAssertFalse(TextInserter.insert("你好", isTrusted: true, viaAX: { _ in false }, viaClipboard: { _ in false }))
    }

    func testAXWriteIgnoredWithMovedCaretFallsBackToPaste() {
        // Chromium/Electron apps often collapse or move the caret when they swallow an AX write.
        // The text itself is unchanged, so the write never landed and the ⌘V fallback must run —
        // otherwise the recognised sentence silently disappears from the screen.
        let outcome = TextInserter.evaluateAXDirectWrite(
            writtenText: "识别内容",
            beforeValue: "已有内容",
            beforeRange: NSRange(location: 4, length: 0),
            afterValue: "已有内容",
            afterRange: NSRange(location: 0, length: 0)
        )
        XCTAssertEqual(outcome, .unchangedFallbackToPaste)
    }

    func testAXWriteAppliedWithMovedCaretIsVerified() {
        // The app inserted the text but moved the caret (auto spacing, IME, …): treat it as
        // applied so the same text is never pasted a second time.
        let outcome = TextInserter.evaluateAXDirectWrite(
            writtenText: "识别内容",
            beforeValue: "已有内容",
            beforeRange: NSRange(location: 4, length: 0),
            afterValue: "已有内容识别内容",
            afterRange: NSRange(location: 0, length: 0)
        )
        XCTAssertEqual(outcome, .verified)
    }

    func testNoPermissionDoesNotAttemptInsertion() {
        XCTAssertFalse(TextInserter.insert("你好", isTrusted: false, viaAX: { _ in
            XCTFail("没有辅助功能权限")
            return true
        }, viaClipboard: { _ in
            XCTFail("没有辅助功能权限")
            return true
        }))
    }

    func testEmptyTextDoesNotAttemptInsertion() {
        XCTAssertTrue(TextInserter.insert("", isTrusted: false, viaAX: { _ in
            XCTFail("空文本无需写入")
            return false
        }, viaClipboard: { _ in
            XCTFail("空文本无需粘贴")
            return false
        }))
    }

    @MainActor
    func testApplySerializesReplaceBeforeSubsequentInsertAndWaitUntilIdle() async {
        var events: [String] = []
        let inserter = TextInserter(
            pasteSettleSeconds: 0.015,
            backspaceBatchSize: 20,
            backspaceBatchDelaySeconds: 0.005,
            backspaceSettleProvider: { _ in 0.025 },
            deleteExecutor: { count in
                events.append("del:\(count)")
                return true
            },
            insertExecutor: { text in
                events.append("ins:\(text)")
                return true
            }
        )

        // Simulate utterance 1 `.final` replacing 20 chars immediately followed by utterance 2 `.draft` inserting.
        XCTAssertTrue(inserter.apply(.replace(deleteCount: 20, insertText: "第一句润色")))
        XCTAssertTrue(inserter.apply(.insert("第二句草稿")))
        XCTAssertTrue(inserter.hasPendingOperations)

        await inserter.waitUntilIdle()

        XCTAssertFalse(inserter.hasPendingOperations)
        XCTAssertEqual(events, ["del:20", "ins:第一句润色", "ins:第二句草稿"])
    }

    @MainActor
    func testApplyUsesAtomicAXSelectionWithoutBackspacesWhenAvailable() async {
        var events: [String] = []
        let inserter = TextInserter(
            pasteSettleSeconds: 0.01,
            backspaceSettleProvider: { _ in 0.02 },
            selectTrailingExecutor: { target in
                events.append("select:\(target)")
                return true
            },
            deleteExecutor: { count in
                events.append("del:\(count)")
                return true
            },
            insertExecutor: { text in
                events.append("ins:\(text)")
                return true
            }
        )

        let oldTail = String(repeating: "测", count: 80)
        XCTAssertTrue(inserter.apply(.replace(deleteCount: 80, insertText: "润色后的整段文字"), expectedDeletedText: oldTail))
        await inserter.waitUntilIdle()

        XCTAssertEqual(inserter.lastReplaceMode, "axSelect")
        XCTAssertEqual(events, ["select:\(oldTail)", "ins:润色后的整段文字"])
    }

    @MainActor
    func testApplyReportsAcceptedWriteToTheCaller() async {
        var outcome: Bool?
        let inserter = TextInserter(
            pasteSettleSeconds: 0.01,
            backspaceSettleProvider: { _ in 0.02 },
            deleteExecutor: { _ in true },
            insertExecutor: { _ in true }
        )
        XCTAssertTrue(inserter.apply(.insert("写入成功")) { outcome = $0 })
        await inserter.waitUntilIdle()
        XCTAssertEqual(outcome, true)
    }

    @MainActor
    func testApplyReportsRefusedWriteToTheCaller() async {
        var outcome: Bool?
        let inserter = TextInserter(
            pasteSettleSeconds: 0.01,
            backspaceSettleProvider: { _ in 0.02 },
            deleteExecutor: { _ in true },
            insertExecutor: { _ in false }
        )
        XCTAssertTrue(inserter.apply(.insert("写不进去")) { outcome = $0 })
        await inserter.waitUntilIdle()
        XCTAssertEqual(outcome, false)
    }

    @MainActor
    func testApplyFallbackPacesBackspacesAndWaitsForAXDeletionBeforePasting() async {
        var events: [String] = []
        var readCalls = 0
        let inserter = TextInserter(
            pasteSettleSeconds: 0.01,
            backspaceBatchSize: 8,
            backspaceBatchDelaySeconds: 0.005,
            backspaceSettleProvider: { _ in 0.02 },
            selectTrailingExecutor: { _ in false },
            readBeforeCaretExecutor: { _ in
                readCalls += 1
                // Call 1: initial before-snapshot; Calls 2-3: Electron still draining backspaces; Call 4: deleted!
                if readCalls <= 3 {
                    return "保留前缀需要被替换的旧文本一共十八个字"
                }
                return "保留前缀"
            },
            deleteExecutor: { count in
                events.append("del:\(count)")
                return true
            },
            insertExecutor: { text in
                events.append("ins:\(text)")
                return true
            }
        )

        XCTAssertTrue(inserter.apply(.replace(deleteCount: 14, insertText: "替换后的新文本"), expectedDeletedText: "需要被替换的旧文本一共十八个字"))
        await inserter.waitUntilIdle()

        XCTAssertEqual(inserter.lastReplaceMode, "backspace")
        XCTAssertEqual(events, ["del:8", "del:6", "ins:替换后的新文本"])
        XCTAssertGreaterThanOrEqual(readCalls, 4)
    }
}
