import AVFoundation
import Foundation
import XCTest
@testable import VoiceInputCore
@testable import VoiceInputShared

final class SileroVADTests: XCTestCase {
    func testPipelineLoadsSileroVADByDefault() {
        let pipeline = AudioPipeline()
        XCTAssertTrue(pipeline.isUsingNeuralVAD, "AudioPipeline should load bundled SileroVAD.mlmodelc")
        XCTAssertEqual(pipeline.vadBackendName, "Silero VAD v6 (CoreML)")
    }

    func testRejectsSilenceFanHumAndKeyboardClicksAtWhisperSensitivity() throws {
        let vad = try SileroVAD()
        vad.setSensitivity(0.82)

        // 1. Pure silence (1.5s)
        let silence = [Float](repeating: 0, count: 24_000)
        XCTAssertTrue(vad.process(silence).isEmpty, "Digital silence must not trigger speech")

        // 2. Steady 100 Hz fan hum (rms ~ 0.012, 1.5s)
        let fanHum = (0..<24_000).map { i -> Float in
            let t = Float(i) / 16_000.0
            return 0.017 * sin(2 * .pi * 100 * t)
        }
        XCTAssertTrue(vad.process(fanHum).isEmpty, "100 Hz fan hum must not trigger Silero VAD")

        // 3. Sharp mechanical keyboard clicks (peak = 0.25 every 160ms, 1.5s)
        var clicks = [Float](repeating: 0, count: 24_000)
        for pos in stride(from: 800, to: 23_000, by: 2_560) {
            for k in 0..<24 where pos + k < clicks.count {
                clicks[pos + k] = 0.25 * exp(-Float(k) / 4.0) * (k % 2 == 0 ? 1 : -1)
            }
        }
        let clickEvents = vad.process(clicks)
        let clickEnds = clickEvents.filter {
            if case .speechEnd = $0 { return true }
            return false
        }
        XCTAssertTrue(clickEnds.isEmpty, "Sharp keyboard clicks must not emit speech utterances")
    }

    func testDetectsWhisperSpeechAndWhisperUnderFanHum() throws {
        let speech = try synthesizeMandarinClip(text: "你好，这是气口轻声说话测试")
        let silenceLead = [Float](repeating: 0, count: 8_000)
        let silenceTail = [Float](repeating: 0, count: 16_000)

        // Scale to whisper level: rms = 0.0035 (~ -49 dBFS)
        let whisper = scaleRMS(speech, targetRMS: 0.0035)
        let cleanStream = silenceLead + whisper + silenceTail

        let vadClean = try SileroVAD()
        vadClean.setSensitivity(0.82)
        let cleanEvents = vadClean.process(cleanStream)
        let cleanUtterances = extractUtterances(cleanEvents)
        XCTAssertGreaterThanOrEqual(cleanUtterances.count, 1, "Silero VAD should detect -49 dBFS whisper speech")

        // Mix -49 dBFS whisper under 3x louder 100 Hz fan hum (rms = 0.012)
        let noisyStream = cleanStream.enumerated().map { idx, sample -> Float in
            let t = Float(idx) / 16_000.0
            return sample + 0.017 * sin(2 * .pi * 100 * t)
        }
        let vadNoisy = try SileroVAD()
        vadNoisy.setSensitivity(0.82)
        let noisyEvents = vadNoisy.process(noisyStream)
        let noisyUtterances = extractUtterances(noisyEvents)
        XCTAssertGreaterThanOrEqual(
            noisyUtterances.count,
            1,
            "Silero VAD should still detect whisper speech buried under 3x louder fan hum"
        )
    }

    func testAudioGainNormalizerBoostsWhisperWithoutClippingOrBoostingSilence() {
        let sampleCount = 16_000 // 1 second @ 16 kHz

        // 1. Quiet 400 Hz tone simulating whisper (rms = 0.003) -> should lift ~14x (to ~0.042)
        let whisperTone = (0..<sampleCount).map { i -> Float in
            0.003 * sqrt(2.0) * sin(2 * .pi * 400 * Float(i) / 16_000.0)
        }
        let boostedWhisper = AudioGainNormalizer.normalizeForASR(whisperTone)
        let boostedRMS = EnergyVAD.rms(boostedWhisper)
        XCTAssertGreaterThan(boostedRMS, 0.035, "Whisper audio should be lifted for SenseVoice")
        XCTAssertLessThan(boostedRMS, 0.11, "Whisper boost should stay inside ASR sweet spot")

        // 2. Normal speech level (rms = 0.10) -> should NOT be amplified
        let normalTone = (0..<sampleCount).map { i -> Float in
            0.10 * sqrt(2.0) * sin(2 * .pi * 400 * Float(i) / 16_000.0)
        }
        let normalOut = AudioGainNormalizer.normalizeForASR(normalTone)
        let normalRMS = EnergyVAD.rms(normalOut)
        XCTAssertEqual(normalRMS, 0.10, accuracy: 0.015)

        // 3. Digital floor hiss (rms = 0.0001) -> below minActiveRMS, must NOT be amplified
        let floorTone = (0..<sampleCount).map { i -> Float in
            0.0001 * sqrt(2.0) * sin(2 * .pi * 400 * Float(i) / 16_000.0)
        }
        let floorOut = AudioGainNormalizer.normalizeForASR(floorTone)
        XCTAssertLessThan(EnergyVAD.rms(floorOut), 0.0002)

        // 4. Whisper with a sudden sharp transient -> soft-knee limiter prevents hard clipping (> 0.96)
        var spikyWhisper = whisperTone
        spikyWhisper[4_000] = 0.25
        let limitedOut = AudioGainNormalizer.normalizeForASR(spikyWhisper)
        let maxAbs = limitedOut.reduce(Float(0)) { max($0, abs($1)) }
        XCTAssertLessThanOrEqual(maxAbs, 0.965, "Soft-knee limiter must prevent hard clipping")
    }

    func testWhisperEndToEndWithSenseVoiceIfModelAvailable() throws {
        let modelPath = "/Users/scott/.transcribe_models/SenseVoiceSmall-Q8_0.gguf"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: modelPath), "Local SenseVoice GGUF model not present")

        let speech = try synthesizeMandarinClip(text: "今天天气不错，我们测试气口说话")
        let whisper = scaleRMS(speech, targetRMS: 0.004)
        let stream = [Float](repeating: 0, count: 8_000) + whisper + [Float](repeating: 0, count: 16_000)

        let vad = try SileroVAD()
        vad.setSensitivity(0.82)
        let utterances = extractUtterances(vad.process(stream))
        let detected = try XCTUnwrap(utterances.first, "Silero VAD should capture whisper utterance")

        let normalized = AudioGainNormalizer.normalizeForASR(detected)
        let transcriber = Transcriber()
        try transcriber.load(modelURL: URL(fileURLWithPath: modelPath))
        let text = try transcriber.transcribe(normalized)
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "SenseVoice should transcribe AGC-lifted whisper speech")
    }

    // MARK: - Helpers

    private func extractUtterances(_ events: [EnergyVAD.Event]) -> [[Float]] {
        events.compactMap { event in
            if case .speechEnd(let pcm) = event { return pcm }
            return nil
        }
    }

    private func scaleRMS(_ samples: [Float], targetRMS: Float) -> [Float] {
        let current = EnergyVAD.rms(samples)
        guard current > 1e-7 else { return samples }
        let factor = targetRMS / current
        return samples.map { $0 * factor }
    }

    private func synthesizeMandarinClip(text: String) throws -> [Float] {
        let sayURL = URL(fileURLWithPath: "/usr/bin/say")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: sayURL.path), "macOS say utility unavailable")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("silero-vad-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let aiffURL = tempDir.appendingPathComponent("speech.aiff")
        let wavURL = tempDir.appendingPathComponent("speech.wav")

        try runTool(sayURL.path, args: ["-v", "Tingting", "-o", aiffURL.path, text])
        try runTool("/usr/bin/afconvert", args: ["-f", "WAVE", "-d", "LEF32@16000", "-c", "1", aiffURL.path, wavURL.path])

        let file = try AVAudioFile(forReading: wavURL)
        let frameCount = AVAudioFrameCount(file.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
            throw XCTSkip("Could not allocate PCM buffer")
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else {
            throw XCTSkip("Missing float channel data")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    private func runTool(_ path: String, args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw XCTSkip("\(path) exited with status \(proc.terminationStatus)")
        }
    }
}
