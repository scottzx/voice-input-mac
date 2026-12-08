import Foundation

/// Frame-level energy VAD with a slow noise floor, hysteresis, pre-roll, and hangover.
///
/// Call `process` with any-size 16 kHz mono float32 chunks. Completed utterances
/// are returned as events; leftover samples shorter than one frame stay buffered.
public struct EnergyVAD: Sendable {
    public struct Config: Sendable, Equatable {
        public var sampleRate: Int
        public var frameMs: Int
        /// Audio kept before the detected start so the first phoneme is not clipped.
        public var preRollMs: Int
        /// Consecutive speech frames required before a start is committed.
        public var minSpeechMs: Int
        /// Consecutive silence frames required before an utterance ends.
        public var hangoverMs: Int
        /// Hard cut so SenseVoice stays inside its ~30 s window.
        public var maxUtteranceMs: Int
        /// Drop utterances shorter than this after hangover.
        public var minUtteranceMs: Int
        /// After an utterance ends, reuse the lower end gate briefly so the next
        /// sentence does not need to punch through the higher start threshold.
        public var rearmMs: Int
        public var startMultiplier: Float
        public var endMultiplier: Float
        public var absStart: Float
        public var absEnd: Float
        public var noiseAttack: Float
        public var noiseRelease: Float

        public init(
            sampleRate: Int = 16_000,
            frameMs: Int = 20,
            preRollMs: Int = 280,
            minSpeechMs: Int = 180,
            hangoverMs: Int = 550,
            maxUtteranceMs: Int = 28_000,
            minUtteranceMs: Int = 280,
            rearmMs: Int = 900,
            startMultiplier: Float = 3.6,
            endMultiplier: Float = 2.2,
            absStart: Float = 0.012,
            absEnd: Float = 0.006,
            noiseAttack: Float = 0.04,
            noiseRelease: Float = 0.004
        ) {
            self.sampleRate = sampleRate
            self.frameMs = frameMs
            self.preRollMs = preRollMs
            self.minSpeechMs = minSpeechMs
            self.hangoverMs = hangoverMs
            self.maxUtteranceMs = maxUtteranceMs
            self.minUtteranceMs = minUtteranceMs
            self.rearmMs = rearmMs
            self.startMultiplier = startMultiplier
            self.endMultiplier = endMultiplier
            self.absStart = absStart
            self.absEnd = absEnd
            self.noiseAttack = noiseAttack
            self.noiseRelease = noiseRelease
        }

        public var frameSamples: Int { max(1, sampleRate * frameMs / 1000) }
        public var preRollSamples: Int { sampleRate * preRollMs / 1000 }
        public var minSpeechFrames: Int { max(1, minSpeechMs / frameMs) }
        public var hangoverFrames: Int { max(1, hangoverMs / frameMs) }
        public var maxUtteranceSamples: Int { sampleRate * maxUtteranceMs / 1000 }
        public var minUtteranceSamples: Int { sampleRate * minUtteranceMs / 1000 }
        public var rearmFrames: Int { max(1, rearmMs / frameMs) }
    }

    public enum Event: Sendable, Equatable {
        case speechStart
        case speechEnd(pcm: [Float])
        case discardedShort
    }

    public private(set) var config: Config
    public private(set) var inSpeech = false
    public private(set) var noiseFloor: Float = 0.003
    public private(set) var lastRMS: Float = 0
    /// RMS cleared the end gate on the latest frame (lower than start gate).
    public private(set) var lastVoiceLikely = false

    public var currentStartGate: Float { max(config.absStart, noiseFloor * config.startMultiplier) }
    public var currentEndGate: Float { max(config.absEnd, noiseFloor * config.endMultiplier) }

    private var pending: [Float] = []
    private var preRoll: [Float] = []
    private var utterance: [Float] = []
    private var speechRun = 0
    private var silenceRun = 0
    private var preSpeechSilenceRun = 0
    private var framesSinceUtteranceEnd = Int.max

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        inSpeech = false
        pending = []
        preRoll = []
        utterance = []
        speechRun = 0
        silenceRun = 0
        preSpeechSilenceRun = 0
        framesSinceUtteranceEnd = Int.max
        lastRMS = 0
        lastVoiceLikely = false
    }

    public mutating func updateConfig(_ config: Config) {
        self.config = config
        reset()
    }

    /// Scale start/end multipliers. `sensitivity` 0...1, default 0.55.
    public mutating func setSensitivity(_ sensitivity: Float) {
        let s = min(1, max(0, sensitivity))
        var next = config
        next.startMultiplier = 5.2 - 3.0 * s
        next.endMultiplier = 3.2 - 1.8 * s
        next.absStart = 0.020 - 0.014 * s
        next.absEnd = 0.010 - 0.007 * s
        updateConfig(next)
    }

    public mutating func process(_ samples: [Float]) -> [Event] {
        if samples.isEmpty { return [] }
        pending.append(contentsOf: samples)
        var events: [Event] = []
        let frame = config.frameSamples
        while pending.count >= frame {
            let frameSamples = Array(pending.prefix(frame))
            pending.removeFirst(frame)
            if let event = consumeFrame(frameSamples) {
                events.append(event)
            }
        }
        return events
    }

    /// Flush a trailing in-progress utterance (user stopped listening).
    public mutating func flush() -> Event? {
        pending = []
        speechRun = 0
        silenceRun = 0
        guard inSpeech else {
            utterance = []
            return nil
        }
        inSpeech = false
        let pcm = utterance
        utterance = []
        if pcm.count < config.minUtteranceSamples {
            return .discardedShort
        }
        return .speechEnd(pcm: pcm)
    }

    /// Returns a copy of the currently accumulated speech buffer (optionally capped to the
    /// trailing `maxSamples`) for non-destructive live preview while the user is still speaking.
    public func currentUtteranceSnapshot(maxSamples: Int? = nil) -> [Float] {
        guard inSpeech, !utterance.isEmpty else { return [] }
        if let maxSamples, maxSamples > 0, utterance.count > maxSamples {
            return Array(utterance.suffix(maxSamples))
        }
        return utterance
    }

    private mutating func consumeFrame(_ frame: [Float]) -> Event? {
        let rms = Self.rms(frame)
        lastRMS = rms
        let startGate = max(config.absStart, noiseFloor * config.startMultiplier)
        let endGate = max(config.absEnd, noiseFloor * config.endMultiplier)
        lastVoiceLikely = rms >= endGate
        let rearming = framesSinceUtteranceEnd < config.rearmFrames
        let idleGate = rearming ? endGate : startGate
        let voiced = rms >= (inSpeech ? endGate : idleGate)

        if !inSpeech {
            if framesSinceUtteranceEnd < Int.max {
                framesSinceUtteranceEnd += 1
            }
            // Inside the re-arm window a quieter next sentence must not ratchet the
            // floor toward itself; outside it, keep adapting so steady ambient noise
            // still raises the gates instead of triggering constantly.
            if !lastVoiceLikely || !rearming {
                updateNoise(rms)
            }
            appendPreRoll(frame)
            if voiced {
                speechRun += 1
                preSpeechSilenceRun = 0
            } else {
                preSpeechSilenceRun += 1
                if preSpeechSilenceRun >= 2 {
                    speechRun = 0
                }
            }
            if speechRun >= config.minSpeechFrames {
                inSpeech = true
                silenceRun = 0
                speechRun = 0
                preSpeechSilenceRun = 0
                framesSinceUtteranceEnd = Int.max
                utterance = preRoll
                utterance.append(contentsOf: frame)
                preRoll = []
                return .speechStart
            }
            return nil
        }

        utterance.append(contentsOf: frame)
        if voiced {
            silenceRun = 0
        } else {
            silenceRun += 1
            updateNoise(rms)
        }

        if utterance.count >= config.maxUtteranceSamples {
            return finishUtterance()
        }
        if silenceRun >= config.hangoverFrames {
            return finishUtterance()
        }
        return nil
    }

    private mutating func finishUtterance() -> Event {
        inSpeech = false
        speechRun = 0
        silenceRun = 0
        preSpeechSilenceRun = 0
        framesSinceUtteranceEnd = 0
        let hangoverSamples = min(utterance.count, config.hangoverFrames * config.frameSamples)
        // Keep a little hangover so plosives at the end survive, but drop long tail silence.
        let keepHangover = min(hangoverSamples, config.sampleRate * 180 / 1000)
        let cut = max(0, utterance.count - hangoverSamples + keepHangover)
        let pcm = Array(utterance.prefix(cut))
        utterance = []
        preRoll = []
        if pcm.count < config.minUtteranceSamples {
            return .discardedShort
        }
        return .speechEnd(pcm: pcm)
    }

    private mutating func appendPreRoll(_ frame: [Float]) {
        preRoll.append(contentsOf: frame)
        let overflow = preRoll.count - config.preRollSamples
        if overflow > 0 {
            preRoll.removeFirst(overflow)
        }
    }

    private mutating func updateNoise(_ rms: Float) {
        let alpha = rms > noiseFloor ? config.noiseRelease : config.noiseAttack
        noiseFloor = noiseFloor + alpha * (rms - noiseFloor)
        noiseFloor = min(max(noiseFloor, 0.0004), 0.05)
    }

    public static func rms(_ samples: [Float]) -> Float {
        if samples.isEmpty { return 0 }
        var sum: Float = 0
        for s in samples {
            sum += s * s
        }
        return sqrt(sum / Float(samples.count))
    }
}
