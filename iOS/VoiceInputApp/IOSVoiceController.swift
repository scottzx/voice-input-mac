import Darwin
import Foundation
import LocalLLMKit
import os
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

enum VADPausePreset: String, CaseIterable, Identifiable {
    case snappy
    case balanced
    case relaxed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .snappy: return "干脆 (0.45s)"
        case .balanced: return "均衡 (0.56s)"
        case .relaxed: return "长句 (0.72s)"
        }
    }

    var hangoverMs: Int {
        switch self {
        case .snappy: return 450
        case .balanced: return 560
        case .relaxed: return 720
        }
    }

    func makeVADConfig() -> EnergyVAD.Config {
        EnergyVAD.Config(
            preRollMs: 280,
            minSpeechMs: 160,
            hangoverMs: hangoverMs,
            maxUtteranceMs: 16_000,
            minUtteranceMs: 280,
            rearmMs: 900,
            startMultiplier: 3.3,
            endMultiplier: 2.1,
            absStart: 0.012,
            absEnd: 0.0065
        )
    }
}

enum VADSensitivityPreset: String, CaseIterable, Identifiable {
    case whisper
    case balanced
    case noisy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .whisper: return "气口轻声（推荐）"
        case .balanced: return "标准"
        case .noisy: return "嘈杂防误触"
        }
    }

    var sensitivityValue: Float {
        switch self {
        case .whisper: return 0.82
        case .balanced: return 0.58
        case .noisy: return 0.35
        }
    }
}

enum BackgroundIdleTimeout: Int, CaseIterable, Identifiable {
    case threeMinutes = 180
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1800

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .threeMinutes: return "3 分钟"
        case .fiveMinutes: return "5 分钟（推荐）"
        case .fifteenMinutes: return "15 分钟"
        case .thirtyMinutes: return "30 分钟"
        }
    }

    var shortLabel: String {
        "\(rawValue / 60) 分钟"
    }

    var seconds: TimeInterval {
        TimeInterval(rawValue)
    }
}

@MainActor
final class IOSVoiceController: ObservableObject {
    private enum DefaultsKey {
        static let polishEnabled = "ios.polishEnabled"
        static let hotwordsText = "ios.hotwordsText"
        static let builtInHotwordCategories = "ios.builtInHotwordCategories"
        static let history = "ios.voiceHistory"
        static let vadPreset = "ios.vadPreset"
        static let vadSensitivity = "ios.vadSensitivity"
        static let idleTimeout = "ios.backgroundIdleTimeout"
    }

    @Published private(set) var state: VoiceSessionState = .inactive
    @Published private(set) var sessionActive = false
    @Published private(set) var isActivelyListening = false
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var statusText: String = VoiceSessionState.inactive.shortLabel
    @Published private(set) var errorMessage: String?
    @Published var polishEnabled: Bool {
        didSet { persistPreferences(); syncPolisherConfig() }
    }
    @Published var hotwordsText: String {
        didSet { persistPreferences(); syncPolisherConfig() }
    }
    @Published var enabledBuiltInHotwordCategories: [HotwordPresetCategory] {
        didSet { persistPreferences(); syncPolisherConfig() }
    }
    @Published var vadPreset: VADPausePreset {
        didSet {
            VoiceInputAppGroup.sharedDefaults.set(vadPreset.rawValue, forKey: DefaultsKey.vadPreset)
            pipeline.updateConfig(vadPreset.makeVADConfig())
            pipeline.setSensitivity(vadSensitivity.sensitivityValue)
        }
    }
    @Published var vadSensitivity: VADSensitivityPreset {
        didSet {
            VoiceInputAppGroup.sharedDefaults.set(vadSensitivity.rawValue, forKey: DefaultsKey.vadSensitivity)
            pipeline.setSensitivity(vadSensitivity.sensitivityValue)
        }
    }
    var vadBackendName: String {
        pipeline.vadBackendName
    }
    @Published var backgroundIdleTimeout: BackgroundIdleTimeout {
        didSet {
            VoiceInputAppGroup.sharedDefaults.set(backgroundIdleTimeout.rawValue, forKey: DefaultsKey.idleTimeout)
            audioCapture.idleTimeout = backgroundIdleTimeout.seconds
            if sessionActive {
                audioCapture.noteExternalActivity()
            }
        }
    }
    @Published private(set) var trialRawText = ""
    @Published private(set) var trialFinalText = ""
    @Published private(set) var livePreviewText: String = ""
    @Published private(set) var history: [VoiceHistoryItem] = []
    @Published private(set) var modelsReady = false
    @Published private(set) var activeMicRoute: String = "未启动"
    @Published private(set) var memoryFootprintMB: Int = 0
    @Published private(set) var availableMemoryMB: Int = 0
    @Published private(set) var llmLoaded: Bool = false
    @Published private(set) var runtimeLogs: [String] = []
    @Published private(set) var wokenFromKeyboard: Bool = false

    let modelManager = IOSModelManager()

    private let transcriber = Transcriber()
    private let llamaEngine = LlamaEngine()
    private var polisher: TextPolisher
    private let pipeline = AudioPipeline()
    private let dictationEngine: DictationSessionEngine
    private let audioCapture = IOSAudioCapture()
    private let ipcStore = VoiceIPCStore.shared
    private let darwinBridge = DarwinNotificationBridge()
    private let liveActivity = LiveActivityCoordinator()
    private let logger = Logger(subsystem: "work.1agents.VoiceInput", category: "VoiceController")

    private let modelLoadQueue = DispatchQueue(label: "voice.input.ios.modelload", qos: .userInitiated)
    private let captureArmed = LockedFlag()
    private var isListening = false
    private var trialDictationActive = false
    private var isActivating = false
    private var isAppInForeground = true
    private var lastSpeechActivityAt: Date = .distantPast
    private var llmPreloadTask: Task<Void, Never>?
    private var heartbeatTimer: Timer?
    private var lastIPCPublishAt: Date = .distantPast
    private var lastLevelUIUpdateAt: Date = .distantPast
    private var lastPublishedState: VoiceSessionState = .inactive
    private var lastPublishedPreview: String = ""

    private static let minAvailableMBForLLM = 350
    private static let autoPauseListeningSilence: TimeInterval = 8.0

    init() {
        let defaults = VoiceInputAppGroup.sharedDefaults
        let initialPolishEnabled = defaults.object(forKey: DefaultsKey.polishEnabled) as? Bool ?? true
        let initialHotwords = defaults.string(forKey: DefaultsKey.hotwordsText) ?? ""
        let initialCategories: [HotwordPresetCategory]
        if let rawList = defaults.stringArray(forKey: DefaultsKey.builtInHotwordCategories) {
            initialCategories = rawList.compactMap(HotwordPresetCategory.init(rawValue:))
        } else {
            initialCategories = HotwordPresetCategory.allCases
        }
        let initialPreset = defaults.string(forKey: DefaultsKey.vadPreset)
            .flatMap(VADPausePreset.init(rawValue:)) ?? .balanced
        let initialSensitivity = defaults.string(forKey: DefaultsKey.vadSensitivity)
            .flatMap(VADSensitivityPreset.init(rawValue:)) ?? .whisper
        let storedIdleRaw = defaults.integer(forKey: DefaultsKey.idleTimeout)
        let initialIdleTimeout = BackgroundIdleTimeout(rawValue: storedIdleRaw) ?? .fiveMinutes
        polishEnabled = initialPolishEnabled
        hotwordsText = initialHotwords
        enabledBuiltInHotwordCategories = initialCategories
        vadPreset = initialPreset
        vadSensitivity = initialSensitivity
        backgroundIdleTimeout = initialIdleTimeout
        audioCapture.idleTimeout = initialIdleTimeout.seconds
        if let data = defaults.data(forKey: DefaultsKey.history),
           let decoded = try? JSONDecoder().decode([VoiceHistoryItem].self, from: data) {
            history = Array(decoded.prefix(40))
        }

        var config = PolisherConfig()
        config.enabled = initialPolishEnabled
        config.mode = .local
        config.hotwordsText = initialHotwords
        config.enabledBuiltInHotwordCategories = initialCategories
        config.autoPolishDictation = true
        config.localPromptStyle = .auto
        let initialPolisher = TextPolisher(config: config, localBackend: llamaEngine)
        polisher = initialPolisher
        dictationEngine = DictationSessionEngine(
            pipeline: pipeline,
            transcriber: transcriber,
            polisher: initialPolisher
        )

        // Neural Silero VAD v6 + balanced pause timing so soft/whisper speech triggers immediately
        // while natural breaths stay inside complete sentences.
        pipeline.updateConfig(initialPreset.makeVADConfig())
        pipeline.setSensitivity(initialSensitivity.sensitivityValue)

        wireDictationEngine()

        audioCapture.onIdleTimeout = { [weak self] in
            Task { @MainActor in
                self?.handleIdleTimeout()
            }
        }
        audioCapture.onRouteUpdated = { [weak self] desc, rate in
            Task { @MainActor in
                self?.activeMicRoute = "\(desc) · \(Int(rate))Hz"
            }
        }
        audioCapture.onLog = { [weak self] message in
            Task { @MainActor in
                self?.log(message)
            }
        }

        darwinBridge.observe(VoiceDarwinNotification.command) { [weak self] in
            Task { @MainActor in
                self?.consumeIPCCommand()
            }
        }

        syncPolisherConfig()
        refreshMemoryStats()
        publishStatus(force: true)
    }

    deinit {
        heartbeatTimer?.invalidate()
        darwinBridge.stopAll()
    }

    func onAppear() {
        modelManager.refreshAllStatuses()
        modelsReady = modelManager.asrStatus.isReady
        refreshMemoryStats()
        consumePendingWakeIfNeeded()
    }

    func handleScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            isAppInForeground = true
            modelManager.refreshAllStatuses()
            modelsReady = modelManager.asrStatus.isReady
            refreshMemoryStats()
            publishStatus(force: true)
            consumePendingWakeIfNeeded()
        } else if phase == .background {
            isAppInForeground = false
            wokenFromKeyboard = false
            // Backgrounded without an active dictation: release the microphone so iOS drops
            // the orange recording indicator instead of holding it in the background.
            if !isListening && !trialDictationActive {
                releaseMicrophone(reason: "App 退到后台")
            }
        }
    }

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == VoiceInputAppGroup.urlScheme else { return }
        switch url.host?.lowercased() {
        case "activate":
            _ = ipcStore.consumePendingWakeRequest()
            let listen = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?
                .contains(where: {
                    ($0.name == "listen" || $0.name == "autostart")
                        && ($0.value == "1" || $0.value?.lowercased() == "true")
                }) ?? false
            log("收到键盘唤醒跳转：activate(listen=\(listen))")
            wokenFromKeyboard = true
            Task { await activateSession(beginListening: listen) }
        case "stop":
            log("收到 URL 指令：stop")
            wokenFromKeyboard = false
            stopSession()
        default:
            break
        }
    }

    private func consumePendingWakeIfNeeded() {
        guard !sessionActive, !isActivating, ipcStore.consumePendingWakeRequest() else { return }
        log("检测到键盘唤醒标记，自动开启后台语音")
        wokenFromKeyboard = true
        Task { await activateSession(beginListening: true) }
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
        guard !isActivating else { return }
        isActivating = true
        defer { isActivating = false }

        errorMessage = nil
        setState(.preparing, status: VoiceSessionState.preparing.shortLabel)
        publishStatus(force: true)
        audioCapture.noteExternalActivity()

        guard await IOSAudioCapture.requestMicrophoneAccess() else {
            errorMessage = "需要麦克风权限才能使用离线语音输入。"
            log("麦克风权限未授权")
            setState(.error, status: "需要麦克风权限")
            publishStatus(force: true)
            return
        }

        modelManager.refreshAllStatuses()
        guard modelManager.asrStatus.isReady, let asrURL = modelManager.asrStatus.fileURL else {
            errorMessage = "请先下载 SenseVoice 识别模型。"
            log("启动中止：SenseVoice 模型未就绪")
            setState(.error, status: "请先下载识别模型")
            publishStatus(force: true)
            return
        }

        do {
            // Load SenseVoice OFF MainActor so the iOS UI stays responsive while Metal shaders compile.
            if !transcriber.loaded {
                let t0 = Date()
                log("后台加载 SenseVoice 模型…")
                try await loadTranscriberOffMainActor(modelURL: asrURL)
                let dt = Int(Date().timeIntervalSince(t0) * 1000)
                refreshMemoryStats()
                log("SenseVoice 加载完成（\(dt)ms，后端 \(transcriber.backendName)，内存 \(memoryFootprintMB)MB / 剩 \(availableMemoryMB)MB）")
            }
            modelsReady = true

            // Start microphone capture immediately so user can speak without waiting for Qwen3 preload.
            try await audioCapture.start { [weak self] samples in
                self?.handlePCMOffMainActor(samples)
            }
            activeMicRoute = "\(audioCapture.activeInputDescription) · \(Int(audioCapture.activeSampleRate))Hz"
            sessionActive = true
            lastSpeechActivityAt = Date()
            startHeartbeat()
            liveActivity.startIfNeeded(polishEnabled: polishEnabled)

            if beginListening || trialDictationActive {
                await beginListeningMode()
            } else {
                setListeningFlags(listening: false, trial: false)
                setState(.ready, status: VoiceSessionState.ready.shortLabel)
            }
            refreshMemoryStats()
            publishStatus(force: true)

            // Preload Qwen3-0.6B asynchronously in background (guarding against low memory).
            if polishEnabled, modelManager.llmStatus.isReady, !llamaEngine.status.isLoaded {
                scheduleBackgroundLLMPreload()
            }
        } catch {
            errorMessage = error.localizedDescription
            log("启动失败：\(error.localizedDescription)")
            setListeningFlags(listening: false, trial: false)
            setState(.error, status: VoiceSessionState.error.shortLabel)
            sessionActive = false
            publishStatus(force: true)
        }
    }

    func stopSession() {
        stopHeartbeat()
        llmPreloadTask?.cancel()
        llmPreloadTask = nil
        dictationEngine.resetStreamingState(clearPendingCount: true)
        livePreviewText = ""
        setListeningFlags(listening: false, trial: false)
        audioLevel = 0
        pipeline.reset()
        audioCapture.deactivateSession()
        activeMicRoute = "已停止"
        // The session is over, so the resident models must go too — SenseVoice and Qwen3 keep
        // hundreds of MB alive otherwise.
        transcriber.unload()
        Task { await llamaEngine.unload() }
        llmLoaded = false
        liveActivity.endImmediately()
        sessionActive = false
        wokenFromKeyboard = false
        setState(.inactive, status: VoiceSessionState.inactive.shortLabel)
        refreshMemoryStats()
        log("语音会话已停止（内存 \(memoryFootprintMB)MB / 剩 \(availableMemoryMB)MB）")
        publishStatus(force: true)
    }

    private func startHeartbeat() {
        stopHeartbeat()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sessionActive else { return }
                self.publishStatus(force: true)
            }
        }
    }

    private func stopHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    func toggleTrialDictation() {
        if isActivelyListening {
            stopTrialDictation()
        } else {
            startTrialDictation()
        }
    }

    func startTrialDictation() {
        trialRawText = ""
        trialFinalText = ""
        if sessionActive {
            setListeningFlags(listening: true, trial: true)
            Task { await beginListeningMode() }
        } else {
            setListeningFlags(listening: false, trial: true)
            Task { await activateSession(beginListening: true) }
        }
    }

    func stopTrialDictation() {
        trialDictationActive = false
        stopDictation()
    }

    // MARK: - Background model loaders

    private func loadTranscriberOffMainActor(modelURL: URL) async throws {
        let transcriber = self.transcriber
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            modelLoadQueue.async {
                do {
                    try transcriber.load(modelURL: modelURL)
                    cont.resume(returning: ())
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func scheduleBackgroundLLMPreload() {
        guard llmPreloadTask == nil else { return }
        let modelPath = modelManager.llmModelURL.path
        llmPreloadTask = Task { @MainActor [weak self] in
            defer { self?.llmPreloadTask = nil }
            guard let self else { return }
            self.refreshMemoryStats()
            guard self.availableMemoryMB >= Self.minAvailableMBForLLM else {
                self.log("跳过预加载 Qwen3：剩余可用内存仅 \(self.availableMemoryMB)MB（低于 \(Self.minAvailableMBForLLM)MB 安全阈值）")
                return
            }
            let t0 = Date()
            self.log("后台预加载 Qwen3-0.6B 润色模型…")
            do {
                try await self.llamaEngine.ensureLoaded(modelPath: modelPath)
                let dt = Int(Date().timeIntervalSince(t0) * 1000)
                self.llmLoaded = self.llamaEngine.status.isLoaded
                self.refreshMemoryStats()
                self.log("Qwen3 加载完成（\(dt)ms，双模型常驻内存 \(self.memoryFootprintMB)MB / 剩 \(self.availableMemoryMB)MB）")
            } catch {
                self.llmLoaded = self.llamaEngine.status.isLoaded
                self.log("Qwen3 预加载失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - IPC

    private func consumeIPCCommand() {
        guard let command = ipcStore.consumePendingCommand() else { return }
        switch command.action {
        case .startDictation:
            audioCapture.noteExternalActivity()
            if !sessionActive {
                Task { await activateSession(beginListening: true) }
            } else {
                Task { await beginListeningMode() }
            }
        case .stopDictation:
            audioCapture.noteExternalActivity()
            stopDictation(reason: "用户手动或发送后停止听写")
        case .stopSession:
            stopSession()
        case .setPolishEnabled:
            audioCapture.noteExternalActivity()
            if let value = command.boolValue {
                polishEnabled = value
                publishStatus(force: true)
            }
        case .keyboardAppeared:
            guard sessionActive else { return }
            audioCapture.noteExternalActivity()
            publishStatus(force: true)
        case .keyboardDismissed:
            guard sessionActive,
                  !isAppInForeground,
                  !trialDictationActive else {
                return
            }
            // The keyboard is gone: stop transcribing and release the microphone right away
            // instead of keeping the audio session hot in the background.
            if isListening {
                stopDictation(reason: "键盘收起自动停听并释放麦克风")
            } else {
                releaseMicrophone(reason: "键盘收起")
            }
        }
    }

    private func wireDictationEngine() {
        dictationEngine.hotwordsProvider = { [weak self] in
            self?.effectiveHotwordsText ?? ""
        }
        dictationEngine.shouldPolishProvider = { [weak self] afterHotwords in
            guard let self else { return false }
            self.syncPolisherConfig()
            return self.polishEnabled
                && self.polisher.config.isConfigured
                && self.modelManager.llmStatus.isReady
                && afterHotwords.count >= TextPolisher.autoPolishMinChars
        }
        dictationEngine.preparePolisherBeforeRun = { [weak self] in
            guard let self else { return false }
            if !self.llamaEngine.status.isLoaded {
                self.refreshMemoryStats()
                guard self.availableMemoryMB >= Self.minAvailableMBForLLM else {
                    self.log("内存偏紧（剩 \(self.availableMemoryMB)MB），本次跳过润色保留原文")
                    return false
                }
                do {
                    try await self.llamaEngine.ensureLoaded(modelPath: self.modelManager.llmModelURL.path)
                    self.llmLoaded = self.llamaEngine.status.isLoaded
                } catch {
                    self.log("Qwen3 加载失败，保留原文：\(error.localizedDescription)")
                    return false
                }
            }
            self.syncPolisherConfig()
            return true
        }
        dictationEngine.onASRCompleted = { [weak self] seconds, asrMs in
            self?.log(String(format: "ASR 完成（%.1fs 音频，耗时 %dms）", seconds, asrMs))
        }
        dictationEngine.onLog = { [weak self] msg in
            self?.log(msg)
        }
        dictationEngine.onPhaseEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .speechStart:
                self.livePreviewText = ""
                self.setState(.capturing, status: VoiceSessionState.capturing.shortLabel)
                self.publishStatus(force: true)
            case .discardedShort:
                self.livePreviewText = ""
                if self.dictationEngine.pendingUtterances == 0 {
                    self.setState(.listening, status: VoiceSessionState.listening.shortLabel)
                    self.publishStatus(force: true)
                }
            case .transcribingStarted:
                self.livePreviewText = ""
                self.setState(.transcribing, status: VoiceSessionState.transcribing.shortLabel)
                self.publishStatus(force: true)
            case .polishingStarted:
                self.setState(.polishing, status: VoiceSessionState.polishing.shortLabel)
                self.publishStatus(force: true)
            case .asrFailed(let error):
                self.errorMessage = error.localizedDescription
                self.log("ASR 识别失败：\(error.localizedDescription)")
                self.setState(.error, status: "识别失败")
                self.publishStatus(force: true)
            case .utteranceIdle:
                self.restorePhaseAfterUtterance()
            }
        }
        dictationEngine.onUtteranceUpdate = { [weak self] update in
            self?.handleSharedUtteranceUpdate(update)
        }
    }

    private func handleSharedUtteranceUpdate(_ update: UtteranceUpdate) {
        let ipcStage: VoiceIPCResult.Stage
        switch update.stage {
        case .partial: ipcStage = .partial
        case .draft: ipcStage = .draft
        case .final: ipcStage = .final
        }

        if !trialDictationActive {
            let ipcResult = VoiceIPCResult(
                utteranceId: update.utteranceId,
                stage: ipcStage,
                rawASR: update.rawASR,
                finalText: update.text,
                usedLLM: update.usedLLM
            )
            ipcStore.writeResult(ipcResult, notify: true)
        }

        switch update.stage {
        case .partial:
            livePreviewText = update.text
            if trialDictationActive {
                trialRawText = update.text
            }
        case .draft:
            trialRawText = update.rawASR
            trialFinalText = update.text
        case .final:
            lastSpeechActivityAt = Date()
            if let dt = update.polishLatencyMs {
                refreshMemoryStats()
                log("Qwen3 润色完成（\(dt)ms，usedLLM=\(update.usedLLM)，内存 \(memoryFootprintMB)MB）")
            }
            if !update.text.isEmpty {
                trialRawText = update.rawASR
                trialFinalText = update.text
                appendHistory(rawASR: update.rawASR, finalText: update.text, usedLLM: update.usedLLM)
            }
            publishStatus(force: true)
        }
    }

    private func beginListeningMode() async {
        guard sessionActive else { return }
        // The microphone is released while idle, so re-arm it before listening.
        await ensureMicrophoneEngaged()
        guard sessionActive else { return }
        dictationEngine.resetStreamingState()
        livePreviewText = ""
        lastSpeechActivityAt = Date()
        setListeningFlags(listening: true, trial: trialDictationActive)
        pipeline.reset()
        audioCapture.noteExternalActivity()
        setState(.listening, status: VoiceSessionState.listening.shortLabel)
        publishStatus(force: true)
    }

    private func stopDictation(reason: String? = nil) {
        guard sessionActive else { return }
        if let reason {
            log(reason)
        }
        livePreviewText = ""
        setListeningFlags(listening: false, trial: false)
        audioLevel = 0
        dictationEngine.flushActiveSpeech()
        // Dictation is over: give the microphone back instead of keeping it reserved in the
        // background. The session stays alive, so the next tap re-arms it.
        releaseMicrophone(reason: reason ?? "听写结束")
        setState(.ready, status: VoiceSessionState.ready.shortLabel)
        publishStatus(force: true)
    }

    /// Releases the microphone while keeping the session alive, so the keyboard can re-arm it
    /// on demand. This is what drops the iOS orange recording indicator in the background.
    private func releaseMicrophone(reason: String) {
        guard sessionActive, audioCapture.isRunning else { return }
        audioCapture.deactivateSession()
        activeMicRoute = "已释放"
        log("麦克风已释放（\(reason)）")
    }

    /// Re-arms the microphone after it was released while the session stayed alive.
    private func ensureMicrophoneEngaged() async {
        guard sessionActive, !audioCapture.isRunning else { return }
        do {
            try await audioCapture.start { [weak self] samples in
                self?.handlePCMOffMainActor(samples)
            }
            activeMicRoute = "\(audioCapture.activeInputDescription) · \(Int(audioCapture.activeSampleRate))Hz"
            log("麦克风已重新启用")
        } catch {
            errorMessage = error.localizedDescription
            log("麦克风重新启用失败：\(error.localizedDescription)")
            publishStatus(force: true)
        }
    }

    private func handleIdleTimeout() {
        guard sessionActive else { return }
        log("静默超过 \(backgroundIdleTimeout.shortLabel)，自动释放后台麦克风与灵动岛")
        stopSession()
    }

    private func setListeningFlags(listening: Bool, trial: Bool) {
        isListening = listening
        trialDictationActive = trial
        isActivelyListening = listening
        captureArmed.set(listening || trial)
    }

    // MARK: - Audio / VAD (runs off MainActor until snapshot UI update)

    private nonisolated func handlePCMOffMainActor(_ samples: [Float]) {
        guard captureArmed.get() else { return }

        pipeline.process(samples) { [weak self] snapshot in
            guard let self else { return }
            self.audioCapture.noteAudioActivity(rms: snapshot.rms, inSpeech: snapshot.inSpeech)
            let hasEvents = !snapshot.events.isEmpty
            Task { @MainActor in
                self.applyAudioSnapshot(snapshot, hasEvents: hasEvents)
            }
        }
    }

    private func applyAudioSnapshot(_ snapshot: AudioPipeline.Snapshot, hasEvents: Bool) {
        let now = Date()
        let normalizedLevel = VoiceAudioLevel.normalize(rms: snapshot.rms)
        if hasEvents || now.timeIntervalSince(lastLevelUIUpdateAt) >= 0.05 {
            // Fast attack, smooth decay so waveform bars look responsive instead of jittery.
            audioLevel = normalizedLevel >= audioLevel
                ? normalizedLevel
                : max(normalizedLevel, audioLevel * 0.72)
            lastLevelUIUpdateAt = now
        }

        if snapshot.inSpeech || !snapshot.events.isEmpty {
            lastSpeechActivityAt = now
        }
        if snapshot.events.isEmpty, snapshot.inSpeech, state == .listening || state == .transcribing {
            setState(.capturing, status: VoiceSessionState.capturing.shortLabel)
        }
        dictationEngine.handleAudioSnapshot(snapshot, now: now)

        // Automatically pause active listening after 8s of silence in external apps so
        // ambient voices aren't accidentally transcribed; user taps once to resume.
        if isListening,
           !trialDictationActive,
           !snapshot.inSpeech,
           dictationEngine.pendingUtterances == 0,
           now.timeIntervalSince(lastSpeechActivityAt) >= Self.autoPauseListeningSilence {
            stopDictation(reason: "静默 \(Int(Self.autoPauseListeningSilence))s 自动暂停听写（轻点即可再录）")
            return
        }
        publishStatus(force: false)
    }

    private func restorePhaseAfterUtterance() {
        guard sessionActive else {
            setState(.inactive, status: VoiceSessionState.inactive.shortLabel)
            publishStatus(force: true)
            return
        }
        if isListening || trialDictationActive {
            setState(.listening, status: VoiceSessionState.listening.shortLabel)
        } else {
            setState(.ready, status: VoiceSessionState.ready.shortLabel)
        }
        publishStatus(force: true)
    }

    // MARK: - Status / Diagnostics / Persistence

    private func setState(_ newState: VoiceSessionState, status: String? = nil) {
        state = newState
        statusText = status ?? newState.shortLabel
    }

    private func publishStatus(force: Bool = false) {
        let now = Date()
        let stateChanged = lastPublishedState != state
        let previewChanged = lastPublishedPreview != livePreviewText
        let minInterval: TimeInterval = (state == .listening || state == .capturing) ? 0.10 : 0.35
        if !force, !stateChanged, !previewChanged, now.timeIntervalSince(lastIPCPublishAt) < minInterval {
            return
        }
        lastIPCPublishAt = now
        lastPublishedState = state
        lastPublishedPreview = livePreviewText

        modelsReady = modelManager.asrStatus.isReady && transcriber.loaded
        let snapshot = VoiceIPCStatusSnapshot(
            sessionActive: sessionActive,
            state: state,
            audioLevel: audioLevel,
            statusText: statusText,
            livePreviewText: livePreviewText.isEmpty ? nil : livePreviewText,
            polishEnabled: polishEnabled,
            modelsReady: modelsReady,
            errorMessage: errorMessage,
            updatedAt: now
        )
        ipcStore.writeStatus(snapshot, notify: true)
        liveActivity.update(
            state: state,
            statusText: statusText,
            audioLevel: audioLevel,
            polishEnabled: polishEnabled,
            force: stateChanged
        )
    }

    func refreshMemoryStats() {
        memoryFootprintMB = Self.currentPhysFootprintMB()
        availableMemoryMB = Int(os_proc_available_memory() / (1024 * 1024))
        llmLoaded = llamaEngine.status.isLoaded
    }

    private static func currentPhysFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Int(info.phys_footprint / (1024 * 1024))
    }

    private func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)"
        logger.info("\(line, privacy: .public)")
        runtimeLogs.insert(line, at: 0)
        if runtimeLogs.count > 60 {
            runtimeLogs = Array(runtimeLogs.prefix(60))
        }
        let text = runtimeLogs.reversed().joined(separator: "\n") + "\n"
        let logURL = VoiceInputAppGroup.ipcDirectoryURL.appendingPathComponent("runtime.log")
        try? FileManager.default.createDirectory(at: VoiceInputAppGroup.ipcDirectoryURL, withIntermediateDirectories: true)
        try? text.write(to: logURL, atomically: true, encoding: .utf8)
        if let libLogs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs", isDirectory: true) {
            try? FileManager.default.createDirectory(at: libLogs, withIntermediateDirectories: true)
            try? text.write(to: libLogs.appendingPathComponent("runtime.log"), atomically: true, encoding: .utf8)
        }
    }

    private func syncPolisherConfig() {
        var config = polisher.config
        config.enabled = polishEnabled
        config.mode = .local
        config.hotwordsText = hotwordsText
        config.enabledBuiltInHotwordCategories = enabledBuiltInHotwordCategories
        config.autoPolishDictation = true
        config.localModelPath = modelManager.llmModelURL.path
        polisher.config = config
    }

    private func persistPreferences() {
        let defaults = VoiceInputAppGroup.sharedDefaults
        defaults.set(polishEnabled, forKey: DefaultsKey.polishEnabled)
        defaults.set(hotwordsText, forKey: DefaultsKey.hotwordsText)
        defaults.set(enabledBuiltInHotwordCategories.map(\.rawValue), forKey: DefaultsKey.builtInHotwordCategories)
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

    var effectiveHotwordRules: [HotwordRule] {
        HotwordDictionary.mergedRules(
            enabledBuiltInCategories: enabledBuiltInHotwordCategories,
            customRawText: hotwordsText
        )
    }

    var effectiveHotwordsText: String {
        HotwordDictionary.format(effectiveHotwordRules)
    }

    var builtInHotwordCount: Int {
        HotwordDictionary.builtInRules(for: enabledBuiltInHotwordCategories).count
    }

    var customHotwordCount: Int {
        HotwordDictionary.parse(hotwordsText).count
    }

    var hotwordRuleCount: Int {
        effectiveHotwordRules.count
    }

    func toggleBuiltInHotwordCategory(_ category: HotwordPresetCategory, enabled: Bool) {
        if enabled {
            if !enabledBuiltInHotwordCategories.contains(category) {
                enabledBuiltInHotwordCategories.append(category)
            }
        } else {
            enabledBuiltInHotwordCategories.removeAll { $0 == category }
        }
    }

    func addHotwordRule(wrong: String, correct: String) {
        let w = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = correct.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, !c.isEmpty, w != c else { return }
        var rules = HotwordDictionary.parse(hotwordsText)
        rules.removeAll { $0.wrong.lowercased() == w.lowercased() }
        rules.append(HotwordRule(wrong: w, correct: c))
        hotwordsText = HotwordDictionary.format(rules)
        log("新增纠偏热词：\(w) => \(c)")
    }

    func enableAllBuiltInHotwords() {
        enabledBuiltInHotwordCategories = HotwordPresetCategory.allCases
    }

    func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}
