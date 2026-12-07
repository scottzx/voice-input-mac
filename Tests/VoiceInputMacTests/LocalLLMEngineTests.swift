import XCTest
@testable import LocalLLMKit
@testable import VoiceInputShared

final class LocalLLMEngineTests: XCTestCase {
    private final class MockLocalBackend: LocalPolishBackend, @unchecked Sendable {
        var receivedRequests: [LocalLLMRequest] = []
        let handler: (LocalLLMRequest) throws -> String

        init(handler: @escaping (LocalLLMRequest) throws -> String) {
            self.handler = handler
        }

        func complete(_ request: LocalLLMRequest) async throws -> String {
            receivedRequests.append(request)
            return try handler(request)
        }
    }

    func testChatMLPromptMatchesQwen3NoThinkTemplate() {
        let prompt = LlamaEngine.formatChatMLPrompt(
            messages: [
                LocalLLMMessage(role: "system", content: "系统提示"),
                LocalLLMMessage(role: "user", content: "[口语整理]\n嗯那个明天开会"),
            ],
            enableThinking: false
        )
        XCTAssertEqual(
            prompt,
            "<|im_start|>system\n系统提示<|im_end|>\n<|im_start|>user\n[口语整理]\n嗯那个明天开会<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
        )
    }

    func testChatMLPromptWithThinkingOmitsEmptyThinkBlock() {
        let prompt = LlamaEngine.formatChatMLPrompt(
            messages: [LocalLLMMessage(role: "user", content: "你好")],
            enableThinking: true
        )
        XCTAssertEqual(
            prompt,
            "<|im_start|>user\n你好<|im_end|>\n<|im_start|>assistant\n"
        )
    }

    func testTextPolisherUsesInProcessBackendForLocalMode() async throws {
        let mock = MockLocalBackend { req in
            XCTAssertEqual(req.temperature, 0.0)
            XCTAssertEqual(req.repeatPenalty, 1.05, accuracy: 0.001)
            XCTAssertFalse(req.enableThinking)
            XCTAssertEqual(req.messages.first?.role, "system")
            XCTAssertEqual(req.messages.last?.content, "[口语整理]\n嗯那个你帮我查一下明天的航班")
            return "你帮我查一下明天的航班。"
        }
        let config = PolisherConfig(
            enabled: true,
            mode: .local,
            localModelPath: "/models/Qwen3-0.6B-style-ep2.Q4_K_M.gguf",
            localPromptStyle: .auto
        )
        let polisher = TextPolisher(config: config, localBackend: mock)
        let result = try await polisher.polishWithGuardrails("嗯那个你帮我查一下明天的航班")

        XCTAssertTrue(result.usedLLM)
        XCTAssertNil(result.guardrailRejection)
        XCTAssertEqual(result.text, "你帮我查一下明天的航班。")
        XCTAssertEqual(mock.receivedRequests.count, 1)
    }

    func testLlamaEngineRejectsMissingModelAndNotLoadedCompletion() async {
        let engine = LlamaEngine()
        XCTAssertFalse(engine.status.isLoaded)

        do {
            try await engine.ensureLoaded(modelPath: "/nonexistent/path/model.gguf")
            XCTFail("Expected modelMissing error")
        } catch let error as LocalLLMError {
            XCTAssertEqual(error, .modelMissing)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await engine.complete(LocalLLMRequest(messages: [LocalLLMMessage(role: "user", content: "hi")]))
            XCTFail("Expected notLoaded error")
        } catch let error as LocalLLMError {
            XCTAssertEqual(error, .notLoaded)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testInProcessQwen3AndSenseVoiceCoexistWithoutSymbolCollision() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let llmURL = home.appendingPathComponent(".transcribe_models/Qwen3-0.6B-style-ep2.Q4_K_M.gguf")
        let asrURL = home.appendingPathComponent(".transcribe_models/SenseVoiceSmall-Q8_0.gguf")
        guard FileManager.default.isReadableFile(atPath: llmURL.path) else {
            throw XCTSkip("Local Qwen3-0.6B-style model not present at \(llmURL.path)")
        }

        // Load SenseVoice first (CTranscribe.framework) if present, then llama.framework in the same process.
        let transcriber = Transcriber()
        if FileManager.default.isReadableFile(atPath: asrURL.path) {
            try transcriber.load(modelURL: asrURL)
            XCTAssertTrue(transcriber.loaded)
        }
        defer { transcriber.unload() }

        let engine = LlamaEngine()
        let loadStart = Date()
        try await engine.ensureLoaded(modelPath: llmURL.path)
        let loadMs = Int(Date().timeIntervalSince(loadStart) * 1000)
        XCTAssertTrue(engine.status.isLoaded)
        defer { engine.unloadNow() }

        let config = PolisherConfig(
            enabled: true,
            mode: .local,
            localModelPath: llmURL.path,
            localPromptStyle: .auto
        )
        let polisher = TextPolisher(config: config, localBackend: engine)

        let samples = [
            "嗯那个你帮我查一下那个明天的航班",
            "然后呢这个页面加载就是很慢啊你知道为什么吗",
            "我觉得那个方案啊其实还是可以的就是成本有点高大概要70万",
        ]
        var latencies: [Int] = []
        for sample in samples {
            let t0 = Date()
            let res = try await polisher.polishWithGuardrails(sample)
            let dt = Int(Date().timeIntervalSince(t0) * 1000)
            latencies.append(dt)
            print("[InProcessQwen3] load=\(loadMs)ms infer=\(dt)ms usedLLM=\(res.usedLLM) | \(sample) => \(res.text)")
            XCTAssertFalse(res.text.isEmpty)
            XCTAssertTrue(res.usedLLM, "Guardrail rejected: \(String(describing: res.guardrailRejection)), raw=\(String(describing: res.rawModelOutput))")
        }
        print("[InProcessQwen3] latencies(ms)=\(latencies)")
    }

    func testCPUOnlyBackgroundSafeEnginesWorkTogether() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let llmURL = home.appendingPathComponent(".transcribe_models/Qwen3-0.6B-style-ep2.Q4_K_M.gguf")
        let asrURL = home.appendingPathComponent(".transcribe_models/SenseVoiceSmall-Q8_0.gguf")
        guard FileManager.default.isReadableFile(atPath: llmURL.path),
              FileManager.default.isReadableFile(atPath: asrURL.path) else {
            throw XCTSkip("Local ASR/LLM models not present")
        }

        let transcriber = Transcriber(preferCPUOnly: true)
        try transcriber.load(modelURL: asrURL)
        defer { transcriber.unload() }
        XCTAssertTrue(transcriber.loaded)
        XCTAssertFalse(transcriber.backendName.lowercased().contains("metal"), "Expected non-Metal backend, got \(transcriber.backendName)")

        let pcm = [Float](repeating: 0, count: 16_000)
        let asrStart = Date()
        _ = try transcriber.transcribe(pcm)
        let asrMs = Int(Date().timeIntervalSince(asrStart) * 1000)

        let engine = LlamaEngine(preferCPUOnly: true)
        let loadStart = Date()
        try await engine.ensureLoaded(modelPath: llmURL.path)
        let loadMs = Int(Date().timeIntervalSince(loadStart) * 1000)
        defer { engine.unloadNow() }

        let config = PolisherConfig(
            enabled: true,
            mode: .local,
            localModelPath: llmURL.path,
            localPromptStyle: .auto
        )
        let polisher = TextPolisher(config: config, localBackend: engine)
        let t0 = Date()
        let res = try await polisher.polishWithGuardrails("嗯那个你帮我查一下那个明天的航班")
        let llmMs1 = Int(Date().timeIntervalSince(t0) * 1000)
        let t1 = Date()
        let res2 = try await polisher.polishWithGuardrails("然后呢这个页面加载就是很慢啊你知道为什么吗")
        let llmMs2 = Int(Date().timeIntervalSince(t1) * 1000)
        print("[CPUOnlyBackgroundSafe] asrBackend=\(transcriber.backendName) asr=\(asrMs)ms llmLoad=\(loadMs)ms llmCold=\(llmMs1)ms llmWarm=\(llmMs2)ms usedLLM=\(res.usedLLM)/\(res2.usedLLM) => \(res.text) | \(res2.text)")
        XCTAssertTrue(res.usedLLM)
        XCTAssertFalse(res.text.isEmpty)
        XCTAssertTrue(res2.usedLLM)
    }
}
