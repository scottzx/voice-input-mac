import XCTest
@testable import VoiceInputCore
@testable import VoiceInputShared

final class TextPolisherTests: XCTestCase {
    func testStripsThinkBlock() {
        let raw = "<think>\n让用户用编译来测试。\n</think>这个功能要怎么测试？我们编译一下，看一下效果怎么样。"
        XCTAssertEqual(
            TextPolisher.stripReasoningBlocks(in: raw),
            "这个功能要怎么测试？我们编译一下，看一下效果怎么样。"
        )
    }

    func testStripsThinkingWithAttributes() {
        let raw = "<thinking lang=\"en\">analysis</thinking>这是整理后的文本。"
        XCTAssertEqual(
            TextPolisher.stripReasoningBlocks(in: raw),
            "这是整理后的文本。"
        )
    }

    func testStripsMultipleBlocksAndVariants() {
        let raw = "<think>first</think>A。<reason>second</reason>B。prefix<analysis>x</analysis>tail"
        XCTAssertEqual(
            TextPolisher.stripReasoningBlocks(in: raw),
            "A。B。prefixtail"
        )
    }

    func testLeavesContentWithoutTagsAlone() {
        let raw = "没有任何标签的整理结果。"
        XCTAssertEqual(
            TextPolisher.stripReasoningBlocks(in: raw),
            "没有任何标签的整理结果。"
        )
    }

    func testStripsUnclosedThinkBlock() {
        let raw = "<think>\n思考到一半被截断的内容\n没有结束标签"
        XCTAssertEqual(
            TextPolisher.stripReasoningBlocks(in: raw),
            ""
        )
    }

    func testLegacyJSONKeepsRemoteDefaults() throws {
        let json = Data("""
        {"enabled":true,"baseURL":"http://127.0.0.1:11434/v1","apiKey":"","model":"qwen2.5:7b","systemPrompt":"旧提示"}
        """.utf8)
        let config = try JSONDecoder().decode(PolisherConfig.self, from: json)
        XCTAssertEqual(config.mode, .remote)
        XCTAssertEqual(config.localModelPath, "")
        XCTAssertEqual(config.localPort, 18080)
        XCTAssertEqual(config.llamaServerPath, "")
        XCTAssertTrue(config.isConfigured)
    }

    func testConfigRoundTripsNewFields() throws {
        let config = PolisherConfig(
            enabled: true,
            mode: .local,
            localModelPath: "/models/polish.gguf",
            localPort: 18081,
            llamaServerPath: "/opt/homebrew/bin/llama-server"
        )
        let decoded = try JSONDecoder().decode(PolisherConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded, config)
    }

    func testRemoteAndLocalValidation() {
        let remote = PolisherConfig(enabled: true, baseURL: "http://127.0.0.1:8080/v1", apiKey: "", model: "local")
        XCTAssertTrue(remote.isConfigured, "本地 OpenAI 兼容服务可以没有 API Key")

        var local = PolisherConfig(enabled: true, mode: .local, localModelPath: "/models/polish.gguf")
        XCTAssertTrue(local.isConfigured)
        local.localModelPath = "  "
        XCTAssertFalse(local.isConfigured)
        local = PolisherConfig(enabled: true, mode: .local, localModelPath: "/models/polish.gguf", localPort: 0)
        XCTAssertFalse(local.isConfigured)
    }

    func testLocalMessagesUseAntiInjectionFewShotTemplate() {
        let config = PolisherConfig(enabled: true, mode: .local, localModelPath: "/models/polish.gguf")
        let messages = TextPolisher.messages(for: "明天北京会下雨吗", config: config)
        XCTAssertEqual(messages.count, 8)
        XCTAssertEqual(messages.first?["role"], "system")
        XCTAssertEqual(messages.first?["content"], TextPolisher.localSystemPrompt)
        XCTAssertEqual(messages.last, [
            "role": "user",
            "content": "<text>明天北京会下雨吗</text>",
        ])
        XCTAssertEqual(messages[2]["role"], "assistant")
        XCTAssertEqual(messages[7]["role"], "user")
    }

    func testRemoteMessagesKeepExistingUnwrappedFormat() {
        let config = PolisherConfig(enabled: true, model: "test", systemPrompt: "只输出整理结果")
        XCTAssertEqual(TextPolisher.messages(for: "帮我查航班", config: config), [
            ["role": "system", "content": "只输出整理结果"],
            ["role": "user", "content": "帮我查航班"],
        ])
    }

    func testLocalRequestNeedsNoAPIKeyAndUsesManagedEndpoint() throws {
        let config = PolisherConfig(
            enabled: true,
            apiKey: "",
            mode: .local,
            localModelPath: "/models/polish.gguf",
            localPort: 18081
        )
        let request = try TextPolisher.makeRequest(text: "帮我查航班", config: config)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:18081/v1/chat/completions")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "local")
        XCTAssertEqual(body["temperature"] as? Double, 0.1)
        XCTAssertEqual(body["max_tokens"] as? Int, 400)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.last?["content"], "<text>帮我查航班</text>")
    }

    func testRemoteRequestIncludesOptionalAPIKeyAndExistingSampling() throws {
        let config = PolisherConfig(
            enabled: true,
            baseURL: "https://example.test/v1/",
            apiKey: "sk-test",
            model: "remote-model"
        )
        let request = try TextPolisher.makeRequest(text: "原始文字", config: config)
        XCTAssertEqual(request.url?.absoluteString, "https://example.test/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "remote-model")
        XCTAssertEqual(body["temperature"] as? Double, 0.3)
        XCTAssertNil(body["max_tokens"])
    }

    func testDiscoverFindsUsablePolishGGUFModelsAndFiltersASR() throws {
        let root = try makeTemporaryDirectory(named: "gguf-discovery")
        let model = root.appendingPathComponent("MNN-Pocket-0.3B-Instruct-Q4_1.gguf")
        let nested = root.appendingPathComponent("nested/polish.gguf")
        let asr = root.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        let whisper = root.appendingPathComponent("tiny-whisper.gguf")
        let tiny = root.appendingPathComponent("placeholder.gguf")
        let other = root.appendingPathComponent("notes.txt")
        try createLargeFile(at: model)
        try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try createLargeFile(at: nested)
        try createLargeFile(at: asr)
        try createLargeFile(at: whisper)
        try Data([0]).write(to: tiny)
        try "not a model".write(to: other, atomically: true, encoding: .utf8)

        XCTAssertEqual(
            LocalModelCatalog.discover(in: [root]).map(\.lastPathComponent).sorted(),
            ["MNN-Pocket-0.3B-Instruct-Q4_1.gguf", "polish.gguf"]
        )
        XCTAssertTrue(LocalModelCatalog.isPolishModel(model))
        XCTAssertFalse(LocalModelCatalog.isPolishModel(asr))
        XCTAssertFalse(LocalModelCatalog.isPolishModel(tiny))
        XCTAssertFalse(LocalModelCatalog.isPolishModel(other))
    }

    func testLlamaServerLocatorChecksOverrideAndPATH() throws {
        let root = try makeTemporaryDirectory(named: "llama-locator")
        let override = root.appendingPathComponent("custom-llama")
        let pathDirectory = root.appendingPathComponent("bin")
        let path = pathDirectory.appendingPathComponent("llama-server")
        try "test".write(to: override, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: pathDirectory, withIntermediateDirectories: true)
        try "test".write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: override.path)

        XCTAssertEqual(
            LlamaServerLocator.locate(
                environment: ["VOICE_INPUT_LLAMA_SERVER": override.path, "PATH": pathDirectory.path],
                includeStandardLocations: false
            ),
            override.standardizedFileURL
        )
        XCTAssertNil(
            LlamaServerLocator.locate(environment: ["PATH": root.path], includeStandardLocations: false),
            "普通文件不是可执行 llama-server"
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
        XCTAssertEqual(
            LlamaServerLocator.locate(
                environment: ["PATH": pathDirectory.path],
                includeStandardLocations: false
            ),
            path.standardizedFileURL
        )
    }

    func testLocalServerValidatesConfigBeforeLaunching() async {
        let server = LocalLLMServer()
        let root = try! makeTemporaryDirectory(named: "local-server-validation")
        let model = root.appendingPathComponent("polish.gguf")
        try! createLargeFile(at: model)

        XCTAssertEqual(server.status, LocalLLMServer.Status(isRunning: false, modelPath: nil, port: nil))
        await assertThrows(LocalLLMServerError.modelMissing) {
            _ = try await server.ensureRunning(modelPath: root.appendingPathComponent("missing.gguf").path, port: 18080)
        }
        await assertThrows(LocalLLMServerError.invalidPort) {
            _ = try await server.ensureRunning(modelPath: model.path, port: 70_000)
        }
        await assertThrows(LocalLLMServerError.executableNotFound) {
            _ = try await server.ensureRunning(
                modelPath: model.path,
                port: 18080,
                executablePath: root.appendingPathComponent("missing-llama").path
            )
        }
        XCTAssertFalse(server.status.isRunning)
    }

    private func makeTemporaryDirectory(named name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-input-tests")
            .appendingPathComponent("\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func createLargeFile(at url: URL) throws {
        try Data(count: 1_048_576).write(to: url)
    }

    private func assertThrows<T: Error & Equatable>(
        _ expected: T,
        operation: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("预期错误未发生", file: file, line: line)
        } catch let error as T {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("发生其他错误：\(error)", file: file, line: line)
        }
    }
}
