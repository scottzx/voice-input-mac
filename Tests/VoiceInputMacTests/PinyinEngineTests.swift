import XCTest
@testable import VoiceInputShared

final class PinyinEngineTests: XCTestCase {
    private func makeBundledEngine() throws -> PinyinEngine {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let tsvURL = root.appendingPathComponent("iOS/VoiceInputKeyboard/pinyin_lexicon.tsv")
        let content = try String(contentsOf: tsvURL, encoding: .utf8)
        return PinyinEngine(tsvContent: content)
    }

    func testSegmentsMandarinSyllablesAndExplicitApostrophe() throws {
        let engine = try makeBundledEngine()
        let s1 = engine.segment("nihao")
        XCTAssertEqual(s1.syllables, ["ni", "hao"])
        XCTAssertEqual(s1.remainder, "")

        let s2 = engine.segment("shurufa")
        XCTAssertEqual(s2.syllables, ["shu", "ru", "fa"])
        XCTAssertEqual(s2.remainder, "")

        let s3 = engine.segment("xi'an")
        XCTAssertEqual(s3.syllables, ["xi", "an"])
        XCTAssertEqual(s3.remainder, "")

        let s4 = engine.segment("nih")
        XCTAssertEqual(s4.syllables, ["ni"])
        XCTAssertEqual(s4.remainder, "h")
    }

    func testQueriesExactPhrasesPrefixCompletionAndInitials() throws {
        let engine = try makeBundledEngine()

        // Exact phrase
        let q1 = engine.query("nihao")
        XCTAssertEqual(q1.displayPinyin, "ni'hao")
        XCTAssertEqual(q1.candidates.first?.text, "你好")
        XCTAssertEqual(q1.candidates.first?.consumedCount, 5)

        // Prefix completion ("nih" -> "你好")
        let q2 = engine.query("nih")
        XCTAssertEqual(q2.displayPinyin, "ni'h")
        XCTAssertTrue(q2.candidates.prefix(4).contains(where: { $0.text == "你好" }))

        // 简拼 initials ("srf" -> "输入法")
        let q3 = engine.query("srf")
        XCTAssertTrue(q3.candidates.prefix(6).contains(where: { $0.text == "输入法" }))

        // v -> ü ("lv" -> 绿/滤, "nv" -> 女, "lve" -> 略)
        XCTAssertTrue(engine.query("lv").candidates.prefix(4).contains(where: { $0.text == "绿" }))
        XCTAssertEqual(engine.query("nv").candidates.first?.text, "女")
        XCTAssertEqual(engine.query("lve").candidates.first?.text, "略")
    }

    func testComposesMultiWordSentenceAndSupportsPartialSelection() throws {
        let engine = try makeBundledEngine()

        // Multi-word DP composition: "woxiangxiugai" -> "我想修改"
        let q = engine.query("woxiangxiugai")
        XCTAssertEqual(q.displayPinyin, "wo'xiang'xiu'gai")
        XCTAssertTrue(q.candidates.prefix(3).contains(where: { $0.text == "我想修改" }), "got: \(q.candidates.prefix(5))")

        // Partial selection: during "nihaoma", selecting "你好" consumes 5 chars, leaving "ma"
        let qPartial = engine.query("nihaoma")
        guard let niHao = qPartial.candidates.first(where: { $0.text == "你好" }) else {
            return XCTFail("Expected partial phrase '你好' in \(qPartial.candidates)")
        }
        XCTAssertEqual(niHao.consumedCount, 5)
        let remaining = String("nihaoma".dropFirst(niHao.consumedCount))
        XCTAssertEqual(remaining, "ma")
    }

    func testUserFrequencyBoostPromotesChosenCandidate() throws {
        let engine = try makeBundledEngine()
        let before = engine.query("shi").candidates
        XCTAssertEqual(before.first?.text, "是")

        engine.recordSelection("试")
        engine.recordSelection("试")
        let after = engine.query("shi").candidates
        XCTAssertEqual(after.first?.text, "试")
    }
}
