import Foundation
import TranscribeKit

public final class Transcriber: @unchecked Sendable {
    #if os(iOS)
    public static let defaultPreferCPUOnly = true
    #else
    public static let defaultPreferCPUOnly = false
    #endif

    private let preferCPUOnly: Bool
    private let lock = NSLock()
    private var model: Model?
    private var session: Session?
    private var currentModelPath: String?
    private var currentBackendName: String = ""
    private var supportsITN: Bool = false

    public var modelPath: String? {
        lock.lock()
        defer { lock.unlock() }
        return currentModelPath
    }

    public var backendName: String {
        lock.lock()
        defer { lock.unlock() }
        return currentBackendName
    }

    public var loaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return session != nil
    }

    public init(preferCPUOnly: Bool = Transcriber.defaultPreferCPUOnly) {
        self.preferCPUOnly = preferCPUOnly
    }

    public func load(modelURL: URL) throws {
        lock.lock()
        defer { lock.unlock() }

        let path = modelURL.path
        if currentModelPath == path, session != nil {
            return
        }
        try loadLocked(path: path, forceCPUAccel: preferCPUOnly)
    }

    public func transcribe(_ pcm: [Float]) throws -> String {
        lock.lock()
        defer { lock.unlock() }

        guard let activeSession = session else {
            throw TranscriberError.notLoaded
        }
        guard !pcm.isEmpty else { return "" }

        let runOpts = RunOptions(itn: supportsITN ? .on : .default, language: nil)
        do {
            let transcript = try activeSession.run(pcm, options: runOpts)
            return TextCleanup.transcript(transcript.text)
        } catch let err as TranscribeError {
            // If a GPU backend failed (e.g. Metal rejected in iOS background), reload on
            // CPU+Accelerate and retry once per transcribe.h contract.
            if case .backend = err, let path = currentModelPath, currentBackendName != "cpu" {
                try loadLocked(path: path, forceCPUAccel: true)
                if let retrySession = session {
                    do {
                        let retryOpts = RunOptions(itn: supportsITN ? .on : .default, language: nil)
                        let transcript = try retrySession.run(pcm, options: retryOpts)
                        return TextCleanup.transcript(transcript.text)
                    } catch let retryErr as TranscribeError {
                        throw TranscriberError.inferenceFailed(Self.describe(retryErr))
                    }
                }
            }
            throw TranscriberError.inferenceFailed(Self.describe(err))
        }
    }

    public func unload() {
        lock.lock()
        defer { lock.unlock() }
        session = nil
        model = nil
        currentModelPath = nil
        currentBackendName = ""
    }

    private func loadLocked(path: String, forceCPUAccel: Bool) throws {
        session = nil
        model = nil
        currentModelPath = nil
        currentBackendName = ""

        // On iOS, the host app runs ASR while in the background for the custom keyboard,
        // where Apple forbids Metal GPU command buffers. `cpuAccel` uses CPU + Accelerate/AMX.
        let backend: Backend = forceCPUAccel ? .cpuAccel : .auto
        let loadedModel: Model
        do {
            loadedModel = try Model(path: path, options: ModelOptions(backend: backend))
        } catch let err as TranscribeError {
            throw TranscriberError.inferenceFailed(Self.describe(err))
        }

        let threads: Int32 = forceCPUAccel
            ? Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
            : 0
        let loadedSession: Session
        do {
            loadedSession = try loadedModel.session(SessionOptions(nThreads: threads))
        } catch let err as TranscribeError {
            throw TranscriberError.inferenceFailed(Self.describe(err))
        }

        self.model = loadedModel
        self.session = loadedSession
        self.currentModelPath = path
        self.currentBackendName = loadedModel.backend
        self.supportsITN = loadedModel.supports(.itn)
    }

    private static func describe(_ error: TranscribeError) -> String {
        switch error {
        case .invalidArgument(let m),
             .notImplemented(let m),
             .modelFileNotFound(let m),
             .modelLoad(let m),
             .outOfMemory(let m),
             .backend(let m),
             .unsupported(let m),
             .badStructSize(let m),
             .inputTooLong(let m),
             .versionMismatch(let m),
             .busy(let m):
            return m
        case .aborted(let m, _), .outputTruncated(let m, _):
            return m
        case .other(let status, let m):
            return "status=\(status) \(m)"
        }
    }
}

public enum TranscriberError: Error, LocalizedError {
    case notLoaded
    case modelMissing
    case inferenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notLoaded: return "模型尚未加载"
        case .modelMissing: return "找不到识别模型"
        case .inferenceFailed(let detail): return "ASR 推理异常：\(detail)"
        }
    }
}
