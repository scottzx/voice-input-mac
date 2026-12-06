import Darwin
import Foundation

public enum LlamaServerLocator {
    public static let standardPaths = [
        "/opt/homebrew/bin/llama-server",
        "/usr/local/bin/llama-server",
    ]

    public static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        includeStandardLocations: Bool = true
    ) -> URL? {
        if let override = environment["VOICE_INPUT_LLAMA_SERVER"], !override.isEmpty {
            let url = URL(fileURLWithPath: override)
            if isExecutable(url) { return url.standardizedFileURL }
        }
        if includeStandardLocations {
            for path in standardPaths {
                let url = URL(fileURLWithPath: path)
                if isExecutable(url) { return url.standardizedFileURL }
            }
        }
        let path = environment["PATH"] ?? ""
        for directory in path.split(separator: ":") {
            let url = URL(fileURLWithPath: String(directory)).appendingPathComponent("llama-server")
            if isExecutable(url) { return url.standardizedFileURL }
        }
        return nil
    }

    public static func isExecutable(_ url: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: url.path)
    }
}

public enum LocalLLMServerError: Error, Equatable, LocalizedError {
    case modelMissing
    case executableNotFound
    case invalidPort
    case launchFailed(String)
    case timedOut
    case unhealthy

    public var errorDescription: String? {
        switch self {
        case .modelMissing: return "请选择有效的本地 GGUF 润色模型（不能是 SenseVoice 等识别模型）。"
        case .executableNotFound: return "未找到 llama-server，请安装 llama.cpp 或在设置中选择可执行文件。"
        case .invalidPort: return "本地端口必须在 1–65535 之间。"
        case .launchFailed(let reason): return "llama-server 启动失败：\(reason)"
        case .timedOut: return "等待 llama-server 就绪超时，请检查模型和端口。"
        case .unhealthy: return "llama-server 健康检查失败。"
        }
    }
}

/// Owns at most one `llama-server` process. The app starts it on demand and
/// terminates it when the model changes or the app quits.
public final class LocalLLMServer: @unchecked Sendable {
    public struct Status: Equatable, Sendable {
        public let isRunning: Bool
        public let modelPath: String?
        public let port: Int?

        public init(isRunning: Bool, modelPath: String? = nil, port: Int? = nil) {
            self.isRunning = isRunning
            self.modelPath = modelPath
            self.port = port
        }

        public var description: String {
            guard isRunning, let port else { return "未运行" }
            if let modelPath {
                return "运行中 · 127.0.0.1:\(port) · \(URL(fileURLWithPath: modelPath).lastPathComponent)"
            }
            return "运行中 · 127.0.0.1:\(port)"
        }
    }

    private struct RunningServer {
        let process: Process
        let modelPath: String
        let executablePath: String
        let port: Int
    }

    private let stateQueue = DispatchQueue(label: "voice.input.local-llm.state")
    private var running: RunningServer?

    public init() {}

    public var status: Status {
        stateQueue.sync {
            guard let running, running.process.isRunning else {
                return Status(isRunning: false, modelPath: nil, port: nil)
            }
            return Status(isRunning: true, modelPath: running.modelPath, port: running.port)
        }
    }

    /// Ensures a healthy server is running and returns its actual port.
    /// If the preferred port is occupied by an unrelated process, a nearby
    /// free port is selected and returned so the caller can persist it.
    @discardableResult
    public func ensureRunning(
        modelPath: String,
        port: Int,
        executablePath: String? = nil,
        timeout: TimeInterval = 30
    ) async throws -> Int {
        let modelURL = URL(fileURLWithPath: modelPath).standardizedFileURL
        guard LocalModelCatalog.isPolishModel(modelURL) else { throw LocalLLMServerError.modelMissing }
        guard (1...65535).contains(port) else { throw LocalLLMServerError.invalidPort }
        let executableURL = try resolveExecutable(executablePath)

        let existing = stateQueue.sync { running }

        if let existing, existing.process.isRunning,
           existing.modelPath == modelURL.path,
           existing.executablePath == executableURL.path {
            do {
                try await waitForHealth(existing.process, port: existing.port, timeout: min(timeout, 10))
                return existing.port
            } catch {
                stopProcess(existing.process)
                clear(existing.process)
            }
        } else if let existing {
            stopProcess(existing.process)
            clear(existing.process)
        }

        let actualPort = PortLocator.availablePort(preferred: port) ?? port
        let process = Process()
        process.executableURL = executableURL
        process.arguments = [
            "-m", modelURL.path,
            "--host", "127.0.0.1",
            "--port", String(actualPort),
            "-ngl", "99",
            "-c", "4096",
            "--jinja",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw LocalLLMServerError.launchFailed(error.localizedDescription)
        }

        stateQueue.sync {
            running = RunningServer(
                process: process,
                modelPath: modelURL.path,
                executablePath: executableURL.path,
                port: actualPort
            )
        }

        do {
            try await waitForHealth(process, port: actualPort, timeout: timeout)
            return actualPort
        } catch {
            stopProcess(process)
            clear(process)
            throw error
        }
    }

    public func stop() {
        let existing = stateQueue.sync {
            let result = running
            running = nil
            return result
        }
        if let existing { stopProcess(existing.process) }
    }

    private func resolveExecutable(_ configuredPath: String?) throws -> URL {
        if let configuredPath, !configuredPath.isEmpty {
            let url = URL(fileURLWithPath: configuredPath).standardizedFileURL
            guard LlamaServerLocator.isExecutable(url) else { throw LocalLLMServerError.executableNotFound }
            return url
        }
        guard let url = LlamaServerLocator.locate() else { throw LocalLLMServerError.executableNotFound }
        return url
    }

    private func waitForHealth(_ process: Process, port: Int, timeout: TimeInterval) async throws {
        let url = URL(string: "http://127.0.0.1:\(port)/health")!
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !process.isRunning { throw LocalLLMServerError.launchFailed("进程提前退出") }
            var request = URLRequest(url: url)
            request.timeoutInterval = 1
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    return
                }
            } catch {
                // The server may still be loading the model; keep polling.
            }
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                throw LocalLLMServerError.unhealthy
            }
        }
        throw LocalLLMServerError.timedOut
    }

    private func clear(_ process: Process) {
        stateQueue.sync {
            if running?.process === process { running = nil }
        }
    }

    private func stopProcess(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().async { process.waitUntilExit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}

private enum PortLocator {
    static func availablePort(preferred: Int) -> Int? {
        if isAvailable(preferred) { return preferred }
        if preferred < 65535 {
            for port in (preferred + 1)...min(preferred + 50, 65535) where isAvailable(port) {
                return port
            }
        }
        return ephemeralPort()
    }

    private static func isAvailable(_ port: Int) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    private static func ephemeralPort() -> Int? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return nil }
        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &assigned) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard result == 0 else { return nil }
        return Int(UInt16(bigEndian: assigned.sin_port))
    }
}
