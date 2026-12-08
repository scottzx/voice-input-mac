import Foundation

/// Owns the energy VAD. All methods hop onto `queue`; callers never touch `EnergyVAD` directly.
public final class AudioPipeline: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var events: [EnergyVAD.Event]
        public var rms: Float
        public var inSpeech: Bool
        public var voiceLikely: Bool
        public var noiseFloor: Float
        public var startGate: Float
        public var endGate: Float

        public init(
            events: [EnergyVAD.Event],
            rms: Float,
            inSpeech: Bool,
            voiceLikely: Bool,
            noiseFloor: Float = 0,
            startGate: Float = 0,
            endGate: Float = 0
        ) {
            self.events = events
            self.rms = rms
            self.inSpeech = inSpeech
            self.voiceLikely = voiceLikely
            self.noiseFloor = noiseFloor
            self.startGate = startGate
            self.endGate = endGate
        }
    }

    public let queue = DispatchQueue(label: "voice.input.audio")
    private var vad = EnergyVAD()

    public init() {}

    public func setSensitivity(_ value: Float) {
        queue.async { self.vad.setSensitivity(value) }
    }

    public func updateConfig(_ config: EnergyVAD.Config) {
        queue.async { self.vad.updateConfig(config) }
    }

    public func reset() {
        queue.async { self.vad.reset() }
    }

    public func currentUtteranceSnapshot(maxSeconds: Double = 10, then: @escaping ([Float]) -> Void) {
        queue.async {
            let maxSamples = Int(Double(self.vad.config.sampleRate) * maxSeconds)
            then(self.vad.currentUtteranceSnapshot(maxSamples: maxSamples))
        }
    }

    public func process(_ samples: [Float], then: @escaping (Snapshot) -> Void) {
        queue.async {
            let events = self.vad.process(samples)
            then(
                Snapshot(
                    events: events,
                    rms: self.vad.lastRMS,
                    inSpeech: self.vad.inSpeech,
                    voiceLikely: self.vad.lastVoiceLikely,
                    noiseFloor: self.vad.noiseFloor,
                    startGate: self.vad.currentStartGate,
                    endGate: self.vad.currentEndGate
                )
            )
        }
    }

    public func flush(then: @escaping (EnergyVAD.Event?) -> Void) {
        queue.async {
            then(self.vad.flush())
        }
    }
}
