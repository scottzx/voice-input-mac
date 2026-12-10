import Foundation

public struct PolishTraceRecord: Codable, Equatable, Sendable {
    public var id: String
    public var timestamp: Date
    public var source: String
    public var model: String
    public var rawASR: String
    public var afterHotwords: String
    /// Raw model output after hotwords when `usedLLM` is true; empty when the LLM was not invoked.
    public var modelOut: String
    /// Text actually inserted or intended for the user.
    public var finalText: String
    public var usedLLM: Bool
    public var guardrailRejection: String?
    public var latencyMs: Int?
    public var error: String?

    public init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        source: String,
        model: String,
        rawASR: String,
        afterHotwords: String,
        modelOut: String,
        finalText: String,
        usedLLM: Bool,
        guardrailRejection: String? = nil,
        latencyMs: Int? = nil,
        error: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.model = model
        self.rawASR = rawASR
        self.afterHotwords = afterHotwords
        self.modelOut = modelOut
        self.finalText = finalText
        self.usedLLM = usedLLM
        self.guardrailRejection = guardrailRejection
        self.latencyMs = latencyMs
        self.error = error
    }
}

public enum PolishTraceRecordFormatting {
    public static func guardrailRejectionDescription(_ rejection: PolishGuardrailRejection?) -> String? {
        guard let rejection else { return nil }
        switch rejection {
        case .empty:
            return "empty"
        case .lengthOutOfRange(let ratio):
            return "lengthOutOfRange(\(String(format: "%.2f", ratio)))"
        case .missingNumbers(let numbers):
            return "missingNumbers(\(numbers.joined(separator: ",")))"
        case .answeredQuestion:
            return "answeredQuestion"
        case .droppedContent(let segment, let recall):
            return "droppedContent(\(segment):\(String(format: "%.2f", recall)))"
        }
    }
}

/// Thread-safe JSONL store for full dictation / polish inference traces (teacher labeling).
public final class PolishTraceLogger: @unchecked Sendable {
    public let storeURL: URL
    private let queue = DispatchQueue(label: "voice.input.polish-trace-logger")

    public static func defaultStoreURL(
        home: URL = PlatformPaths.defaultHomeDirectory
    ) -> URL {
        home
            .appendingPathComponent("Library/Application Support/VoiceInputMac", isDirectory: true)
            .appendingPathComponent("polish_traces.jsonl")
    }

    public init(storeURL: URL = PolishTraceLogger.defaultStoreURL()) {
        self.storeURL = storeURL
    }

    public func append(_ record: PolishTraceRecord) {
        queue.sync {
            let dir = storeURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(record),
                  var line = String(data: data, encoding: .utf8) else { return }
            line.append("\n")
            guard let lineData = line.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: storeURL.path),
               let handle = try? FileHandle(forWritingTo: storeURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: lineData)
            } else {
                try? lineData.write(to: storeURL, options: .atomic)
            }
        }
    }

    public func loadAll() -> [PolishTraceRecord] {
        queue.sync {
            guard let raw = try? String(contentsOf: storeURL, encoding: .utf8) else { return [] }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return raw
                .split(whereSeparator: \.isNewline)
                .compactMap { line -> PolishTraceRecord? in
                    guard let data = line.data(using: .utf8) else { return nil }
                    return try? decoder.decode(PolishTraceRecord.self, from: data)
                }
        }
    }

    public func count() -> Int {
        queue.sync {
            guard let raw = try? String(contentsOf: storeURL, encoding: .utf8) else { return 0 }
            return raw.split(whereSeparator: \.isNewline).filter { !$0.isEmpty }.count
        }
    }

    public func clear() {
        queue.sync {
            try? FileManager.default.removeItem(at: storeURL)
        }
    }
}
