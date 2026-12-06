import Foundation

public struct DiffSpan: Codable, Equatable, Hashable, Sendable {
    public let from: String
    public let to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct CorrectionRecord: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let rawASR: String
    public let modelOut: String
    public let userFinal: String
    public let editRatio: Double
    public let diffSpan: DiffSpan?
    public let source: String
    public let traceId: String?

    public init(
        timestamp: Date = Date(),
        rawASR: String,
        modelOut: String,
        userFinal: String,
        editRatio: Double,
        diffSpan: DiffSpan?,
        source: String,
        traceId: String? = nil
    ) {
        self.timestamp = timestamp
        self.rawASR = rawASR
        self.modelOut = modelOut
        self.userFinal = userFinal
        self.editRatio = editRatio
        self.diffSpan = diffSpan
        self.source = source
        self.traceId = traceId
    }

    private enum CodingKeys: String, CodingKey {
        case timestamp, rawASR, modelOut, userFinal, editRatio, diffSpan, source, traceId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        rawASR = try container.decode(String.self, forKey: .rawASR)
        modelOut = try container.decode(String.self, forKey: .modelOut)
        userFinal = try container.decode(String.self, forKey: .userFinal)
        editRatio = try container.decode(Double.self, forKey: .editRatio)
        diffSpan = try container.decodeIfPresent(DiffSpan.self, forKey: .diffSpan)
        source = try container.decode(String.self, forKey: .source)
        traceId = try container.decodeIfPresent(String.self, forKey: .traceId)
    }
}

public enum CorrectionAnalysis: Equatable, Sendable {
    case unchanged
    case correction(CorrectionRecord)
    case ignoredTooLarge(editRatio: Double)
    case ignoredEmpty
}

/// Pure diff analysis + local JSONL storage for capturing user edits made shortly
/// after a polished utterance is inserted (e.g. fixing `日用品` back to `日常用用`).
public final class CorrectionCollector: @unchecked Sendable {
    public let storeURL: URL
    private let queue = DispatchQueue(label: "voice.input.correction-collector")

    public static func defaultStoreURL(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        home
            .appendingPathComponent("Library/Application Support/VoiceInputMac", isDirectory: true)
            .appendingPathComponent("corrections.jsonl")
    }

    public init(storeURL: URL = CorrectionCollector.defaultStoreURL()) {
        self.storeURL = storeURL
    }

    /// Classifies an observed `userFinal` edit against `modelOut`:
    /// - 0% change → `.unchanged`
    /// - (0%, maxEditRatio] → `.correction(...)` with minimal changed span
    /// - > maxEditRatio → `.ignoredTooLarge` (user wrote new content rather than fixing a slip)
    public static func analyze(
        rawASR: String,
        modelOut: String,
        userFinal: String,
        source: String = "ax_window",
        maxEditRatio: Double = 0.35,
        timestamp: Date = Date(),
        traceId: String? = nil
    ) -> CorrectionAnalysis {
        let cleanedModel = modelOut.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedFinal = userFinal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedModel.isEmpty, !cleanedFinal.isEmpty else {
            return .ignoredEmpty
        }
        if cleanedModel == cleanedFinal {
            return .unchanged
        }
        let maxLen = max(cleanedModel.count, cleanedFinal.count)
        let dist = levenshteinDistance(cleanedModel, cleanedFinal)
        let ratio = Double(dist) / Double(maxLen)
        guard ratio <= maxEditRatio else {
            return .ignoredTooLarge(editRatio: ratio)
        }
        let span = minimalDiffSpan(from: cleanedModel, to: cleanedFinal)
        let record = CorrectionRecord(
            timestamp: timestamp,
            rawASR: rawASR.trimmingCharacters(in: .whitespacesAndNewlines),
            modelOut: cleanedModel,
            userFinal: cleanedFinal,
            editRatio: ratio,
            diffSpan: span,
            source: source,
            traceId: traceId
        )
        return .correction(record)
    }

    /// Extracts the edited text segment from a full AX field value using prefix/suffix anchors
    /// captured right after insertion. Returns nil when anchors can no longer be matched reliably.
    public static func extractEditedSegment(
        fullText: String,
        anchorPrefix: String,
        anchorSuffix: String,
        originalLength: Int
    ) -> String? {
        let startIndex: String.Index
        if anchorPrefix.isEmpty {
            startIndex = fullText.startIndex
        } else if let range = fullText.range(of: anchorPrefix, options: .backwards) {
            startIndex = range.upperBound
        } else {
            return nil
        }

        let endIndex: String.Index
        if anchorSuffix.isEmpty {
            endIndex = fullText.endIndex
        } else if let range = fullText.range(of: anchorSuffix, range: startIndex..<fullText.endIndex) {
            endIndex = range.lowerBound
        } else {
            return nil
        }

        guard startIndex <= endIndex else { return nil }
        let candidate = String(fullText[startIndex..<endIndex])
        // Sanity check: ignore runaway spans if anchors matched far apart.
        let maxAllowed = max(originalLength * 2 + 20, 40)
        guard !candidate.isEmpty, candidate.count <= maxAllowed else { return nil }
        return candidate
    }

    @discardableResult
    public func recordIfCorrection(
        rawASR: String,
        modelOut: String,
        userFinal: String,
        source: String = "ax_window",
        traceId: String? = nil
    ) -> CorrectionRecord? {
        guard case .correction(let record) = Self.analyze(
            rawASR: rawASR,
            modelOut: modelOut,
            userFinal: userFinal,
            source: source,
            traceId: traceId
        ) else {
            return nil
        }
        append(record)
        return record
    }

    public func append(_ record: CorrectionRecord) {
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

    public func loadAll() -> [CorrectionRecord] {
        queue.sync {
            guard let raw = try? String(contentsOf: storeURL, encoding: .utf8) else { return [] }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return raw
                .split(whereSeparator: \.isNewline)
                .compactMap { line -> CorrectionRecord? in
                    guard let data = line.data(using: .utf8) else { return nil }
                    return try? decoder.decode(CorrectionRecord.self, from: data)
                }
        }
    }

    /// Returns short phrase replacements (`1...8` chars on both sides) that the user
    /// has manually corrected at least `minOccurrences` times, excluding rules already present.
    public func suggestedHotwords(
        minOccurrences: Int = 2,
        existingRules: [HotwordRule] = []
    ) -> [HotwordRule] {
        let records = loadAll()
        return Self.suggestedHotwords(from: records, minOccurrences: minOccurrences, existingRules: existingRules)
    }

    public static func suggestedHotwords(
        from records: [CorrectionRecord],
        minOccurrences: Int = 2,
        existingRules: [HotwordRule] = []
    ) -> [HotwordRule] {
        let existingWrongs = Set(existingRules.map(\.wrong))
        var counts: [DiffSpan: Int] = [:]
        for record in records {
            guard let span = record.diffSpan,
                  (2...8).contains(span.from.count),
                  (2...8).contains(span.to.count),
                  span.from != span.to,
                  !existingWrongs.contains(span.from) else { continue }
            counts[span, default: 0] += 1
        }
        return counts
            .filter { $0.value >= minOccurrences }
            .sorted {
                if $0.value != $1.value { return $0.value > $1.value }
                return $0.key.from < $1.key.from
            }
            .map { HotwordRule(wrong: $0.key.from, correct: $0.key.to) }
    }

    /// Exports collected corrections into ChatML JSONL matching the Qwen3 `[口语整理]` training schema.
    public static func formatChatMLJSONL(records: [CorrectionRecord]) -> String {
        var lines: [String] = []
        for (idx, rec) in records.enumerated() {
            let item: [String: Any] = [
                "id": String(format: "corr_%05d", idx + 1),
                "task": "asr_correction",
                "messages": [
                    ["role": "system", "content": TextPolisher.personalStyleSystemPrompt],
                    ["role": "user", "content": "[口语整理]\n\(rec.rawASR)"],
                    ["role": "assistant", "content": rec.userFinal],
                ],
            ]
            if let data = try? JSONSerialization.data(withJSONObject: item),
               let line = String(data: data, encoding: .utf8) {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    static func minimalDiffSpan(from old: String, to new: String) -> DiffSpan? {
        let a = Array(old)
        let b = Array(new)
        var prefix = 0
        while prefix < a.count && prefix < b.count && a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (a.count - prefix) && suffix < (b.count - prefix)
                && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        let fromSub = String(a[prefix..<(a.count - suffix)])
        let toSub = String(b[prefix..<(b.count - suffix)])
        if fromSub.isEmpty && toSub.isEmpty { return nil }
        return DiffSpan(from: fromSub, to: toSub)
    }

    static func levenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}
