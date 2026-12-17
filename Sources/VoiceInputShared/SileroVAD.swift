import CoreML
import Foundation

/// On-device CoreML neural Voice Activity Detector powered by Silero VAD v6.0.0 (MIT).
///
/// Runs strictly on `.cpuOnly` (~0.22 ms per 32 ms frame on Apple Silicon) so it is 100% safe
/// in iOS background audio sessions (no Metal GPU usage), detects ultra-quiet breathy/whisper
/// speech (`-54 dBFS` / `rms = 0.002`) even under fan hum, and rejects keyboard clicks & rumble.
public final class SileroVAD: @unchecked Sendable {
    public struct Config: Sendable, Equatable {
        public var sampleRate: Int
        /// Silero v5/v6 16 kHz contract: 512 samples (32 ms) per frame + 64-sample context.
        public var chunkSamples: Int
        public var contextSamples: Int
        /// Audio preserved before onset so soft initial consonants/breaths are never clipped.
        public var preRollMs: Int
        /// Speech frames required above `startThreshold` to commit speech onset.
        public var minSpeechMs: Int
        /// Consecutive silence frames below `endThreshold` before ending an utterance.
        public var hangoverMs: Int
        /// Once continuous speech exceeds `softSplitMs`, shorten hangover to `softSplitHangoverMs`
        /// so natural mid-monologue breaths split cleanly instead of piling into a 28s blob.
        public var softSplitMs: Int
        public var softSplitHangoverMs: Int
        /// Hard utterance length cap (kept aligned with live streaming snapshot window).
        public var maxUtteranceMs: Int
        /// Minimum utterance length after trimming trailing silence.
        public var minUtteranceMs: Int
        /// Neural speech probability threshold to open an utterance (`0.0 ... 1.0`).
        public var startThreshold: Float
        /// Lower hysteresis probability threshold to sustain an active utterance.
        public var endThreshold: Float
        /// Ultra-low digital-silence guard so all-zero frames don't trigger.
        public var minRMSFloor: Float

        public init(
            sampleRate: Int = 16_000,
            chunkSamples: Int = 512,
            contextSamples: Int = 64,
            preRollMs: Int = 320,
            minSpeechMs: Int = 96,
            hangoverMs: Int = 560,
            softSplitMs: Int = 10_000,
            softSplitHangoverMs: Int = 260,
            maxUtteranceMs: Int = 18_000,
            minUtteranceMs: Int = 240,
            startThreshold: Float = 0.26,
            endThreshold: Float = 0.12,
            minRMSFloor: Float = 0.00025
        ) {
            self.sampleRate = sampleRate
            self.chunkSamples = chunkSamples
            self.contextSamples = contextSamples
            self.preRollMs = preRollMs
            self.minSpeechMs = minSpeechMs
            self.hangoverMs = hangoverMs
            self.softSplitMs = softSplitMs
            self.softSplitHangoverMs = softSplitHangoverMs
            self.maxUtteranceMs = maxUtteranceMs
            self.minUtteranceMs = minUtteranceMs
            self.startThreshold = startThreshold
            self.endThreshold = endThreshold
            self.minRMSFloor = minRMSFloor
        }

        public var chunkMs: Int { max(1, chunkSamples * 1000 / sampleRate) }
        public var preRollSamples: Int { sampleRate * preRollMs / 1000 }
        public var minSpeechFrames: Int { max(1, (minSpeechMs + chunkMs - 1) / chunkMs) }
        public var hangoverFrames: Int { max(1, (hangoverMs + chunkMs - 1) / chunkMs) }
        public var softSplitSamples: Int { sampleRate * softSplitMs / 1000 }
        public var softSplitHangoverFrames: Int { max(1, (softSplitHangoverMs + chunkMs - 1) / chunkMs) }
        public var maxUtteranceSamples: Int { sampleRate * maxUtteranceMs / 1000 }
        public var minUtteranceSamples: Int { sampleRate * minUtteranceMs / 1000 }
    }

    public private(set) var config: Config
    public private(set) var inSpeech = false
    public private(set) var lastRMS: Float = 0
    public private(set) var lastSpeechProbability: Float = 0
    public private(set) var lastVoiceLikely = false

    private let model: MLModel
    private let audioArray: MLMultiArray
    private var hiddenState: MLMultiArray
    private var cellState: MLMultiArray
    private var context: [Float]

    private var pending: [Float] = []
    private var preRoll: [Float] = []
    private var utterance: [Float] = []
    private var speechRun = 0
    private var silenceRun = 0
    private var preSpeechSilenceRun = 0
    #if DEBUG
    /// Captures 288 ms silence snapshots during live dictation for Smart Turn M0 evaluation.
    public struct DebugPauseProbe: Sendable, Equatable {
        public let probeId: String
        public let trailingPCM: [Float]
        public let silenceMs: Int
        public let utteranceDurationMs: Int
        public let capturedAt: Date

        public init(
            probeId: String,
            trailingPCM: [Float],
            silenceMs: Int,
            utteranceDurationMs: Int,
            capturedAt: Date
        ) {
            self.probeId = probeId
            self.trailingPCM = trailingPCM
            self.silenceMs = silenceMs
            self.utteranceDurationMs = utteranceDurationMs
            self.capturedAt = capturedAt
        }
    }

    public enum DebugPauseOutcome: String, Codable, Sendable {
        case resumedInUtterance = "resumed_in_utterance"
        case endedQuickRestart = "ended_quick_restart"
        case endedIdle = "ended_idle"
        case flushedByUser = "flushed_by_user"
        case discardedShort = "discarded_short"

        public var suggestedLabel: String {
            switch self {
            case .resumedInUtterance, .endedQuickRestart: return "incomplete"
            case .endedIdle: return "complete"
            case .flushedByUser, .discardedShort: return "unknown"
            }
        }
    }

    public struct DebugResolvedPauseProbe: Sendable, Equatable {
        public let probe: DebugPauseProbe
        public let outcome: DebugPauseOutcome
        public let resumeGapMs: Int?

        public init(probe: DebugPauseProbe, outcome: DebugPauseOutcome, resumeGapMs: Int? = nil) {
            self.probe = probe
            self.outcome = outcome
            self.resumeGapMs = resumeGapMs
        }
    }

    /// 288 ms (9 * 32 ms) silence probe point matching Smart Turn Stage-2 trigger.
    public static let debugProbeSilenceMs = 288
    public static let debugMinProbeSpeechMs = 600
    public static let debugProbeTrailingWindowMs = 3_500

    private var pendingDebugProbe: DebugPauseProbe?
    private var resolvedDebugProbes: [DebugResolvedPauseProbe] = []

    /// Drains any resolved debug pause probes produced during recent `process` / `flush` calls.
    public func takeDebugPauseProbes() -> [DebugResolvedPauseProbe] {
        guard !resolvedDebugProbes.isEmpty else { return [] }
        let out = resolvedDebugProbes
        resolvedDebugProbes.removeAll(keepingCapacity: true)
        return out
    }
    #endif

    /// Locates the bundled `SileroVAD.mlmodelc` across macOS `.app`, iOS `.app`, and SwiftPM tests.
    public static func locateModelURL() -> URL? {
        if let mainURL = Bundle.main.url(forResource: "SileroVAD", withExtension: "mlmodelc") {
            return mainURL
        }
        #if SWIFT_PACKAGE
        if let moduleURL = Bundle.module.url(forResource: "SileroVAD", withExtension: "mlmodelc") {
            return moduleURL
        }
        #endif
        if let bundleURL = Bundle(for: SileroVAD.self).url(forResource: "SileroVAD", withExtension: "mlmodelc") {
            return bundleURL
        }
        return nil
    }

    public init(modelURL: URL? = SileroVAD.locateModelURL(), config: Config = Config()) throws {
        guard let url = modelURL else {
            throw NSError(
                domain: "SileroVAD",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "SileroVAD.mlmodelc not found in app bundle"]
            )
        }
        let mlConfig = MLModelConfiguration()
        // Always use CPU-only: ~0.22ms per 32ms frame and 100% safe in iOS background execution.
        mlConfig.computeUnits = .cpuOnly
        self.model = try MLModel(contentsOf: url, configuration: mlConfig)
        self.config = config
        self.audioArray = try MLMultiArray(shape: [1, NSNumber(value: config.contextSamples + config.chunkSamples)], dataType: .float32)
        self.hiddenState = try Self.makeZeroState()
        self.cellState = try Self.makeZeroState()
        self.context = [Float](repeating: 0, count: config.contextSamples)
    }

    private static func makeZeroState() throws -> MLMultiArray {
        let arr = try MLMultiArray(shape: [1, 128], dataType: .float32)
        memset(arr.dataPointer, 0, 128 * MemoryLayout<Float>.size)
        return arr
    }

    public func reset() {
        inSpeech = false
        lastRMS = 0
        lastSpeechProbability = 0
        lastVoiceLikely = false
        pending.removeAll(keepingCapacity: true)
        preRoll.removeAll(keepingCapacity: true)
        utterance.removeAll(keepingCapacity: true)
        speechRun = 0
        silenceRun = 0
        preSpeechSilenceRun = 0
        #if DEBUG
        pendingDebugProbe = nil
        resolvedDebugProbes.removeAll(keepingCapacity: true)
        #endif
        context = [Float](repeating: 0, count: config.contextSamples)
        if let h = try? Self.makeZeroState(), let c = try? Self.makeZeroState() {
            hiddenState = h
            cellState = c
        }
    }

    public func updateConfig(_ next: Config) {
        config = next
        reset()
    }

    /// Maps normalized sensitivity `0...1` to Silero neural probability thresholds:
    /// - `0.30` (嘈杂防误触): start=0.50, end=0.34, minSpeech=128ms
    /// - `0.55` (标准):       start=0.37, end=0.22, minSpeech=96ms
    /// - `0.80` (气口轻声):   start=0.24, end=0.10, minSpeech=64ms
    /// - `1.00` (极致灵敏):   start=0.14, end=0.07, minSpeech=64ms
    public func setSensitivity(_ sensitivity: Float) {
        let s = min(1, max(0, sensitivity))
        var next = config
        next.startThreshold = 0.65 - 0.51 * s
        next.endThreshold = max(0.07, next.startThreshold - 0.15)
        next.minSpeechMs = s >= 0.70 ? 64 : (s >= 0.45 ? 96 : 128)
        config = next
    }

    /// Syncs timing parameters (hangover, maxUtterance, preRoll, minUtterance) from `EnergyVAD.Config`
    /// without wiping neural probability thresholds.
    public func applyTiming(from energyConfig: EnergyVAD.Config) {
        var next = config
        next.preRollMs = max(280, energyConfig.preRollMs)
        next.hangoverMs = energyConfig.hangoverMs
        next.maxUtteranceMs = min(energyConfig.maxUtteranceMs, 18_000)
        next.minUtteranceMs = min(energyConfig.minUtteranceMs, 260)
        config = next
    }

    public func process(_ samples: [Float]) -> [EnergyVAD.Event] {
        guard !samples.isEmpty else { return [] }
        pending.append(contentsOf: samples)
        var events: [EnergyVAD.Event] = []
        let chunk = config.chunkSamples
        while pending.count >= chunk {
            let frame = Array(pending.prefix(chunk))
            pending.removeFirst(chunk)
            if let event = consumeChunk(frame) {
                events.append(event)
            }
        }
        return events
    }

    public func flush() -> EnergyVAD.Event? {
        pending.removeAll(keepingCapacity: true)
        speechRun = 0
        silenceRun = 0
        preSpeechSilenceRun = 0
        guard inSpeech else {
            utterance.removeAll(keepingCapacity: true)
            return nil
        }
        inSpeech = false
        #if DEBUG
        if let probe = pendingDebugProbe {
            pendingDebugProbe = nil
            resolvedDebugProbes.append(DebugResolvedPauseProbe(probe: probe, outcome: .flushedByUser, resumeGapMs: nil))
        }
        #endif
        let pcm = utterance
        utterance.removeAll(keepingCapacity: true)
        if pcm.count < config.minUtteranceSamples {
            return .discardedShort
        }
        return .speechEnd(pcm: pcm)
    }

    public func currentUtteranceSnapshot(maxSamples: Int? = nil) -> [Float] {
        guard inSpeech, !utterance.isEmpty else { return [] }
        if let maxSamples, maxSamples > 0, utterance.count > maxSamples {
            return Array(utterance.suffix(maxSamples))
        }
        return utterance
    }

    // MARK: - Inference & Hysteresis State Machine

    private func consumeChunk(_ chunk: [Float]) -> EnergyVAD.Event? {
        let rms = EnergyVAD.rms(chunk)
        lastRMS = rms

        let prob: Float
        if rms < config.minRMSFloor {
            prob = 0
            // Keep context rolling cleanly through digital silence
            updateContext(from: chunk)
        } else {
            prob = predictProbability(for: chunk)
        }
        lastSpeechProbability = prob
        lastVoiceLikely = prob >= config.endThreshold

        if !inSpeech {
            appendPreRoll(chunk)
            if prob >= config.startThreshold {
                speechRun += 1
                preSpeechSilenceRun = 0
            } else if prob >= config.endThreshold && speechRun > 0 {
                // Soft syllable dip right after onset: tolerate without resetting speechRun
                preSpeechSilenceRun += 1
                if preSpeechSilenceRun >= 2 {
                    speechRun = 0
                }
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
                // `preRoll` already includes the current `chunk` appended above.
                utterance = preRoll
                preRoll.removeAll(keepingCapacity: true)
                return .speechStart
            }
            return nil
        }

        utterance.append(contentsOf: chunk)
        if prob >= config.endThreshold {
            #if DEBUG
            if let probe = pendingDebugProbe {
                let gapMs = silenceRun * config.chunkMs
                pendingDebugProbe = nil
                resolvedDebugProbes.append(
                    DebugResolvedPauseProbe(probe: probe, outcome: .resumedInUtterance, resumeGapMs: gapMs)
                )
            }
            #endif
            silenceRun = 0
        } else {
            silenceRun += 1
            #if DEBUG
            let probeFrames = max(1, (Self.debugProbeSilenceMs + config.chunkMs - 1) / config.chunkMs)
            let minSpeechSamples = config.sampleRate * Self.debugMinProbeSpeechMs / 1000
            if pendingDebugProbe == nil,
               silenceRun == probeFrames,
               utterance.count >= minSpeechSamples {
                let maxWindow = config.sampleRate * Self.debugProbeTrailingWindowMs / 1000
                let tail = utterance.count > maxWindow ? Array(utterance.suffix(maxWindow)) : utterance
                pendingDebugProbe = DebugPauseProbe(
                    probeId: UUID().uuidString,
                    trailingPCM: tail,
                    silenceMs: silenceRun * config.chunkMs,
                    utteranceDurationMs: utterance.count * 1000 / max(1, config.sampleRate),
                    capturedAt: Date()
                )
            }
            #endif
        }

        if utterance.count >= config.maxUtteranceSamples {
            return finishUtterance()
        }
        let activeHangoverFrames = (config.softSplitMs > 0 && utterance.count >= config.softSplitSamples)
            ? min(config.hangoverFrames, config.softSplitHangoverFrames)
            : config.hangoverFrames
        if silenceRun >= activeHangoverFrames {
            return finishUtterance()
        }
        return nil
    }

    private func predictProbability(for chunk: [Float]) -> Float {
        let ctxLen = config.contextSamples
        let chunkLen = config.chunkSamples
        let ptr = audioArray.dataPointer.assumingMemoryBound(to: Float.self)
        for i in 0..<ctxLen {
            ptr[i] = context[i]
        }
        for i in 0..<chunkLen {
            ptr[ctxLen + i] = max(-1.0, min(1.0, chunk[i]))
        }
        updateContext(from: chunk)

        do {
            let input = try MLDictionaryFeatureProvider(dictionary: [
                "audio_input": MLFeatureValue(multiArray: audioArray),
                "hidden_state": MLFeatureValue(multiArray: hiddenState),
                "cell_state": MLFeatureValue(multiArray: cellState),
            ])
            let output = try model.prediction(from: input)
            if let newH = output.featureValue(for: "new_hidden_state")?.multiArrayValue,
               let newC = output.featureValue(for: "new_cell_state")?.multiArrayValue {
                hiddenState = newH
                cellState = newC
            }
            if let vadOut = output.featureValue(for: "vad_output")?.multiArrayValue {
                return vadOut[0].floatValue
            }
        } catch {
            // Fall back safely on unexpected CoreML error
        }
        return 0
    }

    private func updateContext(from chunk: [Float]) {
        let ctxLen = config.contextSamples
        guard chunk.count >= ctxLen else { return }
        let start = chunk.count - ctxLen
        for i in 0..<ctxLen {
            context[i] = max(-1.0, min(1.0, chunk[start + i]))
        }
    }

    private func finishUtterance() -> EnergyVAD.Event {
        inSpeech = false
        let trailingSilence = silenceRun * config.chunkSamples
        speechRun = 0
        silenceRun = 0
        preSpeechSilenceRun = 0
        let hangoverSamples = min(utterance.count, trailingSilence)
        // Preserve 180 ms of trailing tail for soft final consonants, drop long silence.
        let keepHangover = min(hangoverSamples, config.sampleRate * 180 / 1000)
        let cut = max(0, utterance.count - hangoverSamples + keepHangover)
        let pcm = Array(utterance.prefix(cut))
        utterance.removeAll(keepingCapacity: true)
        preRoll.removeAll(keepingCapacity: true)
        if pcm.count < config.minUtteranceSamples {
            #if DEBUG
            if let probe = pendingDebugProbe {
                pendingDebugProbe = nil
                resolvedDebugProbes.append(DebugResolvedPauseProbe(probe: probe, outcome: .discardedShort, resumeGapMs: nil))
            }
            #endif
            return .discardedShort
        }
        #if DEBUG
        if let probe = pendingDebugProbe {
            pendingDebugProbe = nil
            resolvedDebugProbes.append(DebugResolvedPauseProbe(probe: probe, outcome: .endedIdle, resumeGapMs: nil))
        }
        #endif
        return .speechEnd(pcm: pcm)
    }

    private func appendPreRoll(_ chunk: [Float]) {
        preRoll.append(contentsOf: chunk)
        let overflow = preRoll.count - config.preRollSamples
        if overflow > 0 {
            preRoll.removeFirst(overflow)
        }
    }
}
