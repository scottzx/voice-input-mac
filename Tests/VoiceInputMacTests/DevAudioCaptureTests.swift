#if DEBUG
import Foundation
@testable import VoiceInputShared
import XCTest

final class DevAudioCaptureTests: XCTestCase {
    private func makeTempDir(suffix: String = UUID().uuidString) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-input-dev-capture-tests-\(suffix)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testRecordsValid16kMonoPCM16WAVAndMetadata() throws {
        let root = makeTempDir()
        let fakeModel = root.appendingPathComponent("SenseVoiceSmall-Q8_0.gguf")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let modelBytes = Data("mock-gguf-payload-for-sha256-check".utf8)
        try modelBytes.write(to: fakeModel)

        // Generate 0.5s (8000 samples) 440Hz sine wave at 16kHz mono
        let sampleCount = 8_000
        let pcm: [Float] = (0..<sampleCount).map { i in
            0.5 * sin(2.0 * .pi * 440.0 * Float(i) / 16_000.0)
        }

        let fixedDate = ISO8601DateFormatter().date(from: "2026-12-14T04:05:06Z")!
        let capture = DevAudioCapture(rootDirectory: root, retentionDays: 7, pruneOnStartup: false)
        capture.record(
            pcm: pcm,
            utteranceId: "utt-001",
            durationSeconds: Double(sampleCount) / 16_000.0,
            rawASR: "帮我把git have上面那个PR合并一下",
            backend: "MTL0",
            modelPath: fakeModel.path,
            now: fixedDate
        )
        capture.waitForPendingWrites()

        let utteranceDir = root
            .appendingPathComponent("2026-12-14", isDirectory: true)
            .appendingPathComponent("utt-001", isDirectory: true)
        let wavURL = utteranceDir.appendingPathComponent("audio.wav")
        let metaURL = utteranceDir.appendingPathComponent("meta.json")
        let markerURL = root
            .appendingPathComponent("2026-12-14", isDirectory: true)
            .appendingPathComponent(DevAudioCapture.managedDirectoryMarker)

        XCTAssertTrue(FileManager.default.fileExists(atPath: wavURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))

        // Verify WAV header (RIFF/WAVE, PCM16, 1ch, 16kHz, exact data length)
        let wavData = try Data(contentsOf: wavURL)
        XCTAssertEqual(wavData.count, 44 + sampleCount * 2)
        XCTAssertEqual(String(data: wavData[0..<4], encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wavData[8..<12], encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wavData[12..<16], encoding: .ascii), "fmt ")
        XCTAssertEqual(wavData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt16.self) }, 1) // PCM
        XCTAssertEqual(wavData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 22, as: UInt16.self) }, 1) // mono
        XCTAssertEqual(wavData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self) }, 16_000)
        XCTAssertEqual(wavData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 34, as: UInt16.self) }, 16) // bits
        XCTAssertEqual(String(data: wavData[36..<40], encoding: .ascii), "data")
        XCTAssertEqual(wavData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 40, as: UInt32.self) }, UInt32(sampleCount * 2))

        // Verify meta.json
        let metaData = try Data(contentsOf: metaURL)
        let meta = try JSONDecoder().decode(DevAudioCapture.Metadata.self, from: metaData)
        XCTAssertEqual(meta.utteranceId, "utt-001")
        XCTAssertEqual(meta.timestampUTC, "2026-12-14T04:05:06.000Z")
        XCTAssertEqual(meta.durationSeconds, 0.5, accuracy: 0.001)
        XCTAssertEqual(meta.rawASR, "帮我把git have上面那个PR合并一下")
        XCTAssertEqual(meta.engine, "transcribe.cpp")
        XCTAssertEqual(meta.backend, "MTL0")
        XCTAssertEqual(meta.modelFileName, "SenseVoiceSmall-Q8_0.gguf")
        XCTAssertEqual(meta.modelSHA256.count, 64)
        XCTAssertEqual(meta.buildConfiguration, "Debug")
        XCTAssertEqual(meta.sampleRate, 16_000)
        XCTAssertEqual(meta.channels, 1)
    }

    func testPrunesOnlyExpiredManagedDirectoriesOlderThanSevenDays() throws {
        let root = makeTempDir()
        let fm = FileManager.default
        let capture = DevAudioCapture(rootDirectory: root, retentionDays: 7, pruneOnStartup: false)
        let pcm: [Float] = Array(repeating: 0.1, count: 1600)

        let iso = ISO8601DateFormatter()
        let now = iso.date(from: "2026-12-14T12:00:00Z")!
        let oldManagedDate = iso.date(from: "2026-12-06T12:00:00Z")!   // 8 days old -> prune
        let boundaryDate = iso.date(from: "2026-12-07T12:00:00Z")!     // exactly 7 days -> keep
        let recentDate = iso.date(from: "2026-12-13T12:00:00Z")!       // 1 day old -> keep

        capture.record(pcm: pcm, utteranceId: "old-1", durationSeconds: 0.1, rawASR: "old", backend: "MTL0", modelPath: nil, now: oldManagedDate)
        capture.record(pcm: pcm, utteranceId: "bnd-1", durationSeconds: 0.1, rawASR: "bnd", backend: "MTL0", modelPath: nil, now: boundaryDate)
        capture.record(pcm: pcm, utteranceId: "rec-1", durationSeconds: 0.1, rawASR: "rec", backend: "MTL0", modelPath: nil, now: recentDate)
        capture.waitForPendingWrites()

        // Create an unmanaged old directory (no .dev-capture-managed marker) and a non-date directory.
        let unmanagedOldDir = root.appendingPathComponent("2020-01-01", isDirectory: true)
        let customDir = root.appendingPathComponent("archive-manual", isDirectory: true)
        try fm.createDirectory(at: unmanagedOldDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: customDir, withIntermediateDirectories: true)

        capture.pruneExpiredDirectories(now: now)

        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("2026-12-06").path), "Managed dir >7 days old must be pruned")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("2026-12-07").path), "Managed dir at 7-day boundary must be kept")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("2026-12-13").path), "Recent managed dir must be kept")
        XCTAssertTrue(fm.fileExists(atPath: unmanagedOldDir.path), "Unmanaged directory without marker must NOT be deleted")
        XCTAssertTrue(fm.fileExists(atPath: customDir.path), "Non-date directory must NOT be deleted")
    }

    func testCaptureFailureDoesNotCrashOrThrow() throws {
        let root = makeTempDir()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Create a regular file where DevAudioCapture expects a directory so createDirectory fails.
        let blockedRoot = root.appendingPathComponent("not-a-directory")
        try Data("blocker".utf8).write(to: blockedRoot)

        let capture = DevAudioCapture(rootDirectory: blockedRoot, retentionDays: 7, pruneOnStartup: false)
        var capturedError: Error?
        capture.record(
            pcm: [0.1, -0.1, 0.2],
            utteranceId: "fail-001",
            durationSeconds: 0.001,
            rawASR: "测试失败容错",
            backend: "CPU",
            modelPath: nil,
            onError: { capturedError = $0 }
        )
        capture.waitForPendingWrites()

        XCTAssertNotNil(capturedError, "Expected write error against file-blocked root")
    }

    @MainActor
    func testDictationSessionEngineCapturesInDebugAndSurvivesCaptureFailure() async throws {
        let senseVoiceURL = URL(fileURLWithPath: "/Users/scott/.transcribe_models/SenseVoiceSmall-Q8_0.gguf")
        let wavPath = "/tmp/asr_bench/02_short_zh.wav"
        guard FileManager.default.isReadableFile(atPath: senseVoiceURL.path),
              let pcm = loadWAV16kMono(path: wavPath) else {
            throw XCTSkip("SenseVoice model or /tmp/asr_bench/02_short_zh.wav not available")
        }

        let transcriber = Transcriber(preferCPUOnly: false)
        try transcriber.load(modelURL: senseVoiceURL)
        defer { transcriber.unload() }

        // 1. Writable capture directory: verify audio.wav + meta.json written via DictationSessionEngine.
        let root = makeTempDir(suffix: "engine-ok")
        let capture = DevAudioCapture(rootDirectory: root, retentionDays: 7, pruneOnStartup: false)
        let engine = DictationSessionEngine(
            pipeline: AudioPipeline(preferNeuralVAD: false),
            transcriber: transcriber,
            polisher: TextPolisher(config: PolisherConfig(enabled: false))
        )
        engine.devAudioCapture = capture
        engine.hotwordsProvider = { PolisherConfig().effectiveHotwordsText }

        let okExp = expectation(description: "final utterance emitted (writable capture)")
        var capturedUpdate: UtteranceUpdate?
        engine.onUtteranceUpdate = { update in
            if update.stage == .final {
                capturedUpdate = update
                okExp.fulfill()
            }
        }
        engine.handleAudioSnapshot(AudioPipeline.Snapshot(events: [.speechStart, .speechEnd(pcm: pcm)], rms: 0.1, inSpeech: false, voiceLikely: true))
        await fulfillment(of: [okExp], timeout: 30.0)
        capture.waitForPendingWrites()

        let finalOk = try XCTUnwrap(capturedUpdate)
        XCTAssertFalse(finalOk.text.isEmpty)

        let dayDir = root.appendingPathComponent(DevAudioCapture.utcDayString(for: Date()), isDirectory: true)
        let uttDir = dayDir.appendingPathComponent(finalOk.utteranceId, isDirectory: true)
        let wavURL = uttDir.appendingPathComponent("audio.wav")
        let metaURL = uttDir.appendingPathComponent("meta.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wavURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL.path))

        let meta = try JSONDecoder().decode(DevAudioCapture.Metadata.self, from: Data(contentsOf: metaURL))
        XCTAssertEqual(meta.utteranceId, finalOk.utteranceId)
        XCTAssertEqual(meta.rawASR, finalOk.rawASR)
        XCTAssertEqual(meta.modelFileName, "SenseVoiceSmall-Q8_0.gguf")
        XCTAssertEqual(meta.modelSHA256.count, 64)
        XCTAssertEqual(meta.buildConfiguration, "Debug")

        // Print sample tree and meta.json for M1 verification evidence.
        if let metaStr = String(data: try Data(contentsOf: metaURL), encoding: .utf8) {
            print("=== M1 DEBUG CAPTURE SAMPLE ===")
            print("DIR: \(uttDir.path)")
            print("WAV: \(wavURL.lastPathComponent) (\((try? Data(contentsOf: wavURL).count) ?? 0) bytes)")
            print("META:\n\(metaStr)")
            fflush(stdout)
        }

        // 2. Unwritable capture directory: dictation pipeline must still emit final transcript normally.
        let failRoot = makeTempDir(suffix: "engine-unwritable")
        try FileManager.default.createDirectory(at: failRoot, withIntermediateDirectories: true)
        let fileBlocker = failRoot.appendingPathComponent("blocked")
        try Data("x".utf8).write(to: fileBlocker)
        let failingCapture = DevAudioCapture(rootDirectory: fileBlocker, retentionDays: 7, pruneOnStartup: false)
        engine.devAudioCapture = failingCapture

        let failExp = expectation(description: "final utterance emitted despite capture failure")
        var secondUpdate: UtteranceUpdate?
        engine.onUtteranceUpdate = { update in
            if update.stage == .final {
                secondUpdate = update
                failExp.fulfill()
            }
        }
        engine.handleAudioSnapshot(AudioPipeline.Snapshot(events: [.speechStart, .speechEnd(pcm: pcm)], rms: 0.1, inSpeech: false, voiceLikely: true))
        await fulfillment(of: [failExp], timeout: 30.0)
        failingCapture.waitForPendingWrites()

        XCTAssertEqual(secondUpdate?.text, finalOk.text, "Dictation output must be unaffected when dev capture fails")
    }

    func testRecordsPauseProbeWAVAndMetadata() throws {
        let root = makeTempDir(suffix: "pause-probe")
        let capture = DevAudioCapture(rootDirectory: root, retentionDays: 7, pruneOnStartup: false)
        let fixedDate = ISO8601DateFormatter().date(from: "2026-12-17T03:10:00Z")!
        let pcm = [Float](repeating: 0.25, count: 16_000)
        let probe = SileroVAD.DebugPauseProbe(
            probeId: "probe-001",
            trailingPCM: pcm,
            silenceMs: 288,
            utteranceDurationMs: 1_200,
            capturedAt: fixedDate
        )

        capture.recordPauseProbe(
            probe: probe,
            outcome: .resumedInUtterance,
            utteranceId: "utt-100",
            resumeGapMs: 416
        )
        capture.waitForPendingWrites()

        let probeDir = root
            .appendingPathComponent("2026-12-17", isDirectory: true)
            .appendingPathComponent("pause-probes", isDirectory: true)
            .appendingPathComponent("probe-001", isDirectory: true)
        let wavURL = probeDir.appendingPathComponent("audio.wav")
        let metaURL = probeDir.appendingPathComponent("meta.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wavURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL.path))

        let wavData = try Data(contentsOf: wavURL)
        XCTAssertEqual(wavData.count, 44 + pcm.count * 2)

        let meta = try JSONDecoder().decode(DevAudioCapture.PauseProbeMetadata.self, from: Data(contentsOf: metaURL))
        XCTAssertEqual(meta.probeId, "probe-001")
        XCTAssertEqual(meta.utteranceId, "utt-100")
        XCTAssertEqual(meta.silenceMs, 288)
        XCTAssertEqual(meta.outcome, "resumed_in_utterance")
        XCTAssertEqual(meta.suggestedLabel, "incomplete")
        XCTAssertEqual(meta.resumeGapMs, 416)
        XCTAssertEqual(meta.durationSeconds, 1.0, accuracy: 0.001)
    }

    func testSileroVADEmitsResumedAndEndedDebugPauseProbes() throws {
        let sayURL = URL(fileURLWithPath: "/usr/bin/say")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: sayURL.path), "macOS say unavailable")

        let part1 = try synthesize16kSpeech(text: "帮我查一下明天下午的那个")
        let part2 = try synthesize16kSpeech(text: "会议室预约情况")
        // 384 ms mid-utterance pause (> 288 ms probe trigger, < 560 ms hangover)
        let midPause = [Float](repeating: 0, count: Int(0.384 * 16_000))
        let tailSilence = [Float](repeating: 0, count: Int(1.0 * 16_000))
        let stream = [Float](repeating: 0, count: 4_800) + part1 + midPause + part2 + tailSilence

        let vad = try SileroVAD()
        vad.setSensitivity(0.82)
        _ = vad.process(stream)
        let probes = vad.takeDebugPauseProbes()

        let resumed = probes.filter { $0.outcome == .resumedInUtterance }
        let ended = probes.filter { $0.outcome == .endedIdle }
        XCTAssertGreaterThanOrEqual(resumed.count, 1, "Expected at least one resumed_in_utterance 288ms probe")
        XCTAssertGreaterThanOrEqual(ended.count, 1, "Expected at least one ended_idle 288ms probe")
        if let firstResumed = resumed.first {
            XCTAssertEqual(firstResumed.probe.silenceMs, 288)
            XCTAssertGreaterThanOrEqual(firstResumed.resumeGapMs ?? 0, 288)
            XCTAssertLessThanOrEqual(firstResumed.probe.trailingPCM.count, 56_000)
        }
    }

    @MainActor
    func testDictationSessionEngineUpgradesEndedProbeToQuickRestartWhenNextSpeechStartsSoon() async throws {
        let root = makeTempDir(suffix: "quick-restart")
        let capture = DevAudioCapture(rootDirectory: root, retentionDays: 7, pruneOnStartup: false)
        let engine = DictationSessionEngine(
            pipeline: AudioPipeline(preferNeuralVAD: false),
            transcriber: Transcriber(),
            polisher: TextPolisher(config: PolisherConfig(enabled: false))
        )
        engine.devAudioCapture = capture
        engine.debugPauseProbeSettleSeconds = 0.25
        engine.debugQuickRestartThresholdSeconds = 1.2

        let t0 = ISO8601DateFormatter().date(from: "2026-12-17T03:20:00Z")!
        let probe = SileroVAD.DebugPauseProbe(
            probeId: "probe-quick-restart",
            trailingPCM: [Float](repeating: 0.1, count: 16_000),
            silenceMs: 288,
            utteranceDurationMs: 1_500,
            capturedAt: t0
        )

        var snapEnd = AudioPipeline.Snapshot(
            events: [.speechStart, .speechEnd(pcm: [Float](repeating: 0.1, count: 8_000))],
            rms: 0.05,
            inSpeech: false,
            voiceLikely: false
        )
        snapEnd.debugPauseProbes = [SileroVAD.DebugResolvedPauseProbe(probe: probe, outcome: .endedIdle)]
        engine.handleAudioSnapshot(snapEnd, now: t0)

        // User starts speaking again 600ms later -> should upgrade to ended_quick_restart.
        let t1 = t0.addingTimeInterval(0.6)
        let snapRestart = AudioPipeline.Snapshot(
            events: [.speechStart],
            rms: 0.08,
            inSpeech: true,
            voiceLikely: true
        )
        engine.handleAudioSnapshot(snapRestart, now: t1)
        capture.waitForPendingWrites()

        let metaURL = root
            .appendingPathComponent("2026-12-17", isDirectory: true)
            .appendingPathComponent("pause-probes", isDirectory: true)
            .appendingPathComponent("probe-quick-restart", isDirectory: true)
            .appendingPathComponent("meta.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL.path))
        let meta = try JSONDecoder().decode(DevAudioCapture.PauseProbeMetadata.self, from: Data(contentsOf: metaURL))
        XCTAssertEqual(meta.outcome, "ended_quick_restart")
        XCTAssertEqual(meta.suggestedLabel, "incomplete")
        XCTAssertEqual(meta.nextSpeechGapMs, 600)
        XCTAssertNotNil(meta.utteranceId)
        XCTAssertNotNil(meta.nextUtteranceId)
        XCTAssertNotEqual(meta.utteranceId, meta.nextUtteranceId)
    }

    private func synthesize16kSpeech(text: String) throws -> [Float] {
        let dir = makeTempDir(suffix: "say-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let aiff = dir.appendingPathComponent("clip.aiff")
        let wav = dir.appendingPathComponent("clip.wav")

        func run(_ path: String, _ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
        }
        try run("/usr/bin/say", ["-v", "Tingting", "-r", "190", "-o", aiff.path, text])
        try run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff.path, wav.path])
        return try XCTUnwrap(loadWAV16kMono(path: wav.path))
    }

    private func loadWAV16kMono(path: String) -> [Float]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count > 44 else {
            return nil
        }
        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = String(data: data[offset..<(offset + 4)], encoding: .ascii)
            let chunkSize = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self) })
            offset += 8
            if chunkID == "data" {
                let byteEnd = min(data.count, offset + chunkSize)
                let sampleCount = (byteEnd - offset) / 2
                var pcm = [Float](repeating: 0, count: sampleCount)
                data.withUnsafeBytes { raw in
                    for i in 0..<sampleCount {
                        let s = raw.loadUnaligned(fromByteOffset: offset + i * 2, as: Int16.self)
                        pcm[i] = Float(s) / 32768.0
                    }
                }
                return pcm
            }
            offset += chunkSize + (chunkSize % 2)
        }
        return nil
    }
}
#endif
