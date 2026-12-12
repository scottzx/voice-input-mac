import XCTest
@testable import VoiceInputShared

final class PinyinEngineTests: XCTestCase {
    private func bundledLexiconText() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let tsvURL = root.appendingPathComponent("iOS/VoiceInputKeyboard/pinyin_lexicon.tsv")
        return try String(contentsOf: tsvURL, encoding: .utf8)
    }

    private func makeBundledEngine() throws -> PinyinEngine {
        PinyinEngine(tsvContent: try bundledLexiconText())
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

    func testFuzzyPinyinPhrasesAndSingleCharsRankBehindExact() throws {
        let engine = try makeBundledEngine()

        // s <-> sh: "surufa" -> "输入法"
        let q1 = engine.query("surufa")
        XCTAssertTrue(q1.candidates.prefix(3).contains(where: { $0.text == "输入法" }), "got: \(q1.candidates.prefix(5))")

        // en <-> eng: "womeng" -> "我们"
        let q2 = engine.query("womeng")
        XCTAssertTrue(q2.candidates.prefix(3).contains(where: { $0.text == "我们" }), "got: \(q2.candidates.prefix(5))")

        // z <-> zh: "zongguo" -> "中国"
        let q3 = engine.query("zongguo")
        XCTAssertTrue(q3.candidates.prefix(3).contains(where: { $0.text == "中国" }), "got: \(q3.candidates.prefix(5))")

        // Single-char fuzzy: "si" keeps exact "si" chars ahead, and still offers the fuzzy "是".
        // The words that start with "si" now sit between the top characters and the fuzzy
        // neighbours, so the fuzzy candidate moved further down the list.
        let q4 = engine.query("si")
        XCTAssertTrue(["斯", "四", "司", "思"].contains(q4.candidates.first?.text ?? ""))
        XCTAssertTrue(q4.candidates.prefix(20).contains(where: { $0.text == "是" }), "got: \(q4.candidates.prefix(20))")

        // Non-transitive guard: n must NOT match r ("ni" must not suggest "日")
        let q5 = engine.query("ni")
        XCTAssertFalse(q5.candidates.prefix(14).contains(where: { $0.text == "日" }))
    }

    func testContinuousMultiWordFuzzyAndTrailingPrefixComposition() throws {
        let engine = try makeBundledEngine()

        // Continuous 3-word exact + fuzzy: "womengxianzaikaishi" -> "我们现在开始"
        let q1 = engine.query("womengxianzaikaishi")
        XCTAssertTrue(
            q1.candidates.prefix(3).contains(where: { $0.text == "我们现在开始" }),
            "got: \(q1.candidates.prefix(6))"
        )
        // Partial fuzzy prefix selection: "我们" consumes "womeng" (6 chars), leaving "xianzaikaishi"
        guard let women = q1.candidates.first(where: { $0.text == "我们" }) else {
            return XCTFail("Expected partial fuzzy prefix '我们' in \(q1.candidates)")
        }
        XCTAssertEqual(women.consumedCount, 6)

        // Trailing incomplete syllable multi-word completion: "woxiangxiug" -> "我想修改"
        let q2 = engine.query("woxiangxiug")
        XCTAssertTrue(
            q2.candidates.prefix(4).contains(where: { $0.text == "我想修改" }),
            "got: \(q2.candidates.prefix(6))"
        )

        // Multi-word continuous 简拼 initials: "wmxz" -> "我们现在"
        let q3 = engine.query("wmxz")
        XCTAssertTrue(
            q3.candidates.prefix(6).contains(where: { $0.text == "我们现在" }),
            "got: \(q3.candidates.prefix(8))"
        )
    }

    func testCommonIdiomsAndTrailingPrefixMatchXianErYiJian() throws {
        let engine = try makeBundledEngine()

        // Exact user repro: "xianeryij" must surface "显而易见" at #1 (not "线而意见")
        let q1 = engine.query("xianeryij")
        XCTAssertEqual(q1.candidates.first?.text, "显而易见", "got: \(q1.candidates.prefix(5))")

        // Full pinyin & 简拼 initials for idioms
        XCTAssertEqual(engine.query("xianeryijian").candidates.first?.text, "显而易见")
        XCTAssertTrue(engine.query("xeyj").candidates.prefix(3).contains(where: { $0.text == "显而易见" }))
        XCTAssertEqual(engine.query("shunlichengzh").candidates.first?.text, "顺理成章")
        XCTAssertEqual(engine.query("pobujid").candidates.first?.text, "迫不及待")
    }

    func testLearnsAndPersistsPersonalHighFrequencyPhrases() throws {
        let engine = try makeBundledEngine()

        // Learn a brand-new personal phrase (not in bundled lexicon)
        engine.learnUserPhrase(syllables: ["bei", "jing", "kao", "ya"], phrase: "北京烤鸭")
        engine.learnUserPhrase(syllables: ["bei", "jing", "kao", "ya"], phrase: "北京烤鸭")

        // Persisted round-trip into a fresh PinyinEngine instance
        let savedFreq = engine.exportUserFrequency()
        let savedPhrases = engine.exportUserPhrases()
        let restored = try makeBundledEngine()
        restored.loadUserFrequency(savedFreq)
        restored.loadUserPhrases(savedPhrases)

        // Works for full pinyin, trailing prefix, and 简拼 initials!
        XCTAssertEqual(restored.query("beijingkaoya").candidates.first?.text, "北京烤鸭")
        XCTAssertEqual(restored.query("beijingkaoy").candidates.first?.text, "北京烤鸭")
        XCTAssertEqual(restored.query("bjky").candidates.first?.text, "北京烤鸭")
    }

    func testKeepsRareHomophonesReachableAndAddsCommonPhrases() throws {
        let engine = try makeBundledEngine()

        // User repro: 赋 (天赋) must stay reachable from the "fu" syllable — the candidate
        // budget used to truncate the homophone list right before it.
        let fu = engine.query("fu")
        XCTAssertTrue(
            fu.candidates.contains(where: { $0.text == "赋" }),
            "赋 unreachable from 'fu': \(fu.candidates.map(\.text))"
        )

        // 天赋 is a common word -> top exact candidate for full pinyin and 简拼 initials
        XCTAssertEqual(engine.query("tianfu").candidates.first?.text, "天赋")
        XCTAssertEqual(engine.query("tian'fu").candidates.first?.text, "天赋")
        XCTAssertTrue(engine.query("tf").candidates.prefix(3).contains(where: { $0.text == "天赋" }))
    }

    func testEveryCharacterOfASyllableStaysReachable() throws {
        let engine = try makeBundledEngine()

        var charsBySyllable: [String: [String]] = [:]
        for line in try bundledLexiconText().split(separator: "\n") where line.hasPrefix("C\t") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            if parts.count >= 3 {
                charsBySyllable[String(parts[1])] = parts[2].map(String.init)
            }
        }

        // The widest homophone sets in the lexicon ("ji" carries 105 characters) must not be
        // truncated, otherwise half of the Chinese characters stay unselectable.
        for syl in ["fu", "ji", "yi", "shi", "ga"] {
            let expected = charsBySyllable[syl] ?? []
            XCTAssertFalse(expected.isEmpty, "no lexicon entry for '\(syl)'")
            let candidates = Set(engine.query(syl).candidates.map(\.text))
            let missing = expected.filter { !candidates.contains($0) }
            XCTAssertTrue(missing.isEmpty, "characters unreachable for '\(syl)': \(missing)")
        }
    }

    func testLexiconCoversCommonSecondLevelCharacters() throws {
        let engine = try makeBundledEngine()

        // GB2312 Level-2 characters that a speaker reaches for daily were missing before.
        for (input, character) in [("ga", "尬"), ("da", "哒"), ("yi", "咦"), ("lei", "嘞")] {
            XCTAssertTrue(
                engine.query(input).candidates.contains(where: { $0.text == character }),
                "\(character) unreachable from '\(input)'"
            )
        }
    }

    func testSelectsWordsByInitialsAndByFirstSyllable() throws {
        let engine = try makeBundledEngine()

        // 简拼: the initials of a word pick it directly ("tf" -> 天赋).
        XCTAssertEqual(engine.query("tf").candidates.first?.text, "天赋")
        XCTAssertTrue(engine.query("xm").candidates.prefix(3).contains(where: { $0.text == "项目" }))
        XCTAssertTrue(engine.query("sj").candidates.prefix(4).contains(where: { $0.text == "设计" }))

        // 首音节: typing the first syllable of a word offers that word ("tian" -> 天赋).
        let tian = engine.query("tian")
        XCTAssertEqual(tian.candidates.first?.text, "天")
        XCTAssertTrue(
            tian.candidates.prefix(12).contains(where: { $0.text == "天赋" }),
            "got: \(tian.candidates.prefix(12))"
        )
        XCTAssertTrue(
            engine.query("shi").candidates.prefix(12).contains(where: { $0.text == "时间" }),
            "got: \(engine.query("shi").candidates.prefix(12))"
        )
    }

    func testJianCeIsSelectableByFullPinyinAndInitials() throws {
        let engine = try makeBundledEngine()

        // User repro: 监测 was missing entirely. Full pinyin and 简拼 "jc" must both offer it.
        // "jc" is a crowded bucket (经常/检查/…), so this also guards the widened initials window.
        let full = engine.query("jiance")
        XCTAssertTrue(
            full.candidates.prefix(2).contains(where: { $0.text == "监测" }),
            "got: \(full.candidates.prefix(4))"
        )
        XCTAssertTrue(
            engine.query("jianc").candidates.prefix(8).contains(where: { $0.text == "监测" }),
            "got: \(engine.query("jianc").candidates.prefix(8))"
        )
        XCTAssertTrue(
            engine.query("jc").candidates.contains(where: { $0.text == "监测" }),
            "got: \(engine.query("jc").candidates.map(\.text))"
        )
    }

    func testDoesNotOfferUntappedCharacterGlue() throws {
        let engine = try makeBundledEngine()

        let lipin = engine.query("lipin")
        XCTAssertEqual(lipin.candidates.first?.text, "礼品", "got: \(lipin.candidates.prefix(5))")
        XCTAssertFalse(lipin.candidates.prefix(5).contains(where: { $0.text == "里品" }))

        let chula = engine.query("chula")
        XCTAssertFalse(
            chula.candidates.prefix(5).contains(where: { $0.text == "出拉" || $0.text == "础啦" || $0.text == "出啦" }),
            "got: \(chula.candidates.prefix(5))"
        )
        XCTAssertEqual(engine.query("chulai").candidates.first?.text, "出来")
    }

    func testRecentTapsOutrankOlderOnesAndRoundTrip() throws {
        let engine = try makeBundledEngine()
        let now = Date()
        engine.learnUserPhrase(syllables: ["li", "pin"], phrase: "里品")

        var taps = engine.exportSelectionTaps()
        taps["里品"] = [now.addingTimeInterval(-14 * 24 * 60 * 60).timeIntervalSince1970]
        taps["礼品"] = [now.timeIntervalSince1970]
        engine.loadSelectionTaps(taps)

        XCTAssertEqual(engine.query("lipin").candidates.first?.text, "礼品")

        let restored = try makeBundledEngine()
        restored.loadUserPhrases(engine.exportUserPhrases())
        restored.loadSelectionTaps(engine.exportSelectionTaps())
        XCTAssertEqual(restored.query("lipin").candidates.first?.text, "礼品")
        XCTAssertEqual(restored.query("lipin").candidates.dropFirst().first?.text, "里品")
    }
}
