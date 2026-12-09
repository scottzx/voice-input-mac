@testable import VoiceInputShared
import XCTest

final class InlineUtteranceEditorTests: XCTestCase {
    func testMonotonicPartialAppendUsesZeroBackspacesAndFinalUsesMinimalDiff() {
        let editor = InlineUtteranceEditor()
        var buffer = ""

        func apply(_ op: InlineTextOperation?) {
            guard let op else { return }
            switch op {
            case .insert(let s):
                buffer += s
            case .replace(let deleteCount, let insertText):
                buffer.removeLast(deleteCount)
                buffer += insertText
            }
        }

        // Partial 1: inserts "今天天气"
        let op1 = editor.apply(utteranceId: "u1", stage: .partial, rawASR: "今天天气", text: "今天天气", usedLLM: false) { _ in false }
        XCTAssertEqual(op1, .insert("今天天气"))
        apply(op1)

        // Partial 2: pure forward append works even if verifyTrailingText is unavailable (false)
        let op2 = editor.apply(utteranceId: "u1", stage: .partial, rawASR: "今天天气真不错", text: "今天天气真不错", usedLLM: false) { _ in false }
        XCTAssertEqual(op2, .insert("真不错"))
        apply(op2)
        XCTAssertEqual(buffer, "今天天气真不错")

        // Draft: adds trailing "啊"
        let op3 = editor.apply(utteranceId: "u1", stage: .draft, rawASR: "今天天气真不错啊", text: "今天天气真不错啊", usedLLM: false) { buffer.hasSuffix($0) }
        XCTAssertEqual(op3, .insert("啊"))
        apply(op3)
        XCTAssertEqual(buffer, "今天天气真不错啊")

        // Final (polished): replaces only trailing "啊" -> "。" (1 delete, 1 insert)
        let op4 = editor.apply(utteranceId: "u1", stage: .final, rawASR: "今天天气真不错啊", text: "今天天气真不错。", usedLLM: true) { buffer.hasSuffix($0) }
        XCTAssertEqual(op4, .replace(deleteCount: 1, insertText: "。"))
        apply(op4)
        XCTAssertEqual(buffer, "今天天气真不错。")
        XCTAssertNil(editor.activeUtterance)

        // Restore raw ASR reverts only "。" -> "啊"
        let opRestore = editor.restoreLastRawASR { buffer.hasSuffix($0) }
        XCTAssertEqual(opRestore, .replace(deleteCount: 1, insertText: "啊"))
        apply(opRestore)
        XCTAssertEqual(buffer, "今天天气真不错啊")
    }

    func testContextMismatchProtectsUserTextFromDeletion() {
        let editor = InlineUtteranceEditor()
        _ = editor.apply(utteranceId: "u1", stage: .draft, rawASR: "嗯你好啊", text: "嗯你好啊", usedLLM: false) { _ in true }

        // User moved cursor elsewhere so verifyTrailingText returns false -> must return nil!
        let op = editor.apply(utteranceId: "u1", stage: .final, rawASR: "嗯你好啊", text: "你好。", usedLLM: true) { _ in false }
        XCTAssertNil(op)
    }

    func testBackToBackSecondUtterancePreventsStaleFirstFinalFromCorrupting() {
        let editor = InlineUtteranceEditor()
        var buffer = ""
        func apply(_ op: InlineTextOperation?) {
            guard let op else { return }
            switch op {
            case .insert(let s): buffer += s
            case .replace(let d, let s): buffer.removeLast(d); buffer += s
            }
        }

        apply(editor.apply(utteranceId: "u1", stage: .draft, rawASR: "嗯第一句", text: "嗯第一句", usedLLM: false) { buffer.hasSuffix($0) })
        // User starts speaking u2 before u1 finishes polishing
        apply(editor.apply(utteranceId: "u2", stage: .partial, rawASR: "第二句", text: "第二句", usedLLM: false) { buffer.hasSuffix($0) })
        XCTAssertEqual(buffer, "嗯第一句第二句")

        // Late u1 final arrives while u2 is active -> must safely skip so u2 isn't deleted!
        let staleOp = editor.apply(utteranceId: "u1", stage: .final, rawASR: "嗯第一句", text: "第一句。", usedLLM: true) { buffer.hasSuffix($0) }
        XCTAssertNil(staleOp)
        XCTAssertEqual(buffer, "嗯第一句第二句")

        // u2 finalizes normally
        apply(editor.apply(utteranceId: "u2", stage: .final, rawASR: "第二句", text: "第二句。", usedLLM: true) { buffer.hasSuffix($0) })
        XCTAssertEqual(buffer, "嗯第一句第二句。")
    }

    func testDraftDefersLargeBackwardRewriteUntilFinal() {
        let editor = InlineUtteranceEditor()
        var buffer = ""
        func apply(_ op: InlineTextOperation?) {
            guard let op else { return }
            switch op {
            case .insert(let s): buffer += s
            case .replace(let d, let s): buffer.removeLast(d); buffer += s
            }
        }

        // Partial streams 15 characters cleanly forward
        apply(editor.apply(utteranceId: "u1", stage: .partial, rawASR: "就是如果说话够快识别到一些以后", text: "就是如果说话够快识别到一些以后", usedLLM: false) { buffer.hasSuffix($0) })
        XCTAssertEqual(buffer, "就是如果说话够快识别到一些以后")

        // Draft shifts character #2 (would require 13 backspaces right before LLM polish) -> deferred!
        let draftOp = editor.apply(utteranceId: "u1", stage: .draft, rawASR: "就是我如果说话够快识别到一些以后", text: "就是我如果说话够快识别到一些以后", usedLLM: false) { buffer.hasSuffix($0) }
        XCTAssertNil(draftOp, "Large backward rewrite on .draft should be deferred to .final")
        XCTAssertEqual(buffer, "就是如果说话够快识别到一些以后")

        // Final applies ONE single clean diff against the actual buffer content
        let finalOp = editor.apply(utteranceId: "u1", stage: .final, rawASR: "就是我如果说话够快识别到一些以后", text: "就是我如果说话够快，识别到一些以后。", usedLLM: true) { buffer.hasSuffix($0) }
        XCTAssertEqual(editor.lastReplacedText, "如果说话够快识别到一些以后")
        apply(finalOp)
        XCTAssertEqual(buffer, "就是我如果说话够快，识别到一些以后。")
    }
}
