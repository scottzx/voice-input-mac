import XCTest
@testable import VoiceInputCore

final class EnergyVADTests: XCTestCase {
    func testSilenceDoesNotStart() {
        var vad = EnergyVAD()
        let silence = [Float](repeating: 0, count: 16_000)
        let events = vad.process(silence)
        XCTAssertTrue(events.isEmpty)
        XCTAssertFalse(vad.inSpeech)
    }

    func testSpeechThenSilenceEmitsUtterance() {
        var config = EnergyVAD.Config()
        config.hangoverMs = 200
        config.minSpeechMs = 80
        config.minUtteranceMs = 80
        config.preRollMs = 40
        config.absStart = 0.02
        config.absEnd = 0.01
        var vad = EnergyVAD(config: config)

        let tone = sine(hz: 220, seconds: 0.6, amplitude: 0.2)
        let gap = [Float](repeating: 0, count: 16_000 / 2)
        var events = vad.process(tone)
        events.append(contentsOf: vad.process(gap))

        let ends = events.compactMap { event -> [Float]? in
            if case .speechEnd(let pcm) = event { return pcm }
            return nil
        }
        XCTAssertEqual(ends.count, 1)
        XCTAssertGreaterThan(ends[0].count, 16_000 / 10)
        XCTAssertFalse(vad.inSpeech)
    }

    func testShortBlipIsDiscarded() {
        var config = EnergyVAD.Config()
        config.minSpeechMs = 20
        config.minUtteranceMs = 400
        config.hangoverMs = 80
        config.absStart = 0.02
        var vad = EnergyVAD(config: config)
        let blip = sine(hz: 440, seconds: 0.04, amplitude: 0.3)
        let gap = [Float](repeating: 0, count: 8_000)
        let events = vad.process(blip + gap)
        XCTAssertTrue(events.contains(.discardedShort) || events.isEmpty)
        XCTAssertFalse(events.contains { if case .speechEnd = $0 { return true }; return false })
    }

    func testRearmCapturesQuieterNextSentenceRightAfterUtterance() {
        var vad = EnergyVAD(config: EnergyVAD.configForRearmTests())
        let ends = utteranceEnds(vad.process(secondSentenceProbe()))
        XCTAssertEqual(ends.count, 2, "the quieter next sentence must open a second utterance")
    }

    func testWithoutRearmQuieterNextSentenceIsMissed() {
        var config = EnergyVAD.configForRearmTests()
        config.rearmMs = 0
        var vad = EnergyVAD(config: config)
        let ends = utteranceEnds(vad.process(secondSentenceProbe()))
        XCTAssertEqual(ends.count, 1, "documents the lockout the re-arm window exists to fix")
    }

    func testIsolatedEnergyDipsDoNotAbortSpeechRun() {
        var config = EnergyVAD.configForRearmTests()
        config.rearmMs = 0
        var vad = EnergyVAD(config: config)
        // Speech-like onset: loud frames alternating with single dips, so no
        // run of consecutive voiced frames ever reaches minSpeechFrames.
        let onset = tone(frames: 1, rms: 0.15)
            + tone(frames: 1, rms: 0.005)
            + tone(frames: 1, rms: 0.15)
            + tone(frames: 1, rms: 0.005)
            + tone(frames: 3, rms: 0.15)
        let events = vad.process(onset + tone(frames: 15, rms: 0.15))
        XCTAssertTrue(events.contains(.speechStart))
        XCTAssertTrue(vad.inSpeech)
    }

    func testNoiseFloorStillTracksAmbientOutsideRearmWindow() {
        var config = EnergyVAD.configForRearmTests()
        config.rearmMs = 20
        var vad = EnergyVAD(config: config)
        let initialFloor = vad.noiseFloor
        // Sustained level above the end gate but below the start gate: steady ambient,
        // not speech. It must still lift the floor instead of triggering forever.
        _ = vad.process(tone(frames: 120, rms: 0.015))
        XCTAssertGreaterThan(vad.noiseFloor, initialFloor)
        XCTAssertFalse(vad.inSpeech)
    }

    func testSecondUtteranceAfterHangoverIsCaptured() {
        var config = EnergyVAD.Config()
        config.hangoverMs = 200
        config.minSpeechMs = 80
        config.minUtteranceMs = 80
        config.preRollMs = 40
        config.absStart = 0.02
        config.absEnd = 0.01
        var vad = EnergyVAD(config: config)

        let first = sine(hz: 220, seconds: 0.5, amplitude: 0.2)
        let gap = [Float](repeating: 0, count: 16_000 / 2)
        let second = sine(hz: 330, seconds: 0.5, amplitude: 0.2)
        let tail = [Float](repeating: 0, count: 16_000 / 2)
        let events = vad.process(first + gap + second + tail)
        let ends = events.compactMap { event -> [Float]? in
            if case .speechEnd(let pcm) = event { return pcm }
            return nil
        }
        XCTAssertEqual(ends.count, 2)
        XCTAssertFalse(vad.inSpeech)
    }

    func testFlushEndsOpenUtterance() {
        var vad = EnergyVAD()
        _ = vad.process(sine(hz: 180, seconds: 0.8, amplitude: 0.25))
        XCTAssertTrue(vad.inSpeech)
        let event = vad.flush()
        guard case .speechEnd(let pcm)? = event else {
            return XCTFail("expected speechEnd, got \(String(describing: event))")
        }
        XCTAssertGreaterThan(pcm.count, 1000)
        XCTAssertFalse(vad.inSpeech)
    }

    private func sine(hz: Float, seconds: Double, amplitude: Float) -> [Float] {
        let n = Int(16_000 * seconds)
        let omega = 2 * Float.pi * hz / 16_000
        return (0..<n).map { i in amplitude * sin(omega * Float(i)) }
    }

    /// Exactly `frames` whole 20 ms frames at the requested RMS, so VAD state
    /// transitions land on frame boundaries.
    private func tone(frames: Int, rms: Float, hz: Float = 220) -> [Float] {
        sine(hz: hz, seconds: Double(frames) * 0.02, amplitude: rms * 1.4142136)
    }

    /// Loud sentence, a real pause that closes it, then a sentence roughly 10 dB
    /// quieter: strong enough to see on the level meter, too weak for the start gate.
    private func secondSentenceProbe() -> [Float] {
        tone(frames: 20, rms: 0.0005)
            + tone(frames: 15, rms: 0.15)
            + tone(frames: 12, rms: 0.0005)
            + tone(frames: 15, rms: 0.015, hz: 280)
            + tone(frames: 12, rms: 0.0005)
    }

    private func utteranceEnds(_ events: [EnergyVAD.Event]) -> [[Float]] {
        events.compactMap { event in
            if case .speechEnd(let pcm) = event { return pcm }
            return nil
        }
    }
}

extension EnergyVAD {
    static func configForRearmTests() -> Config {
        var config = Config()
        config.hangoverMs = 200
        config.minSpeechMs = 60
        config.minUtteranceMs = 80
        config.preRollMs = 40
        config.rearmMs = 900
        config.absStart = 0.02
        config.absEnd = 0.01
        return config
    }
}
