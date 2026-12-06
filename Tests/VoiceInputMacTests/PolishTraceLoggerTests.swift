import XCTest
@testable import VoiceInputCore

final class PolishTraceLoggerTests: XCTestCase {
    func testPolisherConfigRecordPolishTracesDefaultsAndRoundTrip() throws {
        let legacyJSON = """
        {"enabled":true,"collectCorrections":true}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(PolisherConfig.self, from: legacyJSON)
        XCTAssertFalse(decoded.recordPolishTraces)

        let cfg = PolisherConfig(recordPolishTraces: true)
        let data = try JSONEncoder().encode(cfg)
        let roundTrip = try JSONDecoder().decode(PolisherConfig.self, from: data)
        XCTAssertTrue(roundTrip.recordPolishTraces)
    }

    func testPolishTraceLoggerPersistenceAndGuardrailFormatting() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-input-trace-tests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let logger = PolishTraceLogger(storeURL: dir.appendingPathComponent("polish_traces.jsonl"))

        let rejection = PolishGuardrailRejection.lengthOutOfRange(ratio: 0.32)
        XCTAssertEqual(
            PolishTraceRecordFormatting.guardrailRejectionDescription(rejection),
            "lengthOutOfRange(0.32)"
        )
        XCTAssertEqual(
            PolishTraceRecordFormatting.guardrailRejectionDescription(.missingNumbers(["70"])),
            "missingNumbers(70)"
        )

        let record = PolishTraceRecord(
            source: "dictation_auto",
            model: "Qwen3-0.6B-style.gguf",
            rawASR: "嗯 测试",
            afterHotwords: "测试",
            modelOut: "测试。",
            finalText: "测试",
            usedLLM: true,
            guardrailRejection: PolishTraceRecordFormatting.guardrailRejectionDescription(rejection),
            latencyMs: 120
        )
        logger.append(record)
        XCTAssertEqual(logger.count(), 1)

        let loaded = logger.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].id, record.id)
        XCTAssertEqual(loaded[0].guardrailRejection, "lengthOutOfRange(0.32)")

        logger.clear()
        XCTAssertEqual(logger.count(), 0)
        XCTAssertTrue(logger.loadAll().isEmpty)
    }

    func testCorrectionRecordTraceIdBackwardCompatible() throws {
        let legacyJSON = """
        {"timestamp":"2026-01-01T00:00:00Z","rawASR":"a","modelOut":"b","userFinal":"c","editRatio":0.1,"diffSpan":null,"source":"ax"}
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let legacy = try decoder.decode(CorrectionRecord.self, from: legacyJSON)
        XCTAssertNil(legacy.traceId)

        guard case .correction(let record) = CorrectionCollector.analyze(
            rawASR: "我们在元购工场",
            modelOut: "我们在元购工场。",
            userFinal: "我们在原构工场。",
            traceId: "trace-abc"
        ) else {
            return XCTFail("expected correction")
        }
        XCTAssertEqual(record.traceId, "trace-abc")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        let decoded = try decoder.decode(CorrectionRecord.self, from: data)
        XCTAssertEqual(decoded.traceId, "trace-abc")
    }

    func testGuardedPolishResultKeepsRawModelOutput() {
        let result = TextPolisher.GuardedPolishResult(
            text: "回退原稿",
            usedLLM: false,
            guardrailRejection: .empty,
            rawModelOutput: "坏的模型输出"
        )
        XCTAssertEqual(result.rawModelOutput, "坏的模型输出")
        XCTAssertEqual(
            TextPolisher.GuardedPolishResult(text: "ok", usedLLM: true).rawModelOutput,
            nil
        )
    }
}
