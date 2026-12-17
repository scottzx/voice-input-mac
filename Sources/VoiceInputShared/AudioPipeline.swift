import Foundation

/// Owns the streaming VAD (CoreML Silero VAD v6 neural engine when bundled, falling back cleanly
/// to `EnergyVAD` if unavailable). All methods hop onto `queue`; callers never touch VAD state directly.
public final class AudioPipeline: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var events: [EnergyVAD.Event]
        public var rms: Float
        public var inSpeech: Bool
        public var voiceLikely: Bool
        public var noiseFloor: Float
        public var startGate: Float
        public var endGate: Float
        /// Neural speech probability (`0...1`) when Silero VAD is active, else `0`.
        public var speechProbability: Float
        #if DEBUG
        /// Debug-only 288 ms silence snapshots resolved during this audio chunk.
        public var debugPauseProbes: [SileroVAD.DebugResolvedPauseProbe]
        #endif

        public init(
            events: [EnergyVAD.Event],
            rms: Float,
            inSpeech: Bool,
            voiceLikely: Bool,
            noiseFloor: Float = 0,
            startGate: Float = 0,
            endGate: Float = 0,
            speechProbability: Float = 0
        ) {
            self.events = events
            self.rms = rms
            self.inSpeech = inSpeech
            self.voiceLikely = voiceLikely
            self.noiseFloor = noiseFloor
            self.startGate = startGate
            self.endGate = endGate
            self.speechProbability = speechProbability
            #if DEBUG
            self.debugPauseProbes = []
            #endif
        }
    }

    public let queue = DispatchQueue(label: "voice.input.audio")
    private var energyVAD = EnergyVAD()
    private var sileroVAD: SileroVAD?
    public let isUsingNeuralVAD: Bool

    public var vadBackendName: String {
        isUsingNeuralVAD ? "Silero VAD v6 (CoreML)" : "Energy VAD"
    }

    public init(preferNeuralVAD: Bool = true) {
        if preferNeuralVAD, let neural = try? SileroVAD() {
            self.sileroVAD = neural
            self.isUsingNeuralVAD = true
        } else {
            self.sileroVAD = nil
            self.isUsingNeuralVAD = false
        }
    }

    public func setSensitivity(_ value: Float) {
        queue.async {
            self.energyVAD.setSensitivity(value)
            self.sileroVAD?.setSensitivity(value)
        }
    }

    public func updateConfig(_ config: EnergyVAD.Config) {
        queue.async {
            self.energyVAD.updateConfig(config)
            self.sileroVAD?.applyTiming(from: config)
        }
    }

    public func reset() {
        queue.async {
            self.energyVAD.reset()
            self.sileroVAD?.reset()
        }
    }

    public func currentUtteranceSnapshot(maxSeconds: Double = 10, then: @escaping ([Float]) -> Void) {
        queue.async {
            if let silero = self.sileroVAD {
                let maxSamples = Int(Double(silero.config.sampleRate) * maxSeconds)
                then(silero.currentUtteranceSnapshot(maxSamples: maxSamples))
            } else {
                let maxSamples = Int(Double(self.energyVAD.config.sampleRate) * maxSeconds)
                then(self.energyVAD.currentUtteranceSnapshot(maxSamples: maxSamples))
            }
        }
    }

    public func process(_ samples: [Float], then: @escaping (Snapshot) -> Void) {
        queue.async {
            if let silero = self.sileroVAD {
                let events = silero.process(samples)
                var snap = Snapshot(
                    events: events,
                    rms: silero.lastRMS,
                    inSpeech: silero.inSpeech,
                    voiceLikely: silero.lastVoiceLikely,
                    noiseFloor: 0,
                    startGate: silero.config.startThreshold,
                    endGate: silero.config.endThreshold,
                    speechProbability: silero.lastSpeechProbability
                )
                #if DEBUG
                snap.debugPauseProbes = silero.takeDebugPauseProbes()
                #endif
                then(snap)
            } else {
                let events = self.energyVAD.process(samples)
                then(
                    Snapshot(
                        events: events,
                        rms: self.energyVAD.lastRMS,
                        inSpeech: self.energyVAD.inSpeech,
                        voiceLikely: self.energyVAD.lastVoiceLikely,
                        noiseFloor: self.energyVAD.noiseFloor,
                        startGate: self.energyVAD.currentStartGate,
                        endGate: self.energyVAD.currentEndGate,
                        speechProbability: 0
                    )
                )
            }
        }
    }

    public func flush(then: @escaping (EnergyVAD.Event?) -> Void) {
        queue.async {
            if let silero = self.sileroVAD {
                then(silero.flush())
            } else {
                then(self.energyVAD.flush())
            }
        }
    }

    #if DEBUG
    public func flushWithDebugProbes(then: @escaping (EnergyVAD.Event?, [SileroVAD.DebugResolvedPauseProbe]) -> Void) {
        queue.async {
            if let silero = self.sileroVAD {
                let event = silero.flush()
                let probes = silero.takeDebugPauseProbes()
                then(event, probes)
            } else {
                then(self.energyVAD.flush(), [])
            }
        }
    }
    #endif
}
