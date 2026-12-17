import XCTest
@testable import VoiceInputCore
@testable import VoiceInputShared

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

    func testBuiltInHotwordPresetsMergeWithCustomOverridesAndMatchCaseInsensitively() {
        let merged = HotwordDictionary.mergedRules(
            enabledBuiltInCategories: [.appleAndDevices, .devAndAI],
            customRawText: "克劳德 -> Claude Code\n自定词 => 自定义词"
        )
        let output = HotwordDictionary.apply(
            "我在麦克端和M克上用克劳德连欧盆ai写自定词",
            rules: merged
        )
        XCTAssertEqual(output, "我在Mac端和Mac上用Claude Code连OpenAI写自定义词")

        // Disabling appleAndDevices keeps devAndAI + custom rules only.
        let devOnly = HotwordDictionary.mergedRules(
            enabledBuiltInCategories: [.devAndAI],
            customRawText: ""
        )
        XCTAssertEqual(HotwordDictionary.apply("麦克端和克劳德", rules: devOnly), "麦克端和Claude")
    }

    func testLatinGarbledPresetRulesLongestFirstCaseInsensitiveAndNoDuplicates() {
        let defaultConfig = PolisherConfig()
        XCTAssertTrue(defaultConfig.enabledBuiltInHotwordCategories.contains(.latinGarbled))

        let allBuiltIn = HotwordDictionary.builtInRules(for: HotwordPresetCategory.allCases)
        let totalRawRules = HotwordPresetCategory.allCases.reduce(0) { $0 + $1.rules.count }
        XCTAssertEqual(allBuiltIn.count, totalRawRules, "Built-in categories should not define duplicate keys")

        // All required latinGarbled mappings + existing 灵动导 -> 灵动岛
        let sample1 = "我们现在用que3ASR0.6B替换sense voice，通过metal和apple arant做本地离线推理，顺便测一下web socket和JSON的延迟。"
        XCTAssertEqual(
            HotwordDictionary.apply(sample1, rules: allBuiltIn),
            "我们现在用Qwen3 ASR 0.6B替换SenseVoice，通过Metal和Apple Accelerate做本地离线推理，顺便测一下WebSocket和JSON的延迟。"
        )

        let sample2 = "帮我把git have上面那个TR合并到main分支，把excode里的provising profilefile更新一下，发t flight。"
        XCTAssertEqual(
            HotwordDictionary.apply(sample2, rules: allBuiltIn),
            "帮我把GitHub上面那个TR合并到main分支，把Xcode里的Provisioning Profile更新一下，发TestFlight。"
        )

        let sample3 = "在iphone15B上把que3ASR和qui3ASR0.6B接进来，再调整灵动导排版。"
        XCTAssertEqual(
            HotwordDictionary.apply(sample3, rules: allBuiltIn),
            "在iPhone 15 Pro上把Qwen3 ASR和Qwen3 ASR 0.6B接进来，再调整灵动岛排版。"
        )

        // Longest key first: que3ASR0.6B must not be partially matched as "Qwen3 ASR0.6B"
        XCTAssertEqual(
            HotwordDictionary.apply("que3ASR0.6B vs que3ASR", rules: HotwordPresetCategory.latinGarbled.rules),
            "Qwen3 ASR 0.6B vs Qwen3 ASR"
        )

        // ASCII keys match case-insensitively
        XCTAssertEqual(
            HotwordDictionary.apply("GIT HAVE + ExCode + IPHONE15B + METAL + T FLIGHT", rules: HotwordPresetCategory.latinGarbled.rules),
            "GitHub + Xcode + iPhone 15 Pro + Metal + TestFlight"
        )

        // Pure Chinese key matches literally and does not affect unrelated Chinese/ASCII text
        XCTAssertEqual(
            HotwordDictionary.apply("灵动导和灵动岛", rules: allBuiltIn),
            "灵动岛和灵动岛"
        )

        // Unmatched text and high-risk TR / words containing "tr" stay untouched
        let untouched = "保持原样：TR、string、true、control、transcribe 都不应被误改。"
        XCTAssertEqual(HotwordDictionary.apply(untouched, rules: allBuiltIn), untouched)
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

    func testGuardrailsRejectDroppedFirstSentenceEvenWhenLengthRatioPasses() {
        // Sentence 1 (20 chars) + Sentence 2 (28 chars) = 48 chars; keeping only Sentence 2 is ratio 0.58 (> 0.55)
        let twoSentences = "我昨天去把那个接口性能问题定位出来了。今天上午准备把修复代码整理一下提交审核顺便补个测试。"
        let onlySecond = "今天上午准备把修复代码整理一下提交审核，顺便补个测试。"
        if case .failure(.droppedContent) = PolishGuardrails.validate(input: twoSentences, output: onlySecond) {
            // expected: clause1 dropped
        } else {
            XCTFail("应拦截小模型丢弃第一句话的输出")
        }

        // Unpunctuated fast speech where head is dropped while tail survives
        let unpunctuated = "嗯那个昨天晚上我测试了手机端语音输入发现有个偶发问题今天下午我们一起排查一下日志看看根因"
        let droppedHead = "今天下午我们一起排查一下日志，看看具体根因是什么。"
        if case .failure(.droppedContent) = PolishGuardrails.validate(input: unpunctuated, output: droppedHead) {
            // expected: head dropped
        } else {
            XCTFail("应拦截无标点连续口语丢弃前半句的输出")
        }

        // Valid multi-sentence polish removing fillers must still succeed
        let validTwo = "我昨天把接口性能问题定位出来了。今天上午准备把修复代码整理一下提交审核，顺便补个测试。"
        XCTAssertEqual(PolishGuardrails.validate(input: twoSentences, output: validTwo), .success(validTwo))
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

    // MARK: - Local Batch Splitting

    func testLocalMaxBatchCharsDefaultsTo120ForLegacyJSONAndRoundTrips() throws {
        let legacyJSON = #"{"enabled":true,"mode":"local","localModelPath":"/m.gguf","localPort":18080}"#
        let decoded = try JSONDecoder().decode(PolisherConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.localMaxBatchChars, PolisherConfig.defaultLocalMaxBatchChars)

        let custom = PolisherConfig(enabled: true, mode: .local, localModelPath: "/m.gguf", localMaxBatchChars: 80)
        let data = try JSONEncoder().encode(custom)
        let roundTrip = try JSONDecoder().decode(PolisherConfig.self, from: data)
        XCTAssertEqual(roundTrip.localMaxBatchChars, 80)

        let disabled = PolisherConfig(enabled: true, mode: .local, localModelPath: "/m.gguf", localMaxBatchChars: 0)
        let disabledData = try JSONEncoder().encode(disabled)
        let disabledRoundTrip = try JSONDecoder().decode(PolisherConfig.self, from: disabledData)
        XCTAssertEqual(disabledRoundTrip.localMaxBatchChars, 0)
    }

    func testSplitIntoBatchesPrefersSentenceEndingsWithinLimit() {
        let text = "第一句话大概二十个字左右用来测试切分效果。第二句话也在上限之内应该和第一句合并！第三句话超出上限之后必须落到下一批处理。"
        let batches = TextPolisher.splitIntoBatches(text, maxChars: 45)
        XCTAssertEqual(batches.map(\.text), [
            "第一句话大概二十个字左右用来测试切分效果。第二句话也在上限之内应该和第一句合并！",
            "第三句话超出上限之后必须落到下一批处理。",
        ])
        XCTAssertTrue(batches.allSatisfy { $0.text.count <= 45 })
    }

    func testSplitIntoBatchesFallsBackToSoftBreakThenHardCut() {
        let withComma = "这是一段没有句号但是中间有逗号的长口述内容，后面还有一大截需要被切到下一批里单独润色"
        let commaBatches = TextPolisher.splitIntoBatches(withComma, maxChars: 25)
        XCTAssertEqual(commaBatches.map(\.text), [
            "这是一段没有句号但是中间有逗号的长口述内容，",
            "后面还有一大截需要被切到下一批里单独润色",
        ])

        let noPunct = String(repeating: "啊", count: 250)
        let hardBatches = TextPolisher.splitIntoBatches(noPunct, maxChars: 120)
        XCTAssertEqual(hardBatches.map(\.text.count), [120, 120, 10])
        XCTAssertEqual(hardBatches.map(\.text).joined(), noPunct)

        // Disabled (0) keeps entire text in one batch.
        XCTAssertEqual(TextPolisher.splitIntoBatches(noPunct, maxChars: 0).count, 1)
    }

    func testSplitIntoBatchesPreservesParagraphNewlines() {
        let multiPara = "第一段很短。\n\n第二段内容稍微长一点用来测试段落边界。\n第三段收尾。"
        let batches = TextPolisher.splitIntoBatches(multiPara, maxChars: 80)
        XCTAssertEqual(batches.count, 3)
        XCTAssertEqual(batches[0], TextPolisher.PolishBatch(text: "第一段很短。", trailingNewlines: "\n\n"))
        XCTAssertEqual(batches[1], TextPolisher.PolishBatch(text: "第二段内容稍微长一点用来测试段落边界。", trailingNewlines: "\n"))
        XCTAssertEqual(batches[2], TextPolisher.PolishBatch(text: "第三段收尾。", trailingNewlines: ""))
        let rejoined = TextPolisher.joinBatches(batches.map { ($0.text, $0.trailingNewlines) })
        XCTAssertEqual(rejoined, multiPara)
    }

    func testPolishWithGuardrailsBatchesAndFallsBackPerChunk() async throws {
        let config = PolisherConfig(
            enabled: true,
            mode: .local,
            localModelPath: "/models/Qwen3-0.6B-style-ep2.Q4_K_M.gguf",
            localMaxBatchChars: 35
        )
        let polisher = TextPolisher(config: config)
        let input = "嗯那个今天下午三点在会议室开会讨论发布计划。明天预算一共70万千万不要改错数字。"
        var seenChunks: [String] = []
        let outcome = try await polisher.polishWithGuardrails(input) { chunk in
            seenChunks.append(chunk)
            if chunk.contains("70") {
                // Corrupt the number in batch 2 to trigger guardrail rejection only for batch 2.
                return "明天预算一共80万千万不要改错数字。"
            }
            return "今天下午三点在会议室开会讨论发布计划。"
        }

        XCTAssertEqual(seenChunks.count, 2)
        XCTAssertTrue(outcome.usedLLM)
        XCTAssertNil(outcome.guardrailRejection)
        // Batch 1 is polished; batch 2 falls back to original preserving "70".
        XCTAssertEqual(outcome.text, "今天下午三点在会议室开会讨论发布计划。明天预算一共70万千万不要改错数字。")
        XCTAssertEqual(outcome.rawModelOutput, "今天下午三点在会议室开会讨论发布计划。明天预算一共80万千万不要改错数字。")
    }
}
