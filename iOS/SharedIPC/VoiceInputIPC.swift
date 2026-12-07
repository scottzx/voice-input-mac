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

    public static var commandFileURL: URL {
        ipcDirectoryURL.appendingPathComponent("command.json")
    }

    public static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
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
    public var polishEnabled: Bool
    public var modelsReady: Bool
    public var errorMessage: String?
    public var updatedAt: Date

    public init(
        sessionActive: Bool = false,
        state: VoiceSessionState = .inactive,
        audioLevel: Float = 0,
        statusText: String = VoiceSessionState.inactive.shortLabel,
        polishEnabled: Bool = true,
        modelsReady: Bool = false,
        errorMessage: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.sessionActive = sessionActive
        self.state = state
        self.audioLevel = audioLevel
        self.statusText = statusText
        self.polishEnabled = polishEnabled
        self.modelsReady = modelsReady
        self.errorMessage = errorMessage
        self.updatedAt = updatedAt
    }

    /// Considers a background audio session alive if refreshed within the last 180 seconds.
    public func isSessionFresh(now: Date = Date(), maxAge: TimeInterval = 180) -> Bool {
        sessionActive && now.timeIntervalSince(updatedAt) <= maxAge
    }
}

public struct VoiceIPCResult: Codable, Equatable, Sendable {
    public var id: String
    public var rawASR: String
    public var finalText: String
    public var usedLLM: Bool
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        rawASR: String,
        finalText: String,
        usedLLM: Bool,
        createdAt: Date = Date()
    ) {
        self.id = id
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

    private static let lastConsumedResultKey = "ipc.lastConsumedResultId"
    private static let lastConsumedCommandKey = "ipc.lastConsumedCommandId"

    public init() {}

    public func writeStatus(_ status: VoiceIPCStatusSnapshot, notify: Bool = true) {
        write(status, to: VoiceInputAppGroup.statusFileURL)
        if notify {
            DarwinNotificationBridge.post(VoiceDarwinNotification.status)
        }
    }

    public func readStatus() -> VoiceIPCStatusSnapshot {
        read(VoiceIPCStatusSnapshot.self, from: VoiceInputAppGroup.statusFileURL) ?? VoiceIPCStatusSnapshot()
    }

    public func writeResult(_ result: VoiceIPCResult, notify: Bool = true) {
        write(result, to: VoiceInputAppGroup.resultFileURL)
        if notify {
            DarwinNotificationBridge.post(VoiceDarwinNotification.result)
        }
    }

    public func consumePendingResult() -> VoiceIPCResult? {
        guard let result = read(VoiceIPCResult.self, from: VoiceInputAppGroup.resultFileURL) else {
            return nil
        }
        let defaults = VoiceInputAppGroup.sharedDefaults
        if defaults.string(forKey: Self.lastConsumedResultKey) == result.id {
            return nil
        }
        defaults.set(result.id, forKey: Self.lastConsumedResultKey)
        return result
    }

    public func sendCommand(_ command: VoiceIPCCommand) {
        write(command, to: VoiceInputAppGroup.commandFileURL)
        DarwinNotificationBridge.post(VoiceDarwinNotification.command)
    }

    public func consumePendingCommand() -> VoiceIPCCommand? {
        guard let command = read(VoiceIPCCommand.self, from: VoiceInputAppGroup.commandFileURL) else {
            return nil
        }
        let defaults = VoiceInputAppGroup.sharedDefaults
        if defaults.string(forKey: Self.lastConsumedCommandKey) == command.id {
            return nil
        }
        defaults.set(command.id, forKey: Self.lastConsumedCommandKey)
        return command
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
