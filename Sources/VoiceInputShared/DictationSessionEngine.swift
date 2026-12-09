import Foundation

/// Unified utterance delivery event shared by macOS and iOS.
public struct UtteranceUpdate: Equatable, Sendable {
    public var utteranceId: String
    public var stage: UtteranceStage
    public var rawASR: String
    public var text: String
    public var usedLLM: Bool
    public var rawModelOutput: String?
    public var guardrailRejection: PolishGuardrailRejection?
    public var asrLatencyMs: Int?
    public var polishLatencyMs: Int?
    public var polishError: String?

    public init(
        utteranceId: String,
        stage: UtteranceStage,
        rawASR: String,
        text: String,
        usedLLM: Bool,
        rawModelOutput: String? = nil,
        guardrailRejection: PolishGuardrailRejection? = nil,
        asrLatencyMs: Int? = nil,
        polishLatencyMs: Int? = nil,
        polishError: String? = nil
    ) {
        self.utteranceId = utteranceId
        self.stage = stage
        self.rawASR = rawASR
        self.text = text
        self.usedLLM = usedLLM
        self.rawModelOutput = rawModelOutput
        self.guardrailRejection = guardrailRejection
        self.asrLatencyMs = asrLatencyMs
        self.polishLatencyMs = polishLatencyMs
        self.polishError = polishError
    }
}

/// Cross-platform dictation orchestration engine shared by macOS (`VoiceInputMac`) and iOS (`VoiceInputiOS`).
///
/// Unifies:
/// - VAD lifecycle (`speechStart` / `speechEnd` / `discardedShort` / `flush`)
/// - Non-overlapping live streaming preview with `StableStreamingPrefix` (LocalAgreement-2)
/// - Two-stage instant `.draft` emission + asynchronous LLM polishing `.final` emission
/// - FIFO utterance ordering so short utterances never overtake an earlier utterance awaiting polish.
@MainActor
public final class DictationSessionEngine {
    public struct Config: Sendable {
        public var enableLiveStreaming: Bool
        public var partialIntervalSeconds: TimeInterval
        public var minPartialSamples: Int
        public var maxPartialSnapshotSeconds: Double

        public init(
            enableLiveStreaming: Bool = true,
            partialIntervalSeconds: TimeInterval = 0.45,
            minPartialSamples: Int = 6_400,
            maxPartialSnapshotSeconds: Double = 16.0
        ) {
            self.enableLiveStreaming = enableLiveStreaming
            self.partialIntervalSeconds = partialIntervalSeconds
            self.minPartialSamples = minPartialSamples
            self.maxPartialSnapshotSeconds = maxPartialSnapshotSeconds
        }
    }

    public enum PhaseEvent: Sendable {
        case speechStart
        case discardedShort
        case transcribingStarted
        case polishingStarted
        case asrFailed(Error)
        case utteranceIdle
    }

    public var config: Config
    public let pipeline: AudioPipeline
    public let transcriber: Transcriber
    public let polisher: TextPolisher

    /// Supplies current hotword rules before emitting partial/draft text.
    public var hotwordsProvider: () -> String = { "" }
    /// Returns whether LLM polishing should run for an utterance of `afterHotwords`.
    public var shouldPolishProvider: (_ afterHotwords: String) -> Bool = { _ in false }
    /// Optional hook run right before polishing (e.g. ensure local LLM is loaded & check memory guard).
    /// Returning `false` skips LLM polishing cleanly and commits raw ASR.
    public var preparePolisherBeforeRun: () async -> Bool = { true }

    public var onPhaseEvent: ((PhaseEvent) -> Void)?
    public var onUtteranceUpdate: ((UtteranceUpdate) -> Void)?
    /// Optional hook allowing the host (e.g. macOS `TextInserter`) to settle queued clipboard/backspace
    /// edits before `.final` reads editor context or the next queued utterance begins inserting.
    public var waitForEditorIdle: (() async -> Void)?
    public var onASRCompleted: ((_ audioSeconds: Double, _ latencyMs: Int) -> Void)?
    public var onLog: ((String) -> Void)?

    public private(set) var pendingUtterances: Int = 0
    public private(set) var livePreviewText: String = ""

    private let transcribeQueue = DispatchQueue(label: "voice.input.shared.transcribe", qos: .userInitiated)
    private var streamingPrefix = StableStreamingPrefix()
    private var utteranceDeliveryChain: Task<Void, Never>?
    private var partialPreviewInFlight = false
    private var lastPartialRequestedAt: Date = .distantPast
    private var speechGeneration: Int = 0
    private var activeUtteranceId: String?
    private var sentPartialForActiveUtterance = false

    public init(
        pipeline: AudioPipeline,
        transcriber: Transcriber,
        polisher: TextPolisher,
        config: Config = Config()
    ) {
        self.pipeline = pipeline
        self.transcriber = transcriber
        self.polisher = polisher
        self.config = config
    }

    /// Resets active utterance and streaming state (e.g. when starting/stopping a session).
    public func resetStreamingState(clearPendingCount: Bool = false) {
        speechGeneration += 1
        activeUtteranceId = nil
        sentPartialForActiveUtterance = false
        streamingPrefix.reset()
        livePreviewText = ""
        if clearPendingCount {
            pendingUtterances = 0
        }
    }

    /// Feeds a VAD snapshot on MainActor, handling events and live streaming preview scheduling.
    public func handleAudioSnapshot(_ snapshot: AudioPipeline.Snapshot, now: Date = Date()) {
        for event in snapshot.events {
            handleVADEvent(event)
        }
        if snapshot.events.isEmpty, snapshot.inSpeech, config.enableLiveStreaming {
            maybeTriggerLivePreview(now: now)
        }
    }

    /// Flushes any in-progress speech segment when the user stops listening.
    public func flushActiveSpeech(completion: (() -> Void)? = nil) {
        speechGeneration += 1
        let flushedUtteranceId = activeUtteranceId ?? UUID().uuidString
        let hadPartial = sentPartialForActiveUtterance
        activeUtteranceId = nil
        sentPartialForActiveUtterance = false
        streamingPrefix.reset()
        livePreviewText = ""

        pipeline.flush { [weak self] event in
            Task { @MainActor in
                guard let self else { return }
                if case .speechEnd(let pcm) = event {
                    self.enqueueUtterance(pcm, utteranceId: flushedUtteranceId, hadPartial: hadPartial)
                } else {
                    if hadPartial {
                        self.emitCancelPartial(utteranceId: flushedUtteranceId)
                    }
                    if self.pendingUtterances == 0 {
                        self.onPhaseEvent?(.utteranceIdle)
                    }
                }
                completion?()
            }
        }
    }

    private func handleVADEvent(_ event: EnergyVAD.Event) {
        switch event {
        case .speechStart:
            speechGeneration += 1
            activeUtteranceId = UUID().uuidString
            sentPartialForActiveUtterance = false
            streamingPrefix.reset()
            livePreviewText = ""
            onPhaseEvent?(.speechStart)

        case .discardedShort:
            speechGeneration += 1
            if sentPartialForActiveUtterance, let id = activeUtteranceId {
                emitCancelPartial(utteranceId: id)
            }
            activeUtteranceId = nil
            sentPartialForActiveUtterance = false
            streamingPrefix.reset()
            livePreviewText = ""
            onPhaseEvent?(.discardedShort)

        case .speechEnd(let pcm):
            speechGeneration += 1
            let utteranceId = activeUtteranceId ?? UUID().uuidString
            let hadPartial = sentPartialForActiveUtterance
            activeUtteranceId = nil
            sentPartialForActiveUtterance = false
            streamingPrefix.reset()
            livePreviewText = ""
            enqueueUtterance(pcm, utteranceId: utteranceId, hadPartial: hadPartial)
        }
    }

    private func maybeTriggerLivePreview(now: Date) {
        guard !partialPreviewInFlight,
              pendingUtterances == 0,
              transcriber.loaded,
              let utteranceId = activeUtteranceId,
              now.timeIntervalSince(lastPartialRequestedAt) >= config.partialIntervalSeconds else {
            return
        }
        lastPartialRequestedAt = now
        partialPreviewInFlight = true
        let generation = speechGeneration
        let minSamples = config.minPartialSamples
        let maxSeconds = config.maxPartialSnapshotSeconds

        pipeline.currentUtteranceSnapshot(maxSeconds: maxSeconds) { [weak self] pcm in
            guard let self else { return }
            guard pcm.count >= minSamples else {
                Task { @MainActor in self.partialPreviewInFlight = false }
                return
            }
            let transcriber = self.transcriber
            self.transcribeQueue.async { [weak self] in
                let normalized = AudioGainNormalizer.normalizeForASR(pcm)
                let preview = (try? transcriber.transcribe(normalized)) ?? ""
                Task { @MainActor in
                    guard let self else { return }
                    self.partialPreviewInFlight = false
                    guard self.speechGeneration == generation,
                          self.activeUtteranceId == utteranceId else { return }
                    let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard TextCleanup.isUseful(trimmed) else { return }
                    let previewText = HotwordDictionary.apply(trimmed, rawRules: self.hotwordsProvider())
                    guard let stablePrefix = self.streamingPrefix.ingest(previewText) else { return }
                    self.livePreviewText = stablePrefix
                    self.sentPartialForActiveUtterance = true
                    self.onUtteranceUpdate?(UtteranceUpdate(
                        utteranceId: utteranceId,
                        stage: .partial,
                        rawASR: trimmed,
                        text: stablePrefix,
                        usedLLM: false
                    ))
                }
            }
        }
    }

    private func enqueueUtterance(_ pcm: [Float], utteranceId: String, hadPartial: Bool) {
        pendingUtterances += 1
        onPhaseEvent?(.transcribingStarted)
        let seconds = Double(pcm.count) / 16_000.0
        let asrStart = Date()
        let transcriber = self.transcriber

        transcribeQueue.async { [weak self] in
            let normalized = AudioGainNormalizer.normalizeForASR(pcm)
            let result: Result<String, Error>
            do {
                result = .success(try transcriber.transcribe(normalized))
            } catch {
                result = .failure(error)
            }
            let asrMs = Int(Date().timeIntervalSince(asrStart) * 1000)
            Task { @MainActor in
                self?.onASRCompleted?(seconds, asrMs)
                self?.finishUtterance(result, utteranceId: utteranceId, hadPartial: hadPartial, asrLatencyMs: asrMs)
            }
        }
    }

    private func finishUtterance(
        _ result: Result<String, Error>,
        utteranceId: String,
        hadPartial: Bool,
        asrLatencyMs: Int
    ) {
        let previous = utteranceDeliveryChain
        utteranceDeliveryChain = Task { @MainActor [weak self] in
            if let previous { await previous.value }
            guard let self else { return }
            defer {
                self.pendingUtterances = max(0, self.pendingUtterances - 1)
                if self.pendingUtterances == 0 {
                    self.onPhaseEvent?(.utteranceIdle)
                }
            }
            switch result {
            case .failure(let error):
                if hadPartial {
                    self.emitCancelPartial(utteranceId: utteranceId)
                }
                self.onPhaseEvent?(.asrFailed(error))
            case .success(let text):
                await self.deliverPipeline(
                    rawASR: text,
                    utteranceId: utteranceId,
                    hadPartial: hadPartial,
                    asrLatencyMs: asrLatencyMs
                )
            }
        }
    }

    private func deliverPipeline(
        rawASR: String,
        utteranceId: String,
        hadPartial: Bool,
        asrLatencyMs: Int
    ) async {
        guard TextCleanup.isUseful(rawASR) else {
            if hadPartial {
                emitCancelPartial(utteranceId: utteranceId)
            }
            return
        }
        let trimmedASR = rawASR.trimmingCharacters(in: .whitespacesAndNewlines)
        let afterHotwords = HotwordDictionary.apply(trimmedASR, rawRules: hotwordsProvider())
        let shouldPolish = shouldPolishProvider(afterHotwords)

        guard shouldPolish else {
            await waitForEditorIdle?()
            onUtteranceUpdate?(UtteranceUpdate(
                utteranceId: utteranceId,
                stage: .final,
                rawASR: trimmedASR,
                text: afterHotwords,
                usedLLM: false,
                asrLatencyMs: asrLatencyMs
            ))
            await waitForEditorIdle?()
            return
        }

        // Stage 1: Emit immediate `.draft` so text appears right after ASR without waiting for LLM.
        onUtteranceUpdate?(UtteranceUpdate(
            utteranceId: utteranceId,
            stage: .draft,
            rawASR: trimmedASR,
            text: afterHotwords,
            usedLLM: false,
            asrLatencyMs: asrLatencyMs
        ))
        onPhaseEvent?(.polishingStarted)

        let ready = await preparePolisherBeforeRun()
        guard ready else {
            await waitForEditorIdle?()
            onUtteranceUpdate?(UtteranceUpdate(
                utteranceId: utteranceId,
                stage: .final,
                rawASR: trimmedASR,
                text: afterHotwords,
                usedLLM: false,
                asrLatencyMs: asrLatencyMs
            ))
            await waitForEditorIdle?()
            return
        }

        // Stage 2: Polish asynchronously and emit `.final` with matching `utteranceId` for in-place upgrade.
        let t0 = Date()
        do {
            let outcome = try await polisher.polishWithGuardrails(trimmedASR)
            let dt = Int(Date().timeIntervalSince(t0) * 1000)
            await waitForEditorIdle?()
            onUtteranceUpdate?(UtteranceUpdate(
                utteranceId: utteranceId,
                stage: .final,
                rawASR: trimmedASR,
                text: outcome.text,
                usedLLM: outcome.usedLLM,
                rawModelOutput: outcome.rawModelOutput,
                guardrailRejection: outcome.guardrailRejection,
                asrLatencyMs: asrLatencyMs,
                polishLatencyMs: dt
            ))
            await waitForEditorIdle?()
        } catch {
            let dt = Int(Date().timeIntervalSince(t0) * 1000)
            onLog?("润色异常，保留原文：\(error.localizedDescription)")
            await waitForEditorIdle?()
            onUtteranceUpdate?(UtteranceUpdate(
                utteranceId: utteranceId,
                stage: .final,
                rawASR: trimmedASR,
                text: afterHotwords,
                usedLLM: false,
                asrLatencyMs: asrLatencyMs,
                polishLatencyMs: dt,
                polishError: error.localizedDescription
            ))
            await waitForEditorIdle?()
        }
    }

    private func emitCancelPartial(utteranceId: String) {
        onUtteranceUpdate?(UtteranceUpdate(
            utteranceId: utteranceId,
            stage: .final,
            rawASR: "",
            text: "",
            usedLLM: false
        ))
    }
}
