import Foundation
import LocalLLMKit
import SwiftUI
import UIKit
import VoiceInputShared

struct VoiceHistoryItem: Identifiable, Codable, Equatable {
    var id: String
    var rawASR: String
    var finalText: String
    var usedLLM: Bool
    var createdAt: Date

    init(rawASR: String, finalText: String, usedLLM: Bool, createdAt: Date = Date()) {
        self.id = UUID().uuidString
        self.rawASR = rawASR
        self.finalText = finalText
        self.usedLLM = usedLLM
        self.createdAt = createdAt
    }
}

@MainActor
final class IOSVoiceController: ObservableObject {
    private enum DefaultsKey {
        static let polishEnabled = "ios.polishEnabled"
        static let hotwordsText = "ios.hotwordsText"
        static let history = "ios.voiceHistory"
    }

    @Published private(set) var state: VoiceSessionState = .inactive
    @Published private(set) var sessionActive = false
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var statusText: String = VoiceSessionState.inactive.shortLabel
    @Published private(set) var errorMessage: String?
    @Published var polishEnabled: Bool {
        didSet { persistPreferences(); syncPolisherConfig() }
    }
    @Published var hotwordsText: String {
        didSet { persistPreferences(); syncPolisherConfig() }
    }
    @Published private(set) var trialRawText = ""
    @Published private(set) var trialFinalText = ""
    @Published private(set) var history: [VoiceHistoryItem] = []
    @Published private(set) var modelsReady = false

    let modelManager = IOSModelManager()

    private let transcriber = Transcriber()
    private let llamaEngine = LlamaEngine()
    private var polisher: TextPolisher
    private let pipeline = AudioPipeline()
    private let audioCapture = IOSAudioCapture()
    private let ipcStore = VoiceIPCStore.shared
    private let darwinBridge = DarwinNotificationBridge()
    private let liveActivity = LiveActivityCoordinator()

    private let transcribeQueue = DispatchQueue(label: "voice.input.ios.transcribe", qos: .userInitiated)
    private var isListening = false
    private var trialDictationActive = false
    private var pendingUtterances = 0
    private var utteranceDeliveryChain: Task<Void, Never>?
    private var modelsLoaded = false

    init() {
        let defaults = VoiceInputAppGroup.sharedDefaults
        let initialPolishEnabled = defaults.object(forKey: DefaultsKey.polishEnabled) as? Bool ?? true
        let initialHotwords = defaults.string(forKey: DefaultsKey.hotwordsText) ?? ""
        polishEnabled = initialPolishEnabled
        hotwordsText = initialHotwords
        if let data = defaults.data(forKey: DefaultsKey.history),
           let decoded = try? JSONDecoder().decode([VoiceHistoryItem].self, from: data) {
            history = Array(decoded.prefix(40))
        }

        var config = PolisherConfig()
        config.enabled = initialPolishEnabled
        config.mode = .local
        config.hotwordsText = initialHotwords
        config.autoPolishDictation = true
        config.localPromptStyle = .auto
        polisher = TextPolisher(config: config, localBackend: llamaEngine)

        audioCapture.onIdleTimeout = { [weak self] in
            Task { @MainActor in
                self?.handleIdleTimeout()
            }
        }

        darwinBridge.observe(VoiceDarwinNotification.command) { [weak self] in
            Task { @MainActor in
                self?.consumeIPCCommand()
            }
        }

        syncPolisherConfig()
        publishStatus(forceLiveActivity: true)
    }

    deinit {
        darwinBridge.stopAll()
    }

    func onAppear() {
        modelManager.refreshAllStatuses()
        modelsReady = modelManager.asrStatus.isReady
    }

    func handleScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            publishStatus()
        }
    }

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == VoiceInputAppGroup.urlScheme else { return }
        switch url.host?.lowercased() {
        case "activate":
            let listen = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?
                .contains(where: {
                    ($0.name == "listen" || $0.name == "autostart")
                        && ($0.value == "1" || $0.value?.lowercased() == "true")
                }) ?? false
            Task { await activateSession(beginListening: listen) }
        case "stop":
            stopSession()
        default:
            break
        }
    }

    // MARK: - Session controls

    func toggleSession() {
        if sessionActive {
            stopSession()
        } else {
            Task { await activateSession(beginListening: false) }
        }
    }

    func activateSession(beginListening: Bool) async {
        errorMessage = nil
        setState(.preparing, status: VoiceSessionState.preparing.shortLabel)
        audioCapture.noteExternalActivity()

        guard await IOSAudioCapture.requestMicrophoneAccess() else {
            errorMessage = "需要麦克风权限才能使用离线语音输入。"
            setState(.error, status: VoiceSessionState.error.shortLabel)
            return
        }

        modelManager.refreshAllStatuses()
        guard modelManager.asrStatus.isReady, let asrURL = modelManager.asrStatus.fileURL else {
            errorMessage = "请先下载 SenseVoice 识别模型。"
            setState(.error, status: VoiceSessionState.error.shortLabel)
            return
        }

        do {
            if !transcriber.loaded {
                try transcriber.load(modelURL: asrURL)
            }
            if polishEnabled, modelManager.llmStatus.isReady {
                try await llamaEngine.ensureLoaded(modelPath: modelManager.llmModelURL.path)
            }
            modelsLoaded = true
            modelsReady = true

            try audioCapture.start { [weak self] samples in
                Task { @MainActor in
                    self?.handlePCM(samples)
                }
            }
            sessionActive = true
            liveActivity.startIfNeeded(polishEnabled: polishEnabled)

            if beginListening || trialDictationActive {
                beginListeningMode()
            } else {
                isListening = false
                setState(.ready, status: VoiceSessionState.ready.shortLabel)
            }
            publishStatus(forceLiveActivity: true)
        } catch {
            errorMessage = error.localizedDescription
            setState(.error, status: VoiceSessionState.error.shortLabel)
            sessionActive = false
        }
    }

    func stopSession() {
        isListening = false
        trialDictationActive = false
        pendingUtterances = 0
        pipeline.reset()
        audioCapture.deactivateSession()
        liveActivity.endImmediately()
        sessionActive = false
        modelsLoaded = transcriber.loaded
        setState(.inactive, status: VoiceSessionState.inactive.shortLabel)
        publishStatus(forceLiveActivity: true)
    }

    func startTrialDictation() {
        trialDictationActive = true
        trialRawText = ""
        trialFinalText = ""
        if sessionActive {
            beginListeningMode()
        } else {
            Task { await activateSession(beginListening: true) }
        }
    }

    func stopTrialDictation() {
        trialDictationActive = false
        stopDictation()
    }

    // MARK: - IPC

    private func consumeIPCCommand() {
        guard let command = ipcStore.consumePendingCommand() else { return }
        audioCapture.noteExternalActivity()
        switch command.action {
        case .startDictation:
            if !sessionActive {
                Task { await activateSession(beginListening: true) }
            } else {
                beginListeningMode()
            }
        case .stopDictation:
            stopDictation()
        case .stopSession:
            stopSession()
        case .setPolishEnabled:
            if let value = command.boolValue {
                polishEnabled = value
                publishStatus()
            }
        }
    }

    private func beginListeningMode() {
        guard sessionActive else { return }
        isListening = true
        pipeline.reset()
        audioCapture.noteExternalActivity()
        setState(.listening, status: VoiceSessionState.listening.shortLabel)
        publishStatus(forceLiveActivity: true)
    }

    private func stopDictation() {
        guard sessionActive else { return }
        audioCapture.noteExternalActivity()
        isListening = false
        pipeline.flush { [weak self] event in
            Task { @MainActor in
                guard let self else { return }
                if case .speechEnd(let pcm) = event {
                    self.enqueueUtterance(pcm)
                } else if self.pendingUtterances == 0 {
                    self.restorePhaseAfterUtterance()
                }
            }
        }
    }

    private func handleIdleTimeout() {
        guard sessionActive else { return }
        stopSession()
    }

    // MARK: - Audio / VAD

    private func handlePCM(_ samples: [Float]) {
        guard sessionActive else { return }
        guard isListening || trialDictationActive else { return }

        pipeline.process(samples) { [weak self] snapshot in
            Task { @MainActor in
                self?.applyAudioSnapshot(snapshot)
            }
        }
    }

    private func applyAudioSnapshot(_ snapshot: AudioPipeline.Snapshot) {
        audioLevel = snapshot.rms
        audioCapture.noteAudioActivity(rms: snapshot.rms, inSpeech: snapshot.inSpeech)
        publishStatus()

        for event in snapshot.events {
            handleVADEvent(event)
        }
        let voiceActive = snapshot.inSpeech || snapshot.voiceLikely
        if snapshot.events.isEmpty, voiceActive, state == .listening || state == .transcribing {
            setState(.capturing, status: VoiceSessionState.capturing.shortLabel)
        }
    }

    private func handleVADEvent(_ event: EnergyVAD.Event) {
        switch event {
        case .speechStart:
            setState(.capturing, status: VoiceSessionState.capturing.shortLabel)
        case .discardedShort:
            break
        case .speechEnd(let pcm):
            enqueueUtterance(pcm)
        }
    }

    private func enqueueUtterance(_ pcm: [Float]) {
        pendingUtterances += 1
        setState(.transcribing, status: VoiceSessionState.transcribing.shortLabel)
        publishStatus(forceLiveActivity: true)

        transcribeQueue.async { [weak self] in
            let result: Result<String, Error>
            do {
                result = .success(try self?.transcriber.transcribe(pcm) ?? "")
            } catch {
                result = .failure(error)
            }
            Task { @MainActor in
                self?.finishUtterance(result)
            }
        }
    }

    private func finishUtterance(_ result: Result<String, Error>) {
        let previous = utteranceDeliveryChain
        utteranceDeliveryChain = Task { @MainActor [weak self] in
            if let previous { await previous.value }
            guard let self else { return }
            defer {
                self.pendingUtterances = max(0, self.pendingUtterances - 1)
                self.restorePhaseAfterUtterance()
            }
            switch result {
            case .failure(let error):
                self.errorMessage = error.localizedDescription
                self.setState(.error, status: "识别失败")
            case .success(let text):
                await self.deliverPipeline(for: text)
            }
        }
    }

    private func deliverPipeline(for rawASR: String) async {
        guard TextCleanup.isUseful(rawASR) else { return }
        syncPolisherConfig()
        let trimmedASR = rawASR.trimmingCharacters(in: .whitespacesAndNewlines)
        let afterHotwords = HotwordDictionary.apply(trimmedASR, rawRules: hotwordsText)

        let shouldPolish = polishEnabled
            && polisher.config.isConfigured
            && modelManager.llmStatus.isReady
            && afterHotwords.count >= TextPolisher.autoPolishMinChars

        if shouldPolish {
            setState(.polishing, status: VoiceSessionState.polishing.shortLabel)
            publishStatus(forceLiveActivity: true)
            if !llamaEngine.status.isLoaded {
                do {
                    try await llamaEngine.ensureLoaded(modelPath: modelManager.llmModelURL.path)
                } catch {
                    commitResult(rawASR: trimmedASR, finalText: afterHotwords, usedLLM: false)
                    return
                }
            }
            syncPolisherConfig()
            do {
                let outcome = try await polisher.polishWithGuardrails(trimmedASR)
                commitResult(rawASR: trimmedASR, finalText: outcome.text, usedLLM: outcome.usedLLM)
            } catch {
                commitResult(rawASR: trimmedASR, finalText: afterHotwords, usedLLM: false)
            }
        } else {
            commitResult(rawASR: trimmedASR, finalText: afterHotwords, usedLLM: false)
        }
    }

    private func commitResult(rawASR: String, finalText: String, usedLLM: Bool) {
        let ipcResult = VoiceIPCResult(rawASR: rawASR, finalText: finalText, usedLLM: usedLLM)
        ipcStore.writeResult(ipcResult, notify: true)

        trialRawText = rawASR
        trialFinalText = finalText
        appendHistory(rawASR: rawASR, finalText: finalText, usedLLM: usedLLM)
        publishStatus(forceLiveActivity: true)
    }

    private func restorePhaseAfterUtterance() {
        guard sessionActive else {
            setState(.inactive, status: VoiceSessionState.inactive.shortLabel)
            return
        }
        if isListening || trialDictationActive {
            setState(.listening, status: VoiceSessionState.listening.shortLabel)
        } else {
            setState(.ready, status: VoiceSessionState.ready.shortLabel)
        }
        publishStatus()
    }

    // MARK: - Status / persistence

    private func setState(_ newState: VoiceSessionState, status: String? = nil) {
        state = newState
        statusText = status ?? newState.shortLabel
    }

    private func publishStatus(forceLiveActivity: Bool = false) {
        modelsReady = modelManager.asrStatus.isReady && transcriber.loaded
        let snapshot = VoiceIPCStatusSnapshot(
            sessionActive: sessionActive,
            state: state,
            audioLevel: audioLevel,
            statusText: statusText,
            polishEnabled: polishEnabled,
            modelsReady: modelsReady,
            errorMessage: errorMessage,
            updatedAt: Date()
        )
        ipcStore.writeStatus(snapshot, notify: true)
        liveActivity.update(
            state: state,
            statusText: statusText,
            audioLevel: audioLevel,
            polishEnabled: polishEnabled,
            force: forceLiveActivity
        )
    }

    private func syncPolisherConfig() {
        var config = polisher.config
        config.enabled = polishEnabled
        config.mode = .local
        config.hotwordsText = hotwordsText
        config.autoPolishDictation = true
        config.localModelPath = modelManager.llmModelURL.path
        polisher.config = config
    }

    private func persistPreferences() {
        let defaults = VoiceInputAppGroup.sharedDefaults
        defaults.set(polishEnabled, forKey: DefaultsKey.polishEnabled)
        defaults.set(hotwordsText, forKey: DefaultsKey.hotwordsText)
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: DefaultsKey.history)
        }
    }

    private func appendHistory(rawASR: String, finalText: String, usedLLM: Bool) {
        history.insert(VoiceHistoryItem(rawASR: rawASR, finalText: finalText, usedLLM: usedLLM), at: 0)
        if history.count > 40 { history = Array(history.prefix(40)) }
        persistPreferences()
    }

    func clearHistory() {
        history = []
        persistPreferences()
    }

    func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }
}
