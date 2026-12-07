#if os(macOS)
import Foundation
import Network
import Security
import VoiceInputShared

public struct BridgeDiscoveryInfo: Codable, Equatable, Sendable {
    public let port: UInt16
    public let token: String
    public let pid: Int32
    public let version: Int
    public let startedAt: String

    public init(port: UInt16, token: String, pid: Int32, version: Int = 1, startedAt: String) {
        self.port = port
        self.token = token
        self.pid = pid
        self.version = version
        self.startedAt = startedAt
    }
}

public struct BridgeInputDevice: Codable, Equatable, Sendable {
    public let uid: String
    public let name: String
    public let isDefault: Bool

    public init(uid: String, name: String, isDefault: Bool) {
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
    }
}

public struct BridgeHealthSnapshot: Codable, Equatable, Sendable {
    public let ok: Bool
    public let pid: Int32
    public let phase: String
    public let statusLine: String
    public let modelReady: Bool
    public let modelPath: String?
    public let backendName: String
    public let micGranted: Bool
    public let activeSessionId: String?
    public let currentInputLabel: String
    public let selectedInputUID: String
    public let inputDevices: [BridgeInputDevice]
    public let autoPolish: Bool
    public let polisherConfigured: Bool

    public init(
        ok: Bool = true,
        pid: Int32,
        phase: String,
        statusLine: String,
        modelReady: Bool,
        modelPath: String?,
        backendName: String,
        micGranted: Bool,
        activeSessionId: String?,
        currentInputLabel: String,
        selectedInputUID: String,
        inputDevices: [BridgeInputDevice],
        autoPolish: Bool,
        polisherConfigured: Bool
    ) {
        self.ok = ok
        self.pid = pid
        self.phase = phase
        self.statusLine = statusLine
        self.modelReady = modelReady
        self.modelPath = modelPath
        self.backendName = backendName
        self.micGranted = micGranted
        self.activeSessionId = activeSessionId
        self.currentInputLabel = currentInputLabel
        self.selectedInputUID = selectedInputUID
        self.inputDevices = inputDevices
        self.autoPolish = autoPolish
        self.polisherConfigured = polisherConfigured
    }
}

public struct BridgeEvent: Codable, Equatable, Sendable {
    public let seq: Int64
    public let type: String
    public let sessionId: String
    public let utteranceId: String?
    public let stage: String?
    public let text: String?
    public let glue: String?
    public let rawASR: String?
    public let usedLLM: Bool?
    public let phase: String?
    public let statusLine: String?
    public let message: String?
    public let reason: String?

    public init(
        seq: Int64,
        type: String,
        sessionId: String,
        utteranceId: String? = nil,
        stage: String? = nil,
        text: String? = nil,
        glue: String? = nil,
        rawASR: String? = nil,
        usedLLM: Bool? = nil,
        phase: String? = nil,
        statusLine: String? = nil,
        message: String? = nil,
        reason: String? = nil
    ) {
        self.seq = seq
        self.type = type
        self.sessionId = sessionId
        self.utteranceId = utteranceId
        self.stage = stage
        self.text = text
        self.glue = glue
        self.rawASR = rawASR
        self.usedLLM = usedLLM
        self.phase = phase
        self.statusLine = statusLine
        self.message = message
        self.reason = reason
    }
}

public struct BridgePollResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let sessionId: String
    public let active: Bool
    public let seq: Int64
    public let phase: String
    public let statusLine: String
    public let level: Float
    public let events: [BridgeEvent]

    public init(
        ok: Bool = true,
        sessionId: String,
        active: Bool,
        seq: Int64,
        phase: String,
        statusLine: String,
        level: Float,
        events: [BridgeEvent]
    ) {
        self.ok = ok
        self.sessionId = sessionId
        self.active = active
        self.seq = seq
        self.phase = phase
        self.statusLine = statusLine
        self.level = level
        self.events = events
    }
}

public struct BridgeStartResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let sessionId: String?
    public let seq: Int64?
    public let error: String?

    public init(ok: Bool, sessionId: String? = nil, seq: Int64? = nil, error: String? = nil) {
        self.ok = ok
        self.sessionId = sessionId
        self.seq = seq
        self.error = error
    }
}

public struct BridgeActionResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: String?

    public init(ok: Bool, error: String? = nil) {
        self.ok = ok
        self.error = error
    }
}

public struct LocalBridgeHandlers: Sendable {
    public var health: @MainActor @Sendable () -> BridgeHealthSnapshot
    public var startDictation: @MainActor @Sendable (_ clientId: String?, _ audioSource: String) async -> BridgeStartResult
    public var pushAudio: @MainActor @Sendable (_ sessionId: String, _ samples: [Float]) -> BridgeActionResult
    public var stopDictation: @MainActor @Sendable (_ sessionId: String) async -> BridgeActionResult
    public var cancelDictation: @MainActor @Sendable (_ sessionId: String) async -> BridgeActionResult
    public var setDevice: @MainActor @Sendable (_ uid: String) -> BridgeActionResult
    public var openSettings: @MainActor @Sendable () -> BridgeActionResult
    public var touchSession: @MainActor @Sendable (_ sessionId: String) -> Void

    public init(
        health: @escaping @MainActor @Sendable () -> BridgeHealthSnapshot,
        startDictation: @escaping @MainActor @Sendable (_ clientId: String?, _ audioSource: String) async -> BridgeStartResult,
        pushAudio: @escaping @MainActor @Sendable (_ sessionId: String, _ samples: [Float]) -> BridgeActionResult = { _, _ in BridgeActionResult(ok: true) },
        stopDictation: @escaping @MainActor @Sendable (_ sessionId: String) async -> BridgeActionResult,
        cancelDictation: @escaping @MainActor @Sendable (_ sessionId: String) async -> BridgeActionResult,
        setDevice: @escaping @MainActor @Sendable (_ uid: String) -> BridgeActionResult,
        openSettings: @escaping @MainActor @Sendable () -> BridgeActionResult,
        touchSession: @escaping @MainActor @Sendable (_ sessionId: String) -> Void = { _ in }
    ) {
        self.health = health
        self.startDictation = startDictation
        self.pushAudio = pushAudio
        self.stopDictation = stopDictation
        self.cancelDictation = cancelDictation
        self.setDevice = setDevice
        self.openSettings = openSettings
        self.touchSession = touchSession
    }
}

/// Thread-safe event buffer and long-poll coordinator for bridge dictation sessions.
public actor BridgeEventBroker {
    private struct Waiter {
        let id: UUID
        let sessionId: String
        let after: Int64
        let continuation: CheckedContinuation<Void, Never>
    }

    private var seq: Int64 = 0
    private var events: [BridgeEvent] = []
    private var activeSessionId: String?
    private var phase: String = "idle"
    private var statusLine: String = "空闲"
    private var level: Float = 0
    private var lastLevelWakeAt: Date = .distantPast
    private var waiters: [Waiter] = []
    private let maxBufferedEvents = 256

    public init() {}

    public func beginSession(_ sessionId: String, phase: String, statusLine: String) -> Int64 {
        activeSessionId = sessionId
        self.phase = phase
        self.statusLine = statusLine
        self.level = 0
        // Keep only events from the new session to bound memory.
        events.removeAll(keepingCapacity: true)
        return seq
    }

    public func endSession(_ sessionId: String, reason: String) {
        guard activeSessionId == sessionId else { return }
        activeSessionId = nil
        level = 0
        phase = "idle"
        let event = nextEvent(type: "stopped", sessionId: sessionId, reason: reason)
        append(event)
        wakeWaiters(for: sessionId)
    }

    public func emitUtterance(
        sessionId: String,
        utteranceId: String,
        stage: String,
        text: String,
        glue: String,
        rawASR: String,
        usedLLM: Bool
    ) {
        let event = nextEvent(
            type: "utterance",
            sessionId: sessionId,
            utteranceId: utteranceId,
            stage: stage,
            text: text,
            glue: glue,
            rawASR: rawASR,
            usedLLM: usedLLM
        )
        append(event)
        wakeWaiters(for: sessionId)
    }

    public func emitPhase(sessionId: String, phase: String, statusLine: String) {
        let changed = self.phase != phase || self.statusLine != statusLine
        self.phase = phase
        self.statusLine = statusLine
        guard changed else { return }
        let event = nextEvent(type: "phase", sessionId: sessionId, phase: phase, statusLine: statusLine)
        append(event)
        wakeWaiters(for: sessionId)
    }

    public func emitError(sessionId: String, message: String) {
        let event = nextEvent(type: "error", sessionId: sessionId, message: message)
        append(event)
        wakeWaiters(for: sessionId)
    }

    public func updateLevel(sessionId: String, level: Float) {
        guard activeSessionId == sessionId else { return }
        self.level = level
        let now = Date()
        if now.timeIntervalSince(lastLevelWakeAt) >= 0.11 {
            lastLevelWakeAt = now
            wakeWaiters(for: sessionId)
        }
    }

    public func shutdown() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume()
        }
    }

    public func poll(sessionId: String, after: Int64, waitMs: Int) async -> BridgePollResponse {
        let immediate = events.filter { $0.sessionId == sessionId && $0.seq > after }
        if !immediate.isEmpty || activeSessionId != sessionId {
            return snapshot(sessionId: sessionId, events: immediate)
        }

        let clampedMs = min(max(waitMs, 50), 25_000)
        let waiterId = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(clampedMs) * 1_000_000)
            await self?.cancelWaiter(id: waiterId)
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // Re-check before parking in case state changed before suspension.
            let ready = events.contains { $0.sessionId == sessionId && $0.seq > after }
            if ready || activeSessionId != sessionId {
                continuation.resume()
                return
            }
            waiters.append(Waiter(id: waiterId, sessionId: sessionId, after: after, continuation: continuation))
        }
        timeoutTask.cancel()

        let matched = events.filter { $0.sessionId == sessionId && $0.seq > after }
        return snapshot(sessionId: sessionId, events: matched)
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume()
    }

    private func wakeWaiters(for sessionId: String) {
        var remaining: [Waiter] = []
        var toResume: [Waiter] = []
        for waiter in waiters {
            if waiter.sessionId == sessionId {
                toResume.append(waiter)
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
        for waiter in toResume {
            waiter.continuation.resume()
        }
    }

    private func nextEvent(
        type: String,
        sessionId: String,
        utteranceId: String? = nil,
        stage: String? = nil,
        text: String? = nil,
        glue: String? = nil,
        rawASR: String? = nil,
        usedLLM: Bool? = nil,
        phase: String? = nil,
        statusLine: String? = nil,
        message: String? = nil,
        reason: String? = nil
    ) -> BridgeEvent {
        seq += 1
        return BridgeEvent(
            seq: seq,
            type: type,
            sessionId: sessionId,
            utteranceId: utteranceId,
            stage: stage,
            text: text,
            glue: glue,
            rawASR: rawASR,
            usedLLM: usedLLM,
            phase: phase,
            statusLine: statusLine,
            message: message,
            reason: reason
        )
    }

    private func append(_ event: BridgeEvent) {
        events.append(event)
        if events.count > maxBufferedEvents {
            events.removeFirst(events.count - maxBufferedEvents)
        }
    }

    private func snapshot(sessionId: String, events: [BridgeEvent]) -> BridgePollResponse {
        BridgePollResponse(
            ok: true,
            sessionId: sessionId,
            active: activeSessionId == sessionId,
            seq: events.last?.seq ?? seq,
            phase: phase,
            statusLine: statusLine,
            level: level,
            events: events
        )
    }
}

/// Loopback-only HTTP/1.1 bridge server allowing local plugins (such as DSH)
/// to drive VoiceInputMac dictation without clipboard or Accessibility paste.
public final class LocalBridgeServer: @unchecked Sendable {
    public static var defaultDiscoveryURL: URL {
        PlatformPaths.defaultHomeDirectory
            .appendingPathComponent("Library/Application Support/VoiceInputMac/bridge.json", isDirectory: false)
    }

    public let broker = BridgeEventBroker()
    public let discoveryURL: URL

    private let queue = DispatchQueue(label: "voice.input.bridge.server", qos: .userInitiated)
    private let token: String
    private var listener: NWListener?
    private var handlers: LocalBridgeHandlers?
    private var boundPort: UInt16?
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        return enc
    }()

    public init(discoveryURL: URL = LocalBridgeServer.defaultDiscoveryURL) {
        self.discoveryURL = discoveryURL
        self.token = Self.generateToken()
    }

    public var currentPort: UInt16? {
        queue.sync { boundPort }
    }

    public var authToken: String { token }

    public func start(handlers: LocalBridgeHandlers) throws {
        stop()
        self.handlers = handlers

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)

        let listener = try NWListener(using: parameters)
        self.listener = listener

        let readySemaphore = DispatchSemaphore(value: 0)
        var startError: Error?
        var signaled = false

        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let port = listener.port?.rawValue {
                    self.boundPort = port
                    self.writeDiscoveryFile(port: port)
                }
                if !signaled {
                    signaled = true
                    readySemaphore.signal()
                }
            case .failed(let error):
                startError = error
                if !signaled {
                    signaled = true
                    readySemaphore.signal()
                }
            case .cancelled:
                if !signaled {
                    signaled = true
                    readySemaphore.signal()
                }
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        listener.start(queue: queue)
        _ = readySemaphore.wait(timeout: .now() + 3.0)
        if let startError {
            stop()
            throw startError
        }
    }

    public func stop() {
        let activeListener = queue.sync { () -> NWListener? in
            let l = listener
            listener = nil
            boundPort = nil
            return l
        }
        activeListener?.cancel()
        removeDiscoveryFileIfOwned()
        Task { await broker.shutdown() }
    }

    private func handleConnection(_ connection: NWConnection) {
        // Defensive check: strictly allow IPv4/IPv6 loopback peers only.
        if case .hostPort(let host, _) = connection.endpoint {
            switch host {
            case .ipv4(let addr) where addr == .loopback:
                break
            case .ipv6(let addr) where addr == .loopback:
                break
            default:
                connection.cancel()
                return
            }
        }

        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        let maxRequestBytes = 524_288
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }
            if accumulated.count > maxRequestBytes {
                self.sendResponse(connection, status: 413, reason: "Payload Too Large", body: self.encodeJSON(BridgeActionResult(ok: false, error: "Request too large")))
                return
            }

            if let parsed = Self.parseHTTPRequest(accumulated) {
                Task { [weak self] in
                    guard let self else {
                        connection.cancel()
                        return
                    }
                    let (status, reason, body) = await self.route(parsed)
                    self.sendResponse(connection, status: status, reason: reason, body: body)
                }
                return
            }

            if isComplete {
                self.sendResponse(connection, status: 400, reason: "Bad Request", body: self.encodeJSON(BridgeActionResult(ok: false, error: "Incomplete HTTP request")))
                return
            }

            self.receiveHTTPRequest(on: connection, buffer: accumulated)
        }
    }

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let body: Data
    }

    private static func parseHTTPRequest(_ data: Data) -> ParsedHTTPRequest? {
        let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let headerEnd = data.range(of: delimiter) else { return nil }
        guard let headerText = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerEnd.upperBound
        guard data.count >= bodyStart + contentLength else { return nil }
        let body = data[bodyStart..<(bodyStart + contentLength)]

        let components = URLComponents(string: "http://127.0.0.1" + rawTarget)
        let path = components?.path ?? rawTarget
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }

        return ParsedHTTPRequest(
            method: method,
            path: path,
            query: query,
            headers: headers,
            body: Data(body)
        )
    }

    private func route(_ req: ParsedHTTPRequest) async -> (Int, String, Data) {
        guard isAuthorized(req.headers) else {
            return (401, "Unauthorized", encodeJSON(BridgeActionResult(ok: false, error: "Unauthorized")))
        }
        guard let handlers else {
            return (503, "Service Unavailable", encodeJSON(BridgeActionResult(ok: false, error: "Bridge not ready")))
        }

        switch (req.method, req.path) {
        case ("GET", "/v1/health"):
            let snapshot = await handlers.health()
            return (200, "OK", encodeJSON(snapshot))

        case ("POST", "/v1/dictation/start"):
            let payload = decodeJSON(StartBody.self, from: req.body)
            let source = payload?.audioSource ?? "mac"
            let result = await handlers.startDictation(payload?.clientId, source)
            return (result.ok ? 200 : 400, result.ok ? "OK" : "Bad Request", encodeJSON(result))

        case ("POST", "/v1/dictation/audio"):
            guard let payload = decodeJSON(AudioBody.self, from: req.body), !payload.sessionId.isEmpty else {
                return (400, "Bad Request", encodeJSON(BridgeActionResult(ok: false, error: "Missing sessionId")))
            }
            guard let samples = Self.decodePCM16Base64(payload.pcm16Base64) else {
                return (400, "Bad Request", encodeJSON(BridgeActionResult(ok: false, error: "Invalid pcm16Base64")))
            }
            await handlers.touchSession(payload.sessionId)
            let result = await handlers.pushAudio(payload.sessionId, samples)
            return (result.ok ? 200 : 400, result.ok ? "OK" : "Bad Request", encodeJSON(result))

        case ("POST", "/v1/dictation/stop"):
            guard let payload = decodeJSON(SessionBody.self, from: req.body), !payload.sessionId.isEmpty else {
                return (400, "Bad Request", encodeJSON(BridgeActionResult(ok: false, error: "Missing sessionId")))
            }
            let result = await handlers.stopDictation(payload.sessionId)
            return (result.ok ? 200 : 400, result.ok ? "OK" : "Bad Request", encodeJSON(result))

        case ("POST", "/v1/dictation/cancel"):
            guard let payload = decodeJSON(SessionBody.self, from: req.body), !payload.sessionId.isEmpty else {
                return (400, "Bad Request", encodeJSON(BridgeActionResult(ok: false, error: "Missing sessionId")))
            }
            let result = await handlers.cancelDictation(payload.sessionId)
            return (result.ok ? 200 : 400, result.ok ? "OK" : "Bad Request", encodeJSON(result))

        case ("GET", "/v1/events"):
            guard let sessionId = req.query["sessionId"], !sessionId.isEmpty else {
                return (400, "Bad Request", encodeJSON(BridgeActionResult(ok: false, error: "Missing sessionId")))
            }
            let after = Int64(req.query["after"] ?? "0") ?? 0
            let waitMs = Int(req.query["waitMs"] ?? "15000") ?? 15_000
            await handlers.touchSession(sessionId)
            let response = await broker.poll(sessionId: sessionId, after: after, waitMs: waitMs)
            return (200, "OK", encodeJSON(response))

        case ("POST", "/v1/device"):
            let payload = decodeJSON(DeviceBody.self, from: req.body)
            let result = await handlers.setDevice(payload?.uid ?? "")
            return (result.ok ? 200 : 400, result.ok ? "OK" : "Bad Request", encodeJSON(result))

        case ("POST", "/v1/settings/open"):
            let result = await handlers.openSettings()
            return (result.ok ? 200 : 400, result.ok ? "OK" : "Bad Request", encodeJSON(result))

        default:
            return (404, "Not Found", encodeJSON(BridgeActionResult(ok: false, error: "Not found")))
        }
    }

    private struct StartBody: Decodable {
        let clientId: String?
        let audioSource: String?
    }
    private struct AudioBody: Decodable {
        let sessionId: String
        let pcm16Base64: String
    }
    private struct SessionBody: Decodable { let sessionId: String }
    private struct DeviceBody: Decodable { let uid: String }

    public static func decodePCM16Base64(_ base64: String) -> [Float]? {
        guard let raw = Data(base64Encoded: base64) else { return nil }
        let sampleCount = raw.count / 2
        if sampleCount == 0 { return [] }
        var out = [Float](repeating: 0, count: sampleCount)
        raw.withUnsafeBytes { buffer in
            let bytes = buffer.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                out[i] = Float(sample) / 32768.0
            }
        }
        return out
    }

    private func isAuthorized(_ headers: [String: String]) -> Bool {
        if let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer ") {
            let provided = String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            return Self.constantTimeEquals(provided, token)
        }
        if let direct = headers["x-bridge-token"] {
            return Self.constantTimeEquals(direct, token)
        }
        return false
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    private func sendResponse(_ connection: NWConnection, status: Int, reason: String, body: Data) {
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func encodeJSON<T: Encodable>(_ value: T) -> Data {
        (try? encoder.encode(value)) ?? Data("{\"ok\":false}".utf8)
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        guard !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func writeDiscoveryFile(port: UInt16) {
        let info = BridgeDiscoveryInfo(
            port: port,
            token: token,
            pid: ProcessInfo.processInfo.processIdentifier,
            version: 1,
            startedAt: ISO8601DateFormatter().string(from: Date())
        )
        guard let data = try? encoder.encode(info) else { return }
        let dir = discoveryURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tempURL = dir.appendingPathComponent("bridge.\(ProcessInfo.processInfo.processIdentifier).tmp")
        do {
            try data.write(to: tempURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            _ = try? FileManager.default.removeItem(at: discoveryURL)
            try FileManager.default.moveItem(at: tempURL, to: discoveryURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    private func removeDiscoveryFileIfOwned() {
        guard let data = try? Data(contentsOf: discoveryURL),
              let info = try? JSONDecoder().decode(BridgeDiscoveryInfo.self, from: data),
              info.pid == ProcessInfo.processInfo.processIdentifier else {
            return
        }
        try? FileManager.default.removeItem(at: discoveryURL)
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
#endif
