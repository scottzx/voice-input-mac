import AppKit
import Combine
import Foundation
import os
import UniformTypeIdentifiers
import VoiceInputCore

@MainActor
final class AppState: ObservableObject {
    enum Phase: String {
        case idle
        case preparing
        case listening
        case capturing
        case transcribing
        case error
    }

    static let shared = AppState()

    @Published var phase: Phase = .idle {
        didSet { emitBridgePhaseIfNeeded() }
    }
    @Published var statusLine = "空闲" {
        didSet { emitBridgePhaseIfNeeded() }
    }
    @Published var lastTranscript = ""
    @Published var errorMessage: String?
    @Published var modelReady = false
    @Published var modelPath: String?
    @Published var usingBundledModel = false
    @Published var isDownloadingModel = false
    @Published var downloadProgress: Double = 0.0
    @Published var downloadStatus = ""
    @Published var isDownloadingPolishModel = false
    @Published var polishDownloadProgress: Double = 0.0
    @Published var polishDownloadStatus = ""
    @Published var backendName = ""
    @Published var micGranted = false
    @Published var accessibilityTrusted = false
    @Published var sensitivity: Double = 0.78
    @Published var level: Float = 0
    @Published var inputDevices: [AudioInputDevice] = []
    @Published var selectedInputUID = ""
    @Published var polisherConfig: PolisherConfig = PolisherConfig()
    @Published private(set) var availableModels: [String] = []
    @Published private(set) var isFetchingModels = false
    @Published private(set) var isPolishing = false
    @Published private(set) var localPolishModels: [URL] = []
    @Published private(set) var localLLMStatus = LocalLLMStatus(isLoaded: false)
    @Published private(set) var isPreparingLocalLLM = false
    @Published private(set) var correctionCount = 0
    @Published private(set) var traceCount = 0
    @Published private(set) var suggestedHotwords: [HotwordRule] = []
    @Published private(set) var listenMode: ListenMode = .off
    @Published private(set) var activeBridgeSessionId: String?
    @Published var recordingKeyChoice: RecordingKeyChoice = .fn

    var suppressHUD: Bool { activeBridgeSessionId != nil }

    enum RecordingKeyChoice: String, CaseIterable, Identifiable {
        case fn = "fn"
        case leftCommand = "leftCommand"
        case rightCommand = "rightCommand"

        var id: String { rawValue }

        var display: String {
            switch self {
            case .fn: return "Fn / 地球仪 🌐（推荐，不冲突）"
            case .leftCommand: return "左 ⌘（Command）"
            case .rightCommand: return "右 ⌘（Command）"
            }
        }

        var chord: HotkeyMonitor.Chord {
            switch self {
            case .fn: return .fn
            case .leftCommand: return .leftCommand
            case .rightCommand: return .rightCommand
            }
        }
    }

    enum ListenMode {
        case off
        case hold
        case sticky
    }

    let recordingHotkey = HotkeyMonitor()
    let polishHotkey = HotkeyMonitor()
    let screenshots = ScreenshotCoordinator()
    private let capture = AudioCapture()
    private let transcriber = Transcriber()
    private let inserter = TextInserter()
    private let pipeline = AudioPipeline()
    private let localLLMEngine = LlamaEngine()
    private lazy var polisher = TextPolisher(localBackend: localLLMEngine)
    private lazy var dictationEngine = DictationSessionEngine(
        pipeline: pipeline,
        transcriber: transcriber,
        polisher: polisher
    )
    private let inlineEditor = InlineUtteranceEditor()
    private var inlineUtteranceGlue: [String: String] = [:]
    private var inlineTargetBundleID: String?
    private var lastInlineEditAt: Date = .distantPast
    private var lastUserInteractionAt: Date = .distantPast
    private var userInputMonitor: Any?
    private let correctionCollector = CorrectionCollector()
    private let traceLogger = PolishTraceLogger()
    private var observationBaselineWork: DispatchWorkItem?
    private var observationFollowUpWork: DispatchWorkItem?
    private var localLLMPrepareTask: Task<Void, Never>?
    private var lastPasted = ""
    private var stopRequested = false
    private var speaking = false
    private var lastVoiceActiveAt = Date.distantPast
    private let inputWatcher = AudioInputWatcher()
    private let bridgeServer = LocalBridgeServer()
    private var bridgeAudioFromClient = false
    private var bridgeLastPasted = ""
    private var bridgeUtteranceGlue: [String: String] = [:]
    private var bridgeLastActivityAt: Date = .distantPast
    private var bridgeWatchdogTask: Task<Void, Never>?
    private var bridgeBrokerQueue: Task<Void, Never>?
    private var missingInputSince: Date?
    private var configChangeWork: DispatchWorkItem?
    private var lastConfigRestartAt: Date = .distantPast
    private var lastAudioHeartbeatAt: Date = .distantPast
    private var polishSession = 0
    private static let diagLogger = Logger(subsystem: "work.1agents.VoiceInputMac", category: "Dictation")
    private static let recordingKeyChoiceKey = "recordingKeyChoice"
    private static let customModelKey = "customModelPath"
    private static let inputUIDKey = "inputDeviceUID"
    private static let polisherKey = "polisherConfig"
    private static let sensitivityKey = "vadSensitivity"
    private static let missingInputGrace: TimeInterval = 2.0
    private static let uncommittedVoiceGrace: TimeInterval = 0.45
    private static let bridgeIdleTimeout: TimeInterval = 35.0

    var vadBackendName: String {
        pipeline.vadBackendName
    }

    var isArmed: Bool {
        switch phase {
        case .preparing, .listening, .capturing, .transcribing: return true
        default: return false
        }
    }

    var menuIcon: String {
        switch phase {
        case .idle: return "mic"
        case .preparing: return "hourglass"
        case .listening: return "mic.and.signal.meter"
        case .capturing: return "mic.fill"
        case .transcribing: return "waveform"
        case .error: return "mic.slash"
        }
    }

    func setRecordingKeyChoice(_ choice: RecordingKeyChoice) {
        recordingKeyChoice = choice
        UserDefaults.standard.set(choice.rawValue, forKey: Self.recordingKeyChoiceKey)
        registerRecordingHotkey()
    }

    private func registerRecordingHotkey() {
        recordingHotkey.onHoldStart = { [weak self] in
            Task { @MainActor in self?.beginHold() }
        }
        recordingHotkey.onHoldEnd = { [weak self] in
            Task { @MainActor in self?.endHold() }
        }
        recordingHotkey.onClickToggle = { [weak self] in
            Task { @MainActor in self?.toggleSticky() }
        }
        recordingHotkey.register(recordingKeyChoice.chord)
    }

    func bootstrap() {
        loadPolisherConfig()
        wireDictationEngine()
        let savedKey = UserDefaults.standard.string(forKey: Self.recordingKeyChoiceKey)
        recordingKeyChoice = savedKey.flatMap(RecordingKeyChoice.init(rawValue:)) ?? .fn
        registerRecordingHotkey()

        // Right ⌥: single tap or double tap polishes the selection.
        polishHotkey.singleTapImmediate = true
        polishHotkey.onClickToggle = { [weak self] in
            Task { @MainActor in self?.polishSelection() }
        }
        polishHotkey.onDoubleClickPolish = { [weak self] in
            Task { @MainActor in self?.polishSelection() }
        }
        polishHotkey.register(.rightOption)
        screenshots.onStatus = { [weak self] text in
            guard let self, self.phase == .idle, self.listenMode == .off else { return }
            self.statusLine = text
        }
        screenshots.bootstrap()
        refreshPermissions()
        if let savedSens = UserDefaults.standard.object(forKey: Self.sensitivityKey) as? Double {
            sensitivity = min(1, max(0, savedSens))
        }
        pipeline.setSensitivity(Float(sensitivity))
        Self.diagLogger.notice("bootstrap vad=\(self.pipeline.vadBackendName, privacy: .public) sensitivity=\(self.sensitivity, format: .fixed(precision: 2), privacy: .public)")
        locateModel()
        refreshLocalLLMResources()
        refreshCorrectionStats()
        refreshTraceStats()
        refreshInputDevices()
        capture.onConfigurationChange = { [weak self] in
            Task { @MainActor in self?.handleAudioConfigurationChange() }
        }
        inputWatcher.start { [weak self] in
            Task { @MainActor in self?.handleInputDevicesChanged() }
        }
        startLocalBridge()
    }

    func updatePolisherConfig(_ config: PolisherConfig) {
        let shouldUnload = polisherConfig.mode != .local
            || config.mode != .local
            || polisherConfig.localModelPath != config.localModelPath
        if shouldUnload, localLLMEngine.status.isLoaded {
            localLLMEngine.unloadNow()
            localLLMStatus = localLLMEngine.status
        }
        polisherConfig = config
        polisher.config = config
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.polisherKey)
        }
        if config.mode == .local {
            refreshLocalLLMResources()
        }
        refreshCorrectionStats()
        refreshTraceStats()
    }

    func refreshCorrectionStats() {
        let records = correctionCollector.loadAll()
        correctionCount = records.count
        let existing = polisherConfig.effectiveHotwordRules
        suggestedHotwords = CorrectionCollector.suggestedHotwords(
            from: records,
            minOccurrences: 2,
            existingRules: existing
        )
    }

    func applySuggestedHotwords() {
        guard !suggestedHotwords.isEmpty else { return }
        let addedCount = suggestedHotwords.count
        var rules = HotwordDictionary.parse(polisherConfig.hotwordsText)
        rules.append(contentsOf: suggestedHotwords)
        var updated = polisherConfig
        updated.hotwordsText = HotwordDictionary.format(rules)
        updatePolisherConfig(updated)
        statusLine = "已加入 \(addedCount) 条推荐热词"
    }

    func toggleBuiltInHotwordCategory(_ category: HotwordPresetCategory, enabled: Bool) {
        var updated = polisherConfig
        if enabled {
            if !updated.enabledBuiltInHotwordCategories.contains(category) {
                updated.enabledBuiltInHotwordCategories.append(category)
            }
        } else {
            updated.enabledBuiltInHotwordCategories.removeAll { $0 == category }
        }
        updatePolisherConfig(updated)
    }

    func addCustomHotword(wrong: String, correct: String) {
        let w = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = correct.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, !c.isEmpty, w != c else { return }
        var rules = HotwordDictionary.parse(polisherConfig.hotwordsText)
        rules.removeAll { $0.wrong.lowercased() == w.lowercased() }
        rules.append(HotwordRule(wrong: w, correct: c))
        var updated = polisherConfig
        updated.hotwordsText = HotwordDictionary.format(rules)
        updatePolisherConfig(updated)
    }

    func refreshTraceStats() {
        traceCount = traceLogger.count()
    }

    func revealTracesFile() {
        let url = traceLogger.storeURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        }
    }

    func clearTraces() {
        traceLogger.clear()
        refreshTraceStats()
        statusLine = "已清空润色轨迹记录"
    }

    func revealCorrectionsFile() {
        let url = correctionCollector.storeURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        }
    }

    func exportCorrectionsForTraining() {
        let records = correctionCollector.loadAll()
        guard !records.isEmpty else {
            statusLine = "暂无可导出的纠偏记录"
            return
        }
        let jsonl = CorrectionCollector.formatChatMLJSONL(records: records)
        let exportURL = correctionCollector.storeURL
            .deletingLastPathComponent()
            .appendingPathComponent("corrections_chatml.jsonl")
        do {
            try jsonl.write(to: exportURL, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([exportURL])
            statusLine = "已导出 \(records.count) 条纠偏训练对"
        } catch {
            errorMessage = "导出纠偏数据失败：\(error.localizedDescription)"
        }
    }

    private func cancelCorrectionObservation() {
        observationBaselineWork?.cancel()
        observationBaselineWork = nil
        observationFollowUpWork?.cancel()
        observationFollowUpWork = nil
    }

    private func polishTraceModelName() -> String {
        switch polisherConfig.mode {
        case .remote:
            return polisherConfig.model.trimmingCharacters(in: .whitespacesAndNewlines)
        case .local:
            let path = polisherConfig.localModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return "" }
            return URL(fileURLWithPath: path).lastPathComponent
        }
    }

    @discardableResult
    private func recordPolishTraceIfEnabled(
        source: String,
        rawASR: String,
        afterHotwords: String,
        rawModelOut: String?,
        finalText: String,
        usedLLM: Bool,
        guardrailRejection: PolishGuardrailRejection?,
        latencyMs: Int?,
        error: String?
    ) -> String? {
        guard polisherConfig.recordPolishTraces, !inserter.isFocusedFieldSecure() else { return nil }
        let record = PolishTraceRecord(
            source: source,
            model: polishTraceModelName(),
            rawASR: rawASR,
            afterHotwords: afterHotwords,
            modelOut: rawModelOut ?? "",
            finalText: finalText,
            usedLLM: usedLLM,
            guardrailRejection: PolishTraceRecordFormatting.guardrailRejectionDescription(guardrailRejection),
            latencyMs: latencyMs,
            error: error
        )
        traceLogger.append(record)
        traceCount = traceLogger.count()
        return record.id
    }

    private func scheduleCorrectionObservation(
        rawASR: String,
        modelOut: String,
        source: String,
        traceId: String? = nil
    ) {
        cancelCorrectionObservation()
        guard polisherConfig.collectCorrections, inserter.isTrusted else { return }
        let trimmedOut = modelOut.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedOut.count >= 4 else { return }

        let baselineWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard let baseline = self.inserter.readFocusedFieldSnapshot(),
                  !baseline.isSecure,
                  let range = baseline.value.range(of: trimmedOut, options: .backwards) else {
                return
            }
            let prefixStart = baseline.value.index(range.lowerBound, offsetBy: -12, limitedBy: baseline.value.startIndex) ?? baseline.value.startIndex
            let suffixEnd = baseline.value.index(range.upperBound, offsetBy: 12, limitedBy: baseline.value.endIndex) ?? baseline.value.endIndex
            let anchorPrefix = String(baseline.value[prefixStart..<range.lowerBound])
            let anchorSuffix = String(baseline.value[range.upperBound..<suffixEnd])
            let expectedBundle = baseline.bundleIdentifier

            let followUpWork = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard let after = self.inserter.readFocusedFieldSnapshot(),
                      !after.isSecure,
                      after.bundleIdentifier == expectedBundle else {
                    return
                }
                guard let edited = CorrectionCollector.extractEditedSegment(
                    fullText: after.value,
                    anchorPrefix: anchorPrefix,
                    anchorSuffix: anchorSuffix,
                    originalLength: trimmedOut.count
                ) else {
                    return
                }
                if self.correctionCollector.recordIfCorrection(
                    rawASR: rawASR,
                    modelOut: trimmedOut,
                    userFinal: edited,
                    source: source,
                    traceId: traceId
                ) != nil {
                    self.refreshCorrectionStats()
                }
            }
            self.observationFollowUpWork = followUpWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: followUpWork)
        }
        observationBaselineWork = baselineWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: baselineWork)
    }

    func fetchAvailableModels() {
        guard polisherConfig.mode == .remote, polisherConfig.isConfigured else {
            errorMessage = "请先启用远端整理并填写 Base URL 和模型名"
            return
        }
        guard !isFetchingModels else { return }
        isFetchingModels = true
        errorMessage = nil
        Task {
            do {
                let models = try await polisher.listModels()
                await MainActor.run {
                    self.availableModels = models
                    self.isFetchingModels = false
                    self.statusLine = "已获取 \(models.count) 个模型"
                }
            } catch {
                await MainActor.run {
                    self.isFetchingModels = false
                    self.errorMessage = "获取模型列表失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func loadPolisherConfig() {
        guard let data = UserDefaults.standard.data(forKey: Self.polisherKey),
              let stored = try? JSONDecoder().decode(PolisherConfig.self, from: data) else {
            return
        }
        polisherConfig = stored
        polisher.config = stored
    }

    var isSharedModel: Bool {
        guard let modelPath else { return false }
        return modelPath.contains(".transcribe_models")
    }

    func refreshLocalLLMResources() {
        localPolishModels = LocalModelCatalog.discover()
        localLLMStatus = localLLMEngine.status
        if polisherConfig.mode == .local,
           polisherConfig.localModelPath.isEmpty,
           let first = localPolishModels.first {
            var updated = polisherConfig
            updated.localModelPath = first.path
            updatePolisherConfig(updated)
        }
    }

    func startLocalLLM() {
        guard polisherConfig.mode == .local, !isPreparingLocalLLM else { return }
        errorMessage = nil
        Task {
            await ensureLocalLLMReady(showProgress: true)
        }
    }

    func stopLocalLLM() {
        localLLMEngine.unloadNow()
        localLLMStatus = localLLMEngine.status
        statusLine = localLLMStatus.description
    }

    func chooseLocalPolishModel() {
        let panel = NSOpenPanel()
        panel.title = "选择本地润色模型"
        panel.prompt = "使用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard LocalModelCatalog.isPolishModel(url) else {
            errorMessage = "这个文件不是可用的 GGUF 润色模型（ASR 模型如 SenseVoice 会被排除）。"
            return
        }
        var updated = polisherConfig
        updated.localModelPath = url.standardizedFileURL.path
        updatePolisherConfig(updated)
    }

    private func ensureLocalLLMReady(showProgress: Bool = false) async {
        if let existing = localLLMPrepareTask {
            await existing.value
            return
        }
        guard polisherConfig.mode == .local else { return }
        let modelURL = URL(fileURLWithPath: polisherConfig.localModelPath).standardizedFileURL
        guard polisherConfig.isConfigured, LocalModelCatalog.isPolishModel(modelURL) else {
            errorMessage = "请选择有效的本地 GGUF 润色模型（不能是 SenseVoice 等识别模型）。"
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPreparingLocalLLM = true
            defer {
                self.isPreparingLocalLLM = false
                self.localLLMPrepareTask = nil
            }
            if showProgress {
                self.statusLine = "正在加载本地模型…"
            }
            self.errorMessage = nil
            do {
                try await self.localLLMEngine.ensureLoaded(modelPath: modelURL.path)
                self.localLLMStatus = self.localLLMEngine.status
                self.refreshLocalLLMResources()
                if showProgress { self.statusLine = self.localLLMStatus.description }
            } catch {
                self.localLLMStatus = self.localLLMEngine.status
                self.errorMessage = error.localizedDescription
                if showProgress { self.statusLine = "本地模型加载失败" }
            }
        }
        localLLMPrepareTask = task
        await task.value
    }

    func locateModel() {
        let custom = UserDefaults.standard.string(forKey: Self.customModelKey)
            .map { URL(fileURLWithPath: $0) }
        var extras: [URL] = []
        if let bundled = ModelLocator.bundledModelsDirectory() {
            extras.append(bundled)
        }
        if let url = ModelLocator.locate(extraRoots: extras, userOverride: custom) {
            modelPath = url.path
            usingBundledModel = bundledModelURL.map { $0.standardizedFileURL.path == url.standardizedFileURL.path } ?? false
            if let custom, !ModelLocator.isUsableModel(custom) {
                errorMessage = "自定义模型不可用，已改用默认共享模型"
            } else {
                errorMessage = nil
            }
        } else {
            modelPath = nil
            usingBundledModel = false
            errorMessage = TranscriberError.modelMissing.localizedDescription
        }
    }

    func chooseModel() {
        let panel = NSOpenPanel()
        panel.title = "选择识别模型"
        panel.prompt = "使用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard ModelLocator.isUsableModel(url) else {
            errorMessage = "这个文件不像是可用的识别模型"
            return
        }
        UserDefaults.standard.set(url.path, forKey: Self.customModelKey)
        reloadModel()
    }

    func useDefaultModel() {
        UserDefaults.standard.removeObject(forKey: Self.customModelKey)
        reloadModel()
    }

    func useBundledModel() {
        useDefaultModel()
    }

    func downloadRecommendedPolishModel() {
        guard !isDownloadingPolishModel else { return }
        isDownloadingPolishModel = true
        polishDownloadProgress = 0.01
        polishDownloadStatus = "正在连接魔搭镜像源..."
        errorMessage = nil

        Task { [weak self] in
            do {
                let url = try await ModelDownloader().downloadRecommendedPolishModel { percent, status in
                    Task { @MainActor in
                        AppState.shared.polishDownloadProgress = percent
                        AppState.shared.polishDownloadStatus = status
                    }
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isDownloadingPolishModel = false
                    self.polishDownloadProgress = 1.0
                    self.polishDownloadStatus = "下载完成"
                    var updated = self.polisherConfig
                    updated.localModelPath = url.standardizedFileURL.path
                    self.updatePolisherConfig(updated)
                    self.refreshLocalLLMResources()
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.isDownloadingPolishModel = false
                    self?.errorMessage = "润色模型下载失败: \(error.localizedDescription)"
                }
            }
        }
    }

    func downloadRecommendedModel() {
        guard !isDownloadingModel else { return }
        isDownloadingModel = true
        downloadProgress = 0.01
        downloadStatus = "正在连接 ModelScope 镜像源..."
        errorMessage = nil

        Task { [weak self] in
            do {
                _ = try await ModelDownloader.shared.downloadRecommendedModel { percent, status in
                    Task { @MainActor in
                        AppState.shared.downloadProgress = percent
                        AppState.shared.downloadStatus = status
                    }
                }
                await MainActor.run { [weak self] in
                    self?.isDownloadingModel = false
                    self?.downloadProgress = 1.0
                    self?.downloadStatus = "下载完成"
                    self?.useDefaultModel()
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.isDownloadingModel = false
                    self?.errorMessage = "模型下载失败: \(error.localizedDescription)"
                }
            }
        }
    }

    private func reloadModel() {
        transcriber.unload()
        modelReady = false
        backendName = ""
        locateModel()
    }

    private var bundledModelURL: URL? {
        ModelLocator.bundledModelsDirectory()?.appendingPathComponent(ModelLocator.defaultFileName)
    }

    func refreshPermissions() {
        accessibilityTrusted = inserter.isTrusted
        Task {
            micGranted = await AudioCapture.requestMicrophoneAccess()
        }
    }

    func refreshInputDevices() {
        inputDevices = AudioInputs.list()
        let saved = UserDefaults.standard.string(forKey: Self.inputUIDKey) ?? ""
        if saved.isEmpty {
            selectedInputUID = ""
            missingInputSince = nil
            return
        }
        if inputDevices.contains(where: { $0.uid == saved }) {
            selectedInputUID = saved
            missingInputSince = nil
            return
        }
        selectedInputUID = saved
        let now = Date()
        if missingInputSince == nil {
            missingInputSince = now
            return
        }
        guard now.timeIntervalSince(missingInputSince!) >= Self.missingInputGrace else { return }
        selectedInputUID = ""
        UserDefaults.standard.removeObject(forKey: Self.inputUIDKey)
        missingInputSince = nil
        if errorMessage == nil {
            errorMessage = "上次选择的麦克风已断开，已改用系统默认"
        }
    }

    func setInputDevice(uid: String) {
        missingInputSince = nil
        selectedInputUID = uid
        if uid.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.inputUIDKey)
        } else {
            UserDefaults.standard.set(uid, forKey: Self.inputUIDKey)
        }
        restartCaptureKeepingUI()
    }

    private func handleAudioConfigurationChange() {
        refreshInputDevices()
        guard isArmed, !stopRequested, phase != .preparing, !bridgeAudioFromClient else { return }
        // AVAudioEngine invalidates its IO unit graph on configuration change even when the
        // selected device UID is unchanged. Debounce briefly and always restart capture so the
        // tap does not stay silently dead.
        configChangeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.configChangeWork = nil
            guard self.isArmed, !self.stopRequested, self.phase != .preparing, !self.bridgeAudioFromClient else { return }
            let now = Date()
            if now.timeIntervalSince(self.lastConfigRestartAt) < 0.8 {
                Self.diagLogger.notice("configChange skipped (cooldown) engineRunning=\(self.capture.isRunning, privacy: .public)")
                return
            }
            self.lastConfigRestartAt = now
            Self.diagLogger.notice("configChange restarting capture engineRunning=\(self.capture.isRunning, privacy: .public) device=\(self.selectedInputUID, privacy: .public)")
            self.restartCaptureKeepingUI()
        }
        configChangeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func handleInputDevicesChanged() {
        let oldDefault = inputDevices.first(where: \.isDefault)?.uid
        let oldSelected = selectedInputUID
        let oldDeviceID = inputDevices.first(where: { $0.uid == oldSelected })?.deviceID
        refreshInputDevices()
        let newDefault = inputDevices.first(where: \.isDefault)?.uid
        let newDeviceID = inputDevices.first(where: { $0.uid == selectedInputUID })?.deviceID
        let selectedLost = !oldSelected.isEmpty && selectedInputUID != oldSelected
        let defaultChanged = oldDefault != newDefault
        let usingDefault = selectedInputUID.isEmpty
        let deviceReappeared = oldSelected == selectedInputUID
            && !selectedInputUID.isEmpty
            && oldDeviceID != newDeviceID
        guard isArmed, !stopRequested, phase != .preparing, !bridgeAudioFromClient else { return }
        if selectedLost || deviceReappeared || (usingDefault && defaultChanged) || !capture.isRunning {
            Self.diagLogger.notice("inputDevicesChanged restarting capture selectedLost=\(selectedLost, privacy: .public) reappeared=\(deviceReappeared, privacy: .public) defaultChanged=\(defaultChanged, privacy: .public) engineRunning=\(self.capture.isRunning, privacy: .public)")
            restartCaptureKeepingUI()
        }
    }

    private func restartCaptureKeepingUI() {
        guard isArmed, !stopRequested, phase != .preparing, !bridgeAudioFromClient else { return }
        do {
            try startCapture()
            if dictationEngine.pendingUtterances > 0 {
                phase = .transcribing
                statusLine = "识别中"
            } else {
                phase = .listening
                statusLine = listeningHint
            }
        } catch {
            stopRequested = true
            capture.stop()
            phase = .error
            statusLine = "麦克风切换失败"
            errorMessage = error.localizedDescription
            listenMode = .off
        }
    }

    var currentInputLabel: String {
        if selectedInputUID.isEmpty {
            if let def = inputDevices.first(where: \.isDefault) {
                return "系统默认 · \(def.name)"
            }
            return "系统默认"
        }
        return inputDevices.first(where: { $0.uid == selectedInputUID })?.menuLabel ?? "系统默认"
    }

    func openSettings() {
        refreshInputDevices()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func setSensitivity(_ value: Double) {
        sensitivity = min(1, max(0, value))
        UserDefaults.standard.set(sensitivity, forKey: Self.sensitivityKey)
        pipeline.setSensitivity(Float(sensitivity))
    }

    func toggle() {
        toggleSticky()
    }

    func beginHold() {
        if listenMode == .sticky { return }
        listenMode = .hold
        if !isArmed {
            startListening()
        } else {
            statusLine = listeningHint
        }
    }

    func endHold() {
        guard listenMode == .hold else { return }
        listenMode = .off
        stopListening()
    }

    func toggleSticky() {
        if listenMode == .sticky {
            listenMode = .off
            stopListening()
            return
        }
        listenMode = .sticky
        if !isArmed {
            startListening()
        } else {
            statusLine = listeningHint
        }
    }

    private var listeningHint: String {
        switch listenMode {
        case .sticky: return "等待输入"
        case .hold: return "等待输入"
        case .off: return "等待输入"
        }
    }

    func startListening() {
        errorMessage = nil
        stopRequested = false
        lastPasted = ""
        locateModel()
        guard let modelPath else {
            phase = .error
            statusLine = "缺少模型"
            listenMode = .off
            failBridgeSessionIfNeeded(message: errorMessage ?? TranscriberError.modelMissing.localizedDescription)
            return
        }
        phase = .preparing
        statusLine = "加载模型…"
        refreshPermissions()
        if polisherConfig.autoPolishDictation && polisherConfig.mode == .local && polisherConfig.isConfigured {
            Task { [weak self] in
                await self?.ensureLocalLLMReady()
            }
        }
        Task {
            if !self.bridgeAudioFromClient {
                let granted = await AudioCapture.requestMicrophoneAccess()
                micGranted = granted
                guard granted else {
                    phase = .error
                    statusLine = "需要麦克风权限"
                    errorMessage = "在系统设置 › 隐私与安全性 › 麦克风 中允许 VoiceInputMac。"
                    listenMode = .off
                    failBridgeSessionIfNeeded(message: errorMessage ?? "需要麦克风权限")
                    return
                }
            }
            do {
                try transcriber.load(modelURL: URL(fileURLWithPath: modelPath))
                modelReady = true
                backendName = transcriber.backendName
                if self.bridgeAudioFromClient {
                    resetPipelineForCapture()
                } else {
                    refreshInputDevices()
                    try startCapture()
                }
                guard !self.stopRequested else {
                    if !self.bridgeAudioFromClient {
                        self.capture.stop()
                    }
                    self.phase = .idle
                    self.statusLine = "空闲"
                    self.listenMode = .off
                    self.finishBridgeSessionIfNeeded(reason: "cancelled")
                    return
                }
                phase = .listening
                statusLine = listeningHint
                startUserInputMonitor()
                accessibilityTrusted = inserter.isTrusted
                if !inserter.isTrusted && activeBridgeSessionId == nil {
                    errorMessage = "辅助功能未对本版本生效。打开系统设置 › 隐私与安全性 › 辅助功能，去掉 VoiceInputMac 再重新勾选。"
                }
            } catch {
                phase = .error
                statusLine = "启动失败"
                errorMessage = error.localizedDescription
                listenMode = .off
                failBridgeSessionIfNeeded(message: error.localizedDescription)
            }
        }
    }

    func stopListening() {
        Self.diagLogger.notice("stopListening phase=\(self.phase.rawValue, privacy: .public) pending=\(self.dictationEngine.pendingUtterances, privacy: .public) buffers=\(self.capture.deliveredBufferCount, privacy: .public)")
        stopRequested = true
        configChangeWork?.cancel()
        configChangeWork = nil
        capture.stop()
        dictationEngine.flushActiveSpeech { [weak self] in
            guard let self else { return }
            if self.dictationEngine.pendingUtterances == 0 {
                self.stopUserInputMonitor()
                self.phase = .idle
                self.statusLine = "空闲"
                self.listenMode = .off
                self.finishBridgeSessionIfNeeded(reason: "user")
            } else {
                self.statusLine = "处理剩余片段…"
            }
        }
    }

    private func startUserInputMonitor() {
        guard userInputMonitor == nil else { return }
        userInputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            // Ignore VoiceInputMac's own synthetic Backspace / ⌘V / ⌘C events.
            if let cg = event.cgEvent,
               cg.getIntegerValueField(.eventSourceUserData) == TextInserter.syntheticEventMagic {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastUserInteractionAt = Date()
                self.inlineEditor.commitActive()
            }
        }
    }

    private func stopUserInputMonitor() {
        if let monitor = userInputMonitor {
            NSEvent.removeMonitor(monitor)
            userInputMonitor = nil
        }
    }

    func promptAccessibility() {
        inserter.promptAccessibility()
        inserter.openAccessibilitySettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refreshPermissions()
        }
    }

    func polishSelection() {
        guard !isPolishing else { return }
        guard polisherConfig.isConfigured else {
            let hint = polisherConfig.mode == .local
                ? "整理功能未就绪，请在设置里启用并选择本地 GGUF 润色模型。"
                : "整理功能未启用，请在设置里启用并填写 Base URL 与模型名。"
            flashPolishFeedback(hint, isError: true)
            return
        }
        guard inserter.isTrusted else {
            flashPolishFeedback(
                "整理需要「辅助功能」权限。打开系统设置 › 隐私与安全性 › 辅助功能，勾上 VoiceInputMac。",
                isError: true
            )
            return
        }

        guard let input = inserter.readSelection(), !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            flashPolishFeedback("请先在其它 App 里选中要整理的文字。", isError: true)
            return
        }

        polishSession += 1
        let session = polishSession
        isPolishing = true
        statusLine = polisherConfig.mode == .local ? "准备本地模型…" : "整理中…"
        Task {
            if polisherConfig.mode == .local {
                await ensureLocalLLMReady()
                guard localLLMEngine.status.isLoaded else {
                    isPolishing = false
                    statusLine = "本地模型加载失败"
                    return
                }
            }
            guard self.polishSession == session else { return }
            let trimmedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
            let afterHotwords = HotwordDictionary.apply(trimmedInput, rules: polisherConfig.effectiveHotwordRules)
            let polishStart = Date()
            do {
                statusLine = "整理中…"
                let outcome = try await polisher.polishWithGuardrails(input)
                let latencyMs = Int(Date().timeIntervalSince(polishStart) * 1000)
                let llmUsed = outcome.rawModelOutput != nil
                await MainActor.run {
                    guard self.polishSession == session else { return }
                    let traceId = self.recordPolishTraceIfEnabled(
                        source: "selection_polish",
                        rawASR: trimmedInput,
                        afterHotwords: afterHotwords,
                        rawModelOut: outcome.rawModelOutput,
                        finalText: outcome.guardrailRejection == nil ? outcome.text : afterHotwords,
                        usedLLM: llmUsed,
                        guardrailRejection: outcome.guardrailRejection,
                        latencyMs: latencyMs,
                        error: nil
                    )
                    if outcome.guardrailRejection != nil {
                        self.flashPolishFeedback("整理结果未通过安全校验，已保留原稿", isError: false)
                        return
                    }
                    self.applyPolished(outcome.text, rawInput: input, session: session, traceId: traceId)
                }
            } catch {
                let latencyMs = Int(Date().timeIntervalSince(polishStart) * 1000)
                await MainActor.run {
                    guard self.polishSession == session else { return }
                    _ = self.recordPolishTraceIfEnabled(
                        source: "selection_polish",
                        rawASR: trimmedInput,
                        afterHotwords: afterHotwords,
                        rawModelOut: nil,
                        finalText: afterHotwords,
                        usedLLM: false,
                        guardrailRejection: nil,
                        latencyMs: latencyMs,
                        error: error.localizedDescription
                    )
                    self.flashPolishFeedback(error.localizedDescription, isError: true)
                }
            }
        }
    }

    /// Briefly arm the polish HUD so the user sees feedback even when the
    /// polish aborts before the network call (no selection / not configured).
    private func flashPolishFeedback(_ message: String, isError: Bool) {
        polishSession += 1
        let session = polishSession
        isPolishing = true
        statusLine = message
        if isError {
            errorMessage = message
        } else {
            errorMessage = nil
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.polishSession == session else { return }
            self.isPolishing = false
            if self.statusLine == message {
                self.statusLine = "空闲"
            }
        }
    }

    private func applyPolished(_ polished: String, rawInput: String, session: Int, traceId: String? = nil) {
        defer { isPolishing = false }
        guard !polished.isEmpty else {
            flashPolishFeedback("整理结果为空", isError: true)
            return
        }
        // `insert` already tries `insertViaAX` (which sets the focused element's
        // selected text) before falling back to unicode keystrokes / paste, so a
        // single call replaces the selection in every app that supports it and
        // degrades gracefully otherwise.
        if inserter.insert(polished) {
            statusLine = "已整理"
            scheduleCorrectionObservation(
                rawASR: rawInput,
                modelOut: polished,
                source: "selection_polish",
                traceId: traceId
            )
        } else {
            statusLine = "整理完成但未能写入"
            errorMessage = "整理完成但没找到可写入的位置。"
        }
        lastTranscript = polished
        lastPasted = polished

        let currentStatus = statusLine
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.polishSession == session else { return }
            if self.statusLine == currentStatus {
                self.statusLine = "空闲"
            }
        }
    }

    func stopLocalBridge() {
        bridgeWatchdogTask?.cancel()
        bridgeWatchdogTask = nil
        if let sid = activeBridgeSessionId {
            activeBridgeSessionId = nil
            Task { await bridgeServer.broker.endSession(sid, reason: "shutdown") }
        }
        bridgeServer.stop()
    }

    func quit() {
        cancelCorrectionObservation()
        inputWatcher.stop()
        stopLocalBridge()
        stopListening()
        localLLMEngine.unloadNow()
        localLLMStatus = localLLMEngine.status
        transcriber.unload()
        NSApp.terminate(nil)
    }

    private func wireDictationEngine() {
        dictationEngine.hotwordsProvider = { [weak self] in
            self?.polisherConfig.effectiveHotwordsText ?? ""
        }
        dictationEngine.shouldPolishProvider = { [weak self] afterHotwords in
            guard let self else { return false }
            return self.polisherConfig.autoPolishDictation
                && self.polisherConfig.isConfigured
                && afterHotwords.count >= TextPolisher.autoPolishMinChars
        }
        dictationEngine.preparePolisherBeforeRun = { [weak self] in
            guard let self else { return false }
            if self.polisherConfig.mode == .local && !self.localLLMEngine.status.isLoaded {
                await self.ensureLocalLLMReady()
                return self.localLLMEngine.status.isLoaded
            }
            return true
        }
        dictationEngine.onPhaseEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .speechStart:
                Self.diagLogger.notice("phaseEvent=speechStart pending=\(self.dictationEngine.pendingUtterances, privacy: .public)")
                self.phase = .capturing
                self.statusLine = "说话中"
            case .discardedShort:
                Self.diagLogger.notice("phaseEvent=discardedShort pending=\(self.dictationEngine.pendingUtterances, privacy: .public) speaking=\(self.speaking, privacy: .public)")
                guard self.dictationEngine.pendingUtterances == 0, !self.stopRequested else { return }
                if self.speaking {
                    self.phase = .capturing
                    self.statusLine = "说话中"
                } else {
                    self.phase = .listening
                    self.statusLine = self.listeningHint
                }
            case .transcribingStarted:
                Self.diagLogger.notice("phaseEvent=transcribingStarted pending=\(self.dictationEngine.pendingUtterances, privacy: .public)")
                self.phase = .transcribing
                self.statusLine = "识别中"
            case .polishingStarted:
                Self.diagLogger.notice("phaseEvent=polishingStarted pending=\(self.dictationEngine.pendingUtterances, privacy: .public)")
                self.statusLine = "润色中…"
            case .asrFailed(let error):
                Self.diagLogger.error("phaseEvent=asrFailed err=\(error.localizedDescription, privacy: .public)")
                self.errorMessage = error.localizedDescription
                self.statusLine = "识别失败"
                if let sid = self.activeBridgeSessionId {
                    let msg = error.localizedDescription
                    self.enqueueBridgeBrokerOp { [bridgeServer] in
                        await bridgeServer.broker.emitError(sessionId: sid, message: msg)
                    }
                }
            case .utteranceIdle:
                Self.diagLogger.notice("phaseEvent=utteranceIdle pending=\(self.dictationEngine.pendingUtterances, privacy: .public) speaking=\(self.speaking, privacy: .public)")
                self.restorePhaseAfterUtterance()
            }
        }
        dictationEngine.onUtteranceUpdate = { [weak self] update in
            self?.handleSharedUtteranceUpdate(update)
        }
        dictationEngine.waitForEditorIdle = { [weak self] in
            await self?.inserter.waitUntilIdle()
        }
        dictationEngine.onLog = { message in
            Self.diagLogger.notice("engineLog=\(message, privacy: .public)")
        }
    }

    private func resetPipelineForCapture() {
        pipeline.reset()
        dictationEngine.resetStreamingState(clearPendingCount: false)
        inlineEditor.reset()
        inlineUtteranceGlue.removeAll()
        inlineTargetBundleID = nil
        speaking = false
        lastVoiceActiveAt = .distantPast
    }

    private func startCapture() throws {
        resetPipelineForCapture()
        let pipeline = self.pipeline
        let uid = selectedInputUID.isEmpty ? nil : selectedInputUID
        try capture.start(deviceUID: uid) { [weak self] samples in
            pipeline.process(samples) { snapshot in
                Task { @MainActor in
                    self?.applyAudio(snapshot)
                }
            }
        }
    }

    private func applyAudio(_ snapshot: AudioPipeline.Snapshot) {
        guard isArmed, !stopRequested else { return }
        let now = Date()
        if !snapshot.events.isEmpty {
            let desc = snapshot.events.map { ev -> String in
                switch ev {
                case .speechStart: return "speechStart"
                case .discardedShort: return "discardedShort"
                case .speechEnd(let pcm): return "speechEnd(\(pcm.count))"
                }
            }.joined(separator: ",")
            Self.diagLogger.notice("vadEvents=[\(desc, privacy: .public)] prob=\(snapshot.speechProbability, format: .fixed(precision: 2), privacy: .public) rms=\(snapshot.rms, format: .fixed(precision: 4), privacy: .public) startG=\(snapshot.startGate, format: .fixed(precision: 4), privacy: .public) endG=\(snapshot.endGate, format: .fixed(precision: 4), privacy: .public) phase=\(self.phase.rawValue, privacy: .public)")
        } else if now.timeIntervalSince(lastAudioHeartbeatAt) >= 2.5 {
            lastAudioHeartbeatAt = now
            Self.diagLogger.debug("heartbeat phase=\(self.phase.rawValue, privacy: .public) inSpeech=\(snapshot.inSpeech, privacy: .public) likely=\(snapshot.voiceLikely, privacy: .public) prob=\(snapshot.speechProbability, format: .fixed(precision: 2), privacy: .public) rms=\(snapshot.rms, format: .fixed(precision: 4), privacy: .public) startG=\(snapshot.startGate, format: .fixed(precision: 4), privacy: .public) endG=\(snapshot.endGate, format: .fixed(precision: 4), privacy: .public) pending=\(self.dictationEngine.pendingUtterances, privacy: .public) engineRunning=\(self.capture.isRunning, privacy: .public) bufs=\(self.capture.deliveredBufferCount, privacy: .public)")
        }
        let voiceActive = snapshot.inSpeech || snapshot.voiceLikely
        speaking = voiceActive
        level = snapshot.rms
        if let sid = activeBridgeSessionId {
            let rms = snapshot.rms
            Task { await bridgeServer.broker.updateLevel(sessionId: sid, level: rms) }
        }
        if voiceActive { lastVoiceActiveAt = now }
        if snapshot.events.isEmpty, voiceActive, phase == .listening || phase == .transcribing {
            phase = .capturing
            statusLine = "说话中"
        }
        dictationEngine.handleAudioSnapshot(snapshot)
        // Level that never reached minSpeechFrames must not park the HUD on 说话中.
        if phase == .capturing, !snapshot.inSpeech, dictationEngine.pendingUtterances == 0,
           now.timeIntervalSince(lastVoiceActiveAt) > Self.uncommittedVoiceGrace {
            phase = .listening
            statusLine = listeningHint
        }
    }

    private func handleSharedUtteranceUpdate(_ update: UtteranceUpdate) {
        if let bridgeId = activeBridgeSessionId {
            handleBridgeUtteranceUpdate(update, sessionId: bridgeId)
            return
        }
        let currentBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if inlineEditor.activeUtterance == nil || inlineEditor.activeUtterance?.id != update.utteranceId {
            if !update.text.isEmpty {
                inlineTargetBundleID = currentBundle
                if inlineUtteranceGlue[update.utteranceId] == nil {
                    inlineUtteranceGlue[update.utteranceId] = TextCleanup.glue(
                        previous: lastPasted,
                        incoming: update.text
                    )
                }
            }
        } else if inlineTargetBundleID != currentBundle {
            // User switched apps mid-utterance; freeze previous span so we never send backspaces to the new app.
            inlineEditor.commitActive()
            inlineTargetBundleID = currentBundle
        }

        let glue = inlineUtteranceGlue[update.utteranceId] ?? ""
        let payload = update.text.isEmpty ? "" : (glue + update.text)

        let operation = inlineEditor.apply(
            utteranceId: update.utteranceId,
            stage: update.stage,
            rawASR: update.rawASR,
            text: payload,
            usedLLM: update.usedLLM,
            verifyTrailingText: { [weak self] oldText in
                guard let self else { return false }
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == self.inlineTargetBundleID else {
                    return false
                }
                // If the user typed or clicked manually since our last synthetic edit, never
                // send backspaces that could overwrite their manual edits.
                guard self.lastUserInteractionAt <= self.lastInlineEditAt else {
                    return false
                }
                if let beforeCaret = self.inserter.readTextBeforeCaret(maxChars: max(200, oldText.count + 20)) {
                    return beforeCaret.hasSuffix(oldText)
                }
                // Fallback for Electron/Terminal apps that don't expose AX value/range: allow
                // in-place revision only within a tight 2.5s window with no manual interaction.
                return Date().timeIntervalSince(self.lastInlineEditAt) < 2.5
            }
        )

        accessibilityTrusted = inserter.isTrusted
        var wrote = true
        let opKind: String
        if let operation {
            switch operation {
            case .insert(let t): opKind = "insert(\(t.count))"
            case .replace(let del, let ins): opKind = "replace(del=\(del),ins=\(ins.count))"
            }
            wrote = inserter.apply(operation, expectedDeletedText: inlineEditor.lastReplacedText) { [weak self] accepted in
                Task { @MainActor in
                    guard let self else { return }
                    let insertTag = self.inserter.lastInsertMode.isEmpty ? "" : " imode=\(self.inserter.lastInsertMode)"
                    Self.diagLogger.notice("utteranceWrite stage=\(update.stage.rawValue, privacy: .public) id=\(String(update.utteranceId.prefix(6)), privacy: .public) accepted=\(accepted, privacy: .public)\(insertTag, privacy: .public) pmode=\(self.inserter.lastPasteStatus.rawValue, privacy: .public) rmode=\(self.inserter.lastReplaceMode, privacy: .public)")
                    if !accepted {
                        self.errorMessage = "识别成功，但没能确认写入当前输入框：目标 App 可能忽略了这次粘贴。请在目标 App 里点一下输入框再试。"
                    }
                }
            }
            lastInlineEditAt = Date()
        } else {
            opKind = "none"
        }
        let guardrailTag = PolishTraceRecordFormatting.guardrailRejectionDescription(update.guardrailRejection) ?? "ok"
        let replaceModeTag = inserter.lastReplaceMode.isEmpty ? "" : " rmode=\(inserter.lastReplaceMode)"
        Self.diagLogger.notice("utteranceUpdate stage=\(update.stage.rawValue, privacy: .public) id=\(String(update.utteranceId.prefix(6)), privacy: .public) textLen=\(update.text.count, privacy: .public) usedLLM=\(update.usedLLM, privacy: .public) guardrail=\(guardrailTag, privacy: .public) op=\(opKind, privacy: .public)\(replaceModeTag, privacy: .public) wrote=\(wrote, privacy: .public) trusted=\(self.accessibilityTrusted, privacy: .public) bundle=\(currentBundle ?? "<nil>", privacy: .public)")

        if !wrote || !inserter.isTrusted {
            errorMessage = "识别成功但没能写入当前输入框。重新编译后系统会把辅助功能当成新应用：打开系统设置 › 隐私与安全性 › 辅助功能，去掉 VoiceInputMac 再重新勾选。"
        }

        if update.stage == .final {
            inlineUtteranceGlue.removeValue(forKey: update.utteranceId)
            guard !update.text.isEmpty else { return }
            lastPasted = update.text
            lastTranscript = update.text
            let afterHotwords = HotwordDictionary.apply(update.rawASR, rules: polisherConfig.effectiveHotwordRules)
            let source = update.polishLatencyMs != nil ? "dictation_auto" : "dictation_direct"
            let traceId = recordPolishTraceIfEnabled(
                source: source,
                rawASR: update.rawASR,
                afterHotwords: afterHotwords,
                rawModelOut: update.rawModelOutput,
                finalText: update.text,
                usedLLM: update.usedLLM,
                guardrailRejection: update.guardrailRejection,
                latencyMs: update.polishLatencyMs,
                error: update.polishError
            )
            if wrote, inserter.isTrusted, update.usedLLM {
                scheduleCorrectionObservation(
                    rawASR: update.rawASR,
                    modelOut: update.text,
                    source: "dictation_auto",
                    traceId: traceId
                )
            }
        } else if !update.text.isEmpty {
            lastTranscript = update.text
        }
    }

    private func restorePhaseAfterUtterance() {
        let pending = dictationEngine.pendingUtterances
        if stopRequested && pending == 0 {
            stopUserInputMonitor()
            phase = .idle
            statusLine = lastTranscript.isEmpty ? "空闲" : lastTranscript
            listenMode = .off
            finishBridgeSessionIfNeeded(reason: "user")
            return
        }
        if pending > 0 {
            phase = .transcribing
            statusLine = "识别中"
        } else if speaking {
            phase = .capturing
            statusLine = "说话中"
        } else {
            phase = .listening
            statusLine = listeningHint
        }
        accessibilityTrusted = inserter.isTrusted
    }

    // MARK: - Local Bridge (DSH Plugin)

    private func startLocalBridge() {
        let handlers = LocalBridgeHandlers(
            health: { [weak self] in
                guard let self else {
                    return BridgeHealthSnapshot(
                        ok: false,
                        pid: ProcessInfo.processInfo.processIdentifier,
                        phase: "idle",
                        statusLine: "",
                        modelReady: false,
                        modelPath: nil,
                        backendName: "",
                        micGranted: false,
                        activeSessionId: nil,
                        currentInputLabel: "",
                        selectedInputUID: "",
                        inputDevices: [],
                        autoPolish: false,
                        polisherConfigured: false
                    )
                }
                return self.bridgeHealthSnapshot()
            },
            startDictation: { [weak self] clientId, audioSource in
                guard let self else { return BridgeStartResult(ok: false, error: "App unavailable") }
                return await self.startBridgeDictation(clientId: clientId, audioSource: audioSource)
            },
            pushAudio: { [weak self] sessionId, samples in
                guard let self else { return BridgeActionResult(ok: false, error: "App unavailable") }
                return self.ingestBridgeAudio(sessionId: sessionId, samples: samples)
            },
            stopDictation: { [weak self] sessionId in
                guard let self else { return BridgeActionResult(ok: false, error: "App unavailable") }
                return await self.stopBridgeDictation(sessionId: sessionId)
            },
            cancelDictation: { [weak self] sessionId in
                guard let self else { return BridgeActionResult(ok: false, error: "App unavailable") }
                return await self.cancelBridgeDictation(sessionId: sessionId, reason: "cancelled")
            },
            setDevice: { [weak self] uid in
                guard let self else { return BridgeActionResult(ok: false, error: "App unavailable") }
                self.setInputDevice(uid: uid)
                return BridgeActionResult(ok: true)
            },
            openSettings: { [weak self] in
                guard let self else { return BridgeActionResult(ok: false, error: "App unavailable") }
                self.openSettingsWindowFromBridge()
                return BridgeActionResult(ok: true)
            },
            touchSession: { [weak self] sessionId in
                guard let self, self.activeBridgeSessionId == sessionId else { return }
                self.bridgeLastActivityAt = Date()
            }
        )
        do {
            try bridgeServer.start(handlers: handlers)
        } catch {
            // Non-fatal: standalone menu-bar dictation continues to work.
            NSLog("VoiceInputMac LocalBridgeServer failed to start: %@", error.localizedDescription)
        }
    }

    private func bridgeHealthSnapshot() -> BridgeHealthSnapshot {
        refreshInputDevices()
        return BridgeHealthSnapshot(
            ok: true,
            pid: ProcessInfo.processInfo.processIdentifier,
            phase: phase.rawValue,
            statusLine: statusLine,
            modelReady: modelReady,
            modelPath: modelPath,
            backendName: backendName,
            micGranted: micGranted,
            activeSessionId: activeBridgeSessionId,
            currentInputLabel: currentInputLabel,
            selectedInputUID: selectedInputUID,
            inputDevices: inputDevices.map {
                BridgeInputDevice(uid: $0.uid, name: $0.name, isDefault: $0.isDefault)
            },
            autoPolish: polisherConfig.autoPolishDictation,
            polisherConfigured: polisherConfig.isConfigured
        )
    }

    private func startBridgeDictation(clientId: String?, audioSource: String) async -> BridgeStartResult {
        if let previous = activeBridgeSessionId {
            activeBridgeSessionId = nil
            bridgeAudioFromClient = false
            await bridgeServer.broker.endSession(previous, reason: "replaced")
        }
        if isArmed {
            stopRequested = true
            capture.stop()
            dictationEngine.resetStreamingState(clearPendingCount: true)
            phase = .idle
            listenMode = .off
        }

        let sessionId = UUID().uuidString
        activeBridgeSessionId = sessionId
        bridgeAudioFromClient = (audioSource == "client")
        bridgeLastPasted = ""
        bridgeUtteranceGlue.removeAll()
        bridgeLastActivityAt = Date()
        let initialSeq = await bridgeServer.broker.beginSession(
            sessionId,
            phase: Phase.preparing.rawValue,
            statusLine: "准备中…"
        )
        startBridgeWatchdog(for: sessionId)

        listenMode = .sticky
        startListening()
        return BridgeStartResult(ok: true, sessionId: sessionId, seq: initialSeq)
    }

    private func ingestBridgeAudio(sessionId: String, samples: [Float]) -> BridgeActionResult {
        guard activeBridgeSessionId == sessionId, bridgeAudioFromClient, !stopRequested else {
            return BridgeActionResult(ok: false, error: "Session not accepting client audio")
        }
        bridgeLastActivityAt = Date()
        guard !samples.isEmpty, phase != .preparing else {
            return BridgeActionResult(ok: true)
        }
        pipeline.process(samples) { [weak self] snapshot in
            Task { @MainActor in
                self?.applyAudio(snapshot)
            }
        }
        return BridgeActionResult(ok: true)
    }

    private func stopBridgeDictation(sessionId: String) async -> BridgeActionResult {
        guard activeBridgeSessionId == sessionId else {
            return BridgeActionResult(ok: true)
        }
        bridgeLastActivityAt = Date()
        listenMode = .off
        stopListening()
        return BridgeActionResult(ok: true)
    }

    private func cancelBridgeDictation(sessionId: String, reason: String) async -> BridgeActionResult {
        guard activeBridgeSessionId == sessionId else {
            return BridgeActionResult(ok: true)
        }
        bridgeWatchdogTask?.cancel()
        bridgeWatchdogTask = nil
        stopRequested = true
        capture.stop()
        dictationEngine.resetStreamingState(clearPendingCount: true)
        bridgeUtteranceGlue.removeAll()
        activeBridgeSessionId = nil
        bridgeAudioFromClient = false
        phase = .idle
        statusLine = "空闲"
        listenMode = .off
        await bridgeServer.broker.endSession(sessionId, reason: reason)
        return BridgeActionResult(ok: true)
    }

    private func enqueueBridgeBrokerOp(_ op: @escaping @Sendable () async -> Void) {
        let previous = bridgeBrokerQueue
        bridgeBrokerQueue = Task {
            await previous?.value
            await op()
        }
    }

    private func handleBridgeUtteranceUpdate(_ update: UtteranceUpdate, sessionId: String) {
        if !update.text.isEmpty, bridgeUtteranceGlue[update.utteranceId] == nil {
            bridgeUtteranceGlue[update.utteranceId] = TextCleanup.glue(
                previous: bridgeLastPasted,
                incoming: update.text
            )
        }
        let glue = bridgeUtteranceGlue[update.utteranceId] ?? ""
        enqueueBridgeBrokerOp { [bridgeServer] in
            await bridgeServer.broker.emitUtterance(
                sessionId: sessionId,
                utteranceId: update.utteranceId,
                stage: update.stage.rawValue,
                text: update.text,
                glue: glue,
                rawASR: update.rawASR,
                usedLLM: update.usedLLM
            )
        }

        if update.stage == .final {
            bridgeUtteranceGlue.removeValue(forKey: update.utteranceId)
            guard !update.text.isEmpty else { return }
            bridgeLastPasted = update.text
            lastTranscript = update.text
            let afterHotwords = HotwordDictionary.apply(update.rawASR, rules: polisherConfig.effectiveHotwordRules)
            let source = update.polishLatencyMs != nil ? "dictation_auto_bridge" : "dictation_direct_bridge"
            _ = recordPolishTraceIfEnabled(
                source: source,
                rawASR: update.rawASR,
                afterHotwords: afterHotwords,
                rawModelOut: update.rawModelOutput,
                finalText: update.text,
                usedLLM: update.usedLLM,
                guardrailRejection: update.guardrailRejection,
                latencyMs: update.polishLatencyMs,
                error: update.polishError
            )
        } else if !update.text.isEmpty {
            lastTranscript = update.text
        }
    }

    private func emitBridgePhaseIfNeeded() {
        guard let sid = activeBridgeSessionId else { return }
        let currentPhase = phase.rawValue
        let currentStatus = statusLine
        enqueueBridgeBrokerOp { [bridgeServer] in
            await bridgeServer.broker.emitPhase(sessionId: sid, phase: currentPhase, statusLine: currentStatus)
        }
    }

    private func finishBridgeSessionIfNeeded(reason: String) {
        guard let sid = activeBridgeSessionId else { return }
        activeBridgeSessionId = nil
        bridgeAudioFromClient = false
        bridgeWatchdogTask?.cancel()
        bridgeWatchdogTask = nil
        bridgeUtteranceGlue.removeAll()
        enqueueBridgeBrokerOp { [bridgeServer] in
            await bridgeServer.broker.endSession(sid, reason: reason)
        }
    }

    private func failBridgeSessionIfNeeded(message: String) {
        guard let sid = activeBridgeSessionId else { return }
        activeBridgeSessionId = nil
        bridgeAudioFromClient = false
        bridgeWatchdogTask?.cancel()
        bridgeWatchdogTask = nil
        bridgeUtteranceGlue.removeAll()
        enqueueBridgeBrokerOp { [bridgeServer] in
            await bridgeServer.broker.emitError(sessionId: sid, message: message)
            await bridgeServer.broker.endSession(sid, reason: "error")
        }
    }

    private func startBridgeWatchdog(for sessionId: String) {
        bridgeWatchdogTask?.cancel()
        bridgeWatchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard self.activeBridgeSessionId == sessionId else { return }
                if Date().timeIntervalSince(self.bridgeLastActivityAt) > Self.bridgeIdleTimeout {
                    _ = await self.cancelBridgeDictation(sessionId: sessionId, reason: "timeout")
                    return
                }
            }
        }
    }

    private func openSettingsWindowFromBridge() {
        openSettings()
        if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            _ = NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }
}
