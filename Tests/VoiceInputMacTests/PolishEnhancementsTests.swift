import XCTest
@testable import VoiceInputCore

final class PolishEnhancementsTests: XCTestCase {
    // MARK: - Qwen3 Personal Style Request Contract

    func testAutoDetectsQwen3PersonalStyleModelAndBuildsNoThinkRequest() throws {
        let config = PolisherConfig(
            enabled: true,
            mode: .local,
            localModelPath: "/Users/test/.transcribe_models/Qwen3-0.6B-style-ep2.Q4_K_M.gguf",
            localPort: 18080
        )
        XCTAssertEqual(config.resolvedLocalPromptStyle, .personalStyle)

        let input = "嗯 那个 我们一般分三步走 第一步是节点速赢"
        let request = try TextPolisher.makeRequest(text: input, config: config)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["temperature"] as? Double, 0.0)
        XCTAssertEqual(body["repeat_penalty"] as? Double, 1.05)

        let kwargs = try XCTUnwrap(body["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(kwargs["enable_thinking"] as? Bool, false)

        let maxTokens = try XCTUnwrap(body["max_tokens"] as? Int)
        XCTAssertEqual(maxTokens, 64)

        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["role"], "system")
        XCTAssertEqual(messages[0]["content"], TextPolisher.personalStyleSystemPrompt)
        XCTAssertEqual(messages[1]["role"], "user")
        XCTAssertEqual(messages[1]["content"], "[口语整理]\n\(input)")
    }

    func testExplicitGenericStyleOverridesQwen3FilenameDetection() {
        let config = PolisherConfig(
            enabled: true,
            mode: .local,
            localModelPath: "/models/Qwen3-0.6B-style-ep2.Q4_K_M.gguf",
            localPromptStyle: .genericFewShot
        )
        XCTAssertEqual(config.resolvedLocalPromptStyle, .genericFewShot)
    }

    // MARK: - HotwordDictionary

    func testHotwordDictionaryParsesFormatsAndAppliesLongestFirst() {
        let raw = """
        # 领域专名
        元购 => 原构
        元购工场 => 原构工场
        克劳德 -> Claude
        麦格派 = Magpie
        无效行没有分隔符
        克劳德 => Claude Code
        """
        let rules = HotwordDictionary.parse(raw)
        XCTAssertEqual(rules.count, 4)

        let output = HotwordDictionary.apply("我们在元购工场用克劳德和麦格派做元购方案", rules: rules)
        XCTAssertEqual(output, "我们在原构工场用Claude Code和Magpie做原构方案")
    }

    // MARK: - PolishGuardrails

    func testGuardrailsAcceptValidPolish() {
        let input = "嗯 那个 面完了 应该会过吧 70分钟 后续等通知 就是说 聊的挺深的"
        let output = "面完了，应该会过吧，70分钟，后续等通知，聊的挺深的。"
        XCTAssertEqual(PolishGuardrails.validate(input: input, output: output), .success(output))
    }

    func testGuardrailsRejectEmptyAndExtremeLengthDrift() {
        XCTAssertEqual(PolishGuardrails.validate(input: "测试一句话", output: "   "), .failure(.empty))

        let longInput = "这个方案整体上是可行的但是我们在实施之前还需要确认一下预算和排期避免后面延期"
        let tooShort = "方案可行。"
        if case .failure(.lengthOutOfRange) = PolishGuardrails.validate(input: longInput, output: tooShort) {
            // expected
        } else {
            XCTFail("应拦截过度截断")
        }

        let tooLong = longInput + "同时我还建议您建立完善的风险控制机制以及每周固定复盘机制以确保项目顺利推进并达成预期商业目标。"
        if case .failure(.lengthOutOfRange) = PolishGuardrails.validate(input: longInput, output: tooLong) {
            // expected
        } else {
            XCTFail("应拦截过度扩写")
        }
    }

    func testGuardrailsRejectDroppedOrMutatedNumbers() {
        let input = "这次面试持续了70分钟，模型版本是0.6，一共花了200块钱"
        let mutated = "这次面试持续了60分钟，模型版本是0.6，一共花了200块钱"
        XCTAssertEqual(
            PolishGuardrails.validate(input: input, output: mutated),
            .failure(.missingNumbers(["70"]))
        )
    }

    func testGuardrailsRejectAssistantAnsweringQuestion() {
        let input = "明天北京会下雨吗，要不要带伞？"
        let answered = "好的，我来帮你查一下明天北京的天气情况。"
        XCTAssertEqual(
            PolishGuardrails.validate(input: input, output: answered),
            .failure(.answeredQuestion)
        )

        // When user's original sentence already started with "好的，", do not false-positive.
        let userStartedWithHaoDe = "好的，那我们明天什么时候开会呢？"
        let validKeep = "好的，那我们明天什么时候开会？"
        XCTAssertEqual(
            PolishGuardrails.validate(input: userStartedWithHaoDe, output: validKeep),
            .success(validKeep)
        )
    }

    // MARK: - CorrectionCollector

    func testCorrectionCollectorClassifiesSmallFixVsUnchangedVsRewrite() {
        let rawASR = "嗯 我感觉这两个都可以 日常用用基本上都够用了"
        let modelOut = "我感觉这两个都可以，日用品基本上都够用了"
        let userFinal = "我感觉这两个都可以，日常用用基本上都够用了"

        XCTAssertEqual(
            CorrectionCollector.analyze(rawASR: rawASR, modelOut: modelOut, userFinal: modelOut),
            .unchanged
        )

        guard case .correction(let record) = CorrectionCollector.analyze(
            rawASR: rawASR,
            modelOut: modelOut,
            userFinal: userFinal
        ) else {
            return XCTFail("应捕获为高价值纠偏样本")
        }
        XCTAssertEqual(record.diffSpan, DiffSpan(from: "用品", to: "常用用"))
        XCTAssertLessThanOrEqual(record.editRatio, 0.35)

        if case .ignoredTooLarge = CorrectionCollector.analyze(
            rawASR: rawASR,
            modelOut: modelOut,
            userFinal: "完全重写了一段跟原来毫无关系的会议纪要内容用于测试过滤逻辑"
        ) {
            // expected
        } else {
            XCTFail("大幅重写应被过滤")
        }
    }

    func testExtractEditedSegmentWithAnchors() {
        let full = "前置上下文：我感觉这两个都可以，日常用用基本上都够用了。后置内容"
        let extracted = CorrectionCollector.extractEditedSegment(
            fullText: full,
            anchorPrefix: "前置上下文：",
            anchorSuffix: "。后置内容",
            originalLength: 20
        )
        XCTAssertEqual(extracted, "我感觉这两个都可以，日常用用基本上都够用了")

        XCTAssertNil(
            CorrectionCollector.extractEditedSegment(
                fullText: "完全不匹配的文本框",
                anchorPrefix: "前置上下文：",
                anchorSuffix: "。后置内容",
                originalLength: 20
            )
        )
    }

    func testCorrectionStorePersistsSuggestsHotwordsAndExportsChatML() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-input-correction-tests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let collector = CorrectionCollector(storeURL: dir.appendingPathComponent("corrections.jsonl"))
        XCTAssertNotNil(
            collector.recordIfCorrection(
                rawASR: "我们在元购工场做测试",
                modelOut: "我们在元购工场做测试。",
                userFinal: "我们在原构工场做测试。"
            )
        )
        XCTAssertNotNil(
            collector.recordIfCorrection(
                rawASR: "元购工场的新方案不错",
                modelOut: "元购工场的新方案不错。",
                userFinal: "原构工场的新方案不错。"
            )
        )

        let loaded = collector.loadAll()
        XCTAssertEqual(loaded.count, 2)

        let suggestions = collector.suggestedHotwords(minOccurrences: 2)
        XCTAssertEqual(suggestions, [HotwordRule(wrong: "元购", correct: "原构")])

        let filtered = collector.suggestedHotwords(
            minOccurrences: 2,
            existingRules: [HotwordRule(wrong: "元购", correct: "原构")]
        )
        XCTAssertTrue(filtered.isEmpty)

        let chatml = CorrectionCollector.formatChatMLJSONL(records: loaded)
        let lines = chatml.split(whereSeparator: \.isNewline)
        XCTAssertEqual(lines.count, 2)
        let firstObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        let msgs = try XCTUnwrap(firstObj["messages"] as? [[String: String]])
        XCTAssertEqual(msgs[0]["content"], TextPolisher.personalStyleSystemPrompt)
        XCTAssertEqual(msgs[1]["content"], "[口语整理]\n我们在元购工场做测试")
        XCTAssertEqual(msgs[2]["content"], "我们在原构工场做测试。")
    }
}
