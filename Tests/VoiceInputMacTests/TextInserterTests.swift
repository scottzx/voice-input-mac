import XCTest
@testable import VoiceInputCore
@testable import VoiceInputShared

final class TextInserterTests: XCTestCase {
    func testUnsupportedAXUsesClipboardForWebEditor() {
        let text = "识别后的问题 👋\n第二行"
        var pasted: [String] = []
        XCTAssertTrue(TextInserter.insert(text, isTrusted: true, viaAX: { _ in false }, viaClipboard: {
            pasted.append($0)
            return true
        }))
        XCTAssertEqual(pasted, [text])
    }

    func testWebEditorUsesPasteEvenWhenAXWouldReportSuccess() {
        var pasted: [String] = []
        XCTAssertTrue(TextInserter.insert("网页输入测试", isTrusted: true, viaAX: { _ in
            XCTFail("网页 AX 的成功返回不能证明文字已插入")
            return true
        }, viaClipboard: {
            pasted.append($0)
            return true
        }))
        XCTAssertEqual(pasted, ["网页输入测试"])
    }

    func testFailedPasteRequestFallsBackToAX() {
        var calls: [String] = []
        XCTAssertTrue(TextInserter.insert("你好", isTrusted: true, viaAX: { _ in
            calls.append("AX")
            return true
        }, viaClipboard: { _ in
            calls.append("paste")
            return false
        }))
        XCTAssertEqual(calls, ["paste", "AX"])
    }

    func testClipboardFailureIsReported() {
        XCTAssertFalse(TextInserter.insert("你好", isTrusted: true, viaAX: { _ in false }, viaClipboard: { _ in false }))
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
