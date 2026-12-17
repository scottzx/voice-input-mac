import Foundation

public enum VoiceInputAppGroup {
    public static let suiteName = "group.work.1agents.VoiceInput"
    public static let urlScheme = "voiceinput"

    public static var containerURL: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    public static var modelsDirectoryURL: URL {
        containerURL.appendingPathComponent("models", isDirectory: true)
    }

    public static var ipcDirectoryURL: URL {
        containerURL.appendingPathComponent("ipc", isDirectory: true)
    }

    public static var statusFileURL: URL {
        ipcDirectoryURL.appendingPathComponent("status.json")
    }

    public static var resultFileURL: URL {
        ipcDirectoryURL.appendingPathComponent("result.json")
    }

    public static var resultsQueueFileURL: URL {
        ipcDirectoryURL.appendingPathComponent("results.json")
    }

    public static var consumedResultCursorFileURL: URL {
        ipcDirectoryURL.appendingPathComponent("consumed_result_cursor.txt")
    }

    public static var commandFileURL: URL {
        ipcDirectoryURL.appendingPathComponent("command.json")
    }

    public static var consumedCommandCursorFileURL: URL {
        ipcDirectoryURL.appendingPathComponent("consumed_command_cursor.txt")
    }

    public static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }
}

public enum VoiceAudioLevel {
    /// Maps linear 16 kHz PCM RMS to a perceptual 0...1 level using a dB curve
    /// (-48 dB ambient floor -> 0.0, -16 dB clear speech -> 1.0).
    public static func normalize(rms: Float) -> Float {
        guard rms > 0.0001 else { return 0 }
        let db = 20 * log10(rms)
        let minDB: Float = -48
        let maxDB: Float = -16
        let normalized = (db - minDB) / (maxDB - minDB)
        return min(1, max(0, normalized))
    }
}

public enum VoiceSessionState: String, Codable, Equatable, Sendable {
    case inactive
    case preparing
    case ready
    case listening
    case capturing
    case transcribing
    case polishing
    case error

    public var shortLabel: String {
        switch self {
        case .inactive: return "点击开始语音"
        case .preparing: return "正在加载模型…"
        case .ready: return "轻点说话"
        case .listening: return "聆听中…"
        case .capturing: return "说话中…"
        case .transcribing: return "识别中…"
        case .polishing: return "润色中…"
        case .error: return "出错了，轻点重试"
        }
    }

    public var isBusy: Bool {
        switch self {
        case .preparing, .listening, .capturing, .transcribing, .polishing:
            return true
        case .inactive, .ready, .error:
            return false
        }
    }
}

public struct VoiceIPCCommand: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case startDictation
        case stopDictation
        case stopSession
        case setPolishEnabled
        case keyboardAppeared
        case keyboardDismissed
    }

    public var id: String
    public var action: Action
    public var boolValue: Bool?
    public var timestamp: Date

    public init(
        id: String = UUID().uuidString,
        action: Action,
        boolValue: Bool? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.action = action
        self.boolValue = boolValue
        self.timestamp = timestamp
    }
}

public struct VoiceIPCStatusSnapshot: Codable, Equatable, Sendable {
    public var sessionActive: Bool
    public var state: VoiceSessionState
    public var audioLevel: Float
    public var statusText: String
    public var livePreviewText: String?
    public var polishEnabled: Bool
    public var modelsReady: Bool
    public var errorMessage: String?
    public var updatedAt: Date

    public init(
        sessionActive: Bool = false,
        state: VoiceSessionState = .inactive,
        audioLevel: Float = 0,
        statusText: String = VoiceSessionState.inactive.shortLabel,
        livePreviewText: String? = nil,
        polishEnabled: Bool = true,
        modelsReady: Bool = false,
        errorMessage: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.sessionActive = sessionActive
        self.state = state
        self.audioLevel = audioLevel
        self.statusText = statusText
        self.livePreviewText = livePreviewText
        self.polishEnabled = polishEnabled
        self.modelsReady = modelsReady
        self.errorMessage = errorMessage
        self.updatedAt = updatedAt
    }

    /// Considers a background audio session alive if refreshed by the host heartbeat within `maxAge`.
    public func isSessionFresh(now: Date = Date(), maxAge: TimeInterval = 40) -> Bool {
        sessionActive && now.timeIntervalSince(updatedAt) <= maxAge
    }
}

public struct VoiceIPCResult: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Equatable, Sendable {
        /// Real-time streaming partial while the user is still speaking (updates inline marked text).
        case partial
        /// Immediate raw ASR commit on utterance end (stays marked while LLM polishes in-place).
        case draft
        /// Final utterance result (polished or unpolished); commits inline marked text.
        case final
    }

    public var id: String
    public var utteranceId: String
    public var stage: Stage
    public var rawASR: String
    public var finalText: String
    public var usedLLM: Bool
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        utteranceId: String = UUID().uuidString,
        stage: Stage = .final,
        rawASR: String,
        finalText: String,
        usedLLM: Bool,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.utteranceId = utteranceId
        self.stage = stage
        self.rawASR = rawASR
        self.finalText = finalText
        self.usedLLM = usedLLM
        self.createdAt = createdAt
    }
}

public enum VoiceDarwinNotification {
    public static let command = "work.1agents.VoiceInput.ipc.command"
    public static let status = "work.1agents.VoiceInput.ipc.status"
    public static let result = "work.1agents.VoiceInput.ipc.result"
}

/// Lightweight Darwin notification observer/poster safe for both App and Keyboard Extension.
public final class DarwinNotificationBridge {
    private var callbacks: [String: () -> Void] = [:]
    private let lock = NSLock()

    public init() {}

    deinit {
        stopAll()
    }

    public static func post(_ name: String) {
        let cfName = CFNotificationName(name as CFString)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            cfName,
            nil,
            nil,
            true
        )
    }

    public func observe(_ name: String, handler: @escaping () -> Void) {
        lock.lock()
        let alreadyRegistered = callbacks[name] != nil
        callbacks[name] = handler
        lock.unlock()

        guard !alreadyRegistered else { return }
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observer,
            { _, observerPtr, cfName, _, _ in
                guard let observerPtr, let cfName else { return }
                let bridge = Unmanaged<DarwinNotificationBridge>.fromOpaque(observerPtr).takeUnretainedValue()
                let key = cfName.rawValue as String
                bridge.dispatch(name: key)
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    public func stopAll() {
        lock.lock()
        callbacks.removeAll()
        lock.unlock()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), observer)
    }

    private func dispatch(name: String) {
        lock.lock()
        let handler = callbacks[name]
        lock.unlock()
        if let handler {
            DispatchQueue.main.async(execute: handler)
        }
    }
}

/// Atomic App Group JSON IPC store shared between the container app and keyboard extension.
public final class VoiceIPCStore: @unchecked Sendable {
    public static let shared = VoiceIPCStore()

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private static let pendingWakeTimestampKey = "ipc.pendingWakeRequestedAt"
    private static let maxQueuedResults = 48
    private let queueLock = NSLock()
    private var cachedConsumedResultId: String?
    private var cachedConsumedCommandId: String?

    public init() {}

    public func markWakeRequested(now: Date = Date()) {
        VoiceInputAppGroup.sharedDefaults.set(now.timeIntervalSince1970, forKey: Self.pendingWakeTimestampKey)
    }

    public func consumePendingWakeRequest(now: Date = Date(), maxAge: TimeInterval = 20) -> Bool {
        let defaults = VoiceInputAppGroup.sharedDefaults
        let ts = defaults.double(forKey: Self.pendingWakeTimestampKey)
        guard ts > 0 else { return false }
        defaults.removeObject(forKey: Self.pendingWakeTimestampKey)
        return now.timeIntervalSince1970 - ts <= maxAge
    }

    public func writeStatus(_ status: VoiceIPCStatusSnapshot, notify: Bool = true) {
        write(status, to: VoiceInputAppGroup.statusFileURL)
        if notify {
            DarwinNotificationBridge.post(VoiceDarwinNotification.status)
        }
    }

    public func readStatus() -> VoiceIPCStatusSnapshot {
        read(VoiceIPCStatusSnapshot.self, from: VoiceInputAppGroup.statusFileURL) ?? VoiceIPCStatusSnapshot()
    }

    public func markSessionInactiveIfUnchanged(expectedUpdatedAt: Date) {
        queueLock.lock()
        defer { queueLock.unlock() }
        let current = readStatus()
        guard current.sessionActive, current.updatedAt <= expectedUpdatedAt else { return }
        let inactive = VoiceIPCStatusSnapshot(
            sessionActive: false,
            state: .inactive,
            audioLevel: 0,
            statusText: VoiceSessionState.inactive.shortLabel,
            livePreviewText: nil,
            polishEnabled: current.polishEnabled,
            modelsReady: current.modelsReady,
            errorMessage: nil,
            updatedAt: Date()
        )
        write(inactive, to: VoiceInputAppGroup.statusFileURL)
    }

    public func isCommandConsumed(_ commandId: String) -> Bool {
        queueLock.lock()
        defer { queueLock.unlock() }
        return readCursor(from: VoiceInputAppGroup.consumedCommandCursorFileURL) == commandId
    }

    public func writeResult(_ result: VoiceIPCResult, notify: Bool = true) {
        queueLock.lock()
        var queue = read([VoiceIPCResult].self, from: VoiceInputAppGroup.resultsQueueFileURL) ?? []
        queue.append(result)
        if queue.count > Self.maxQueuedResults {
            queue = Array(queue.suffix(Self.maxQueuedResults))
        }
        write(queue, to: VoiceInputAppGroup.resultsQueueFileURL)
        write(result, to: VoiceInputAppGroup.resultFileURL)
        queueLock.unlock()
        if notify {
            DarwinNotificationBridge.post(VoiceDarwinNotification.result)
        }
    }

    public func consumePendingResults(maxAge: TimeInterval = 20) -> [VoiceIPCResult] {
        queueLock.lock()
        defer { queueLock.unlock() }
        guard let queue = read([VoiceIPCResult].self, from: VoiceInputAppGroup.resultsQueueFileURL),
              !queue.isEmpty,
              let newest = queue.last else {
            return []
        }

        let lastId = readCursor(from: VoiceInputAppGroup.consumedResultCursorFileURL) ?? cachedConsumedResultId
        if lastId == newest.id {
            cachedConsumedResultId = newest.id
            return []
        }

        let candidateItems: [VoiceIPCResult]
        if let lastId, let idx = queue.lastIndex(where: { $0.id == lastId }) {
            let nextIdx = queue.index(after: idx)
            candidateItems = nextIdx < queue.endIndex ? Array(queue[nextIdx...]) : []
        } else {
            candidateItems = queue
        }

        let now = Date()
        let freshItems = candidateItems.filter { now.timeIntervalSince($0.createdAt) <= maxAge }

        cachedConsumedResultId = newest.id
        writeCursor(newest.id, to: VoiceInputAppGroup.consumedResultCursorFileURL)
        return freshItems
    }

    public func consumePendingResult() -> VoiceIPCResult? {
        consumePendingResults().last
    }

    public func sendCommand(_ command: VoiceIPCCommand) {
        write(command, to: VoiceInputAppGroup.commandFileURL)
        DarwinNotificationBridge.post(VoiceDarwinNotification.command)
    }

    public func consumePendingCommand(maxAge: TimeInterval = 15) -> VoiceIPCCommand? {
        queueLock.lock()
        defer { queueLock.unlock() }
        guard let command = read(VoiceIPCCommand.self, from: VoiceInputAppGroup.commandFileURL) else {
            return nil
        }
        let lastId = readCursor(from: VoiceInputAppGroup.consumedCommandCursorFileURL) ?? cachedConsumedCommandId
        if lastId == command.id {
            cachedConsumedCommandId = command.id
            return nil
        }
        cachedConsumedCommandId = command.id
        writeCursor(command.id, to: VoiceInputAppGroup.consumedCommandCursorFileURL)
        guard Date().timeIntervalSince(command.timestamp) <= maxAge else {
            return nil
        }
        return command
    }

    private func readCursor(from url: URL) -> String? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func writeCursor(_ id: String, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? id.write(to: url, atomically: true, encoding: .utf8)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }
}
