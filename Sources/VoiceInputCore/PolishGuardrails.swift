import Foundation

public enum PolishGuardrailRejection: Error, Equatable, Sendable {
    case empty
    case lengthOutOfRange(ratio: Double)
    case missingNumbers([String])
    case answeredQuestion
}

/// Fast, deterministic post-polish checks that reject hallucinated, truncated,
/// or question-answering outputs from small local models so callers can safely
/// fall back to the cleaned ASR draft.
public enum PolishGuardrails {
    private static let numberRegex = try! NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#)
    private static let answerPrefixes = [
        "好的，", "好的,", "好的！", "好的。",
        "当然，", "当然,", "当然可以",
        "没问题，", "没问题,",
        "我可以帮你", "我来帮你", "以下是", "为您",
    ]
    private static let questionMarkers = ["?", "？", "吗", "呢", "什么", "怎么", "为什么", "哪", "多少", "几"]

    public static func validate(input: String, output: String) -> Result<String, PolishGuardrailRejection> {
        let trimmedIn = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOut = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOut.isEmpty else {
            return .failure(.empty)
        }
        guard !trimmedIn.isEmpty else {
            return .success(trimmedOut)
        }

        // 1. Anti-answering guard: if input looks like a question and did not start with a reply preamble,
        // reject outputs that turn into assistant answers.
        if looksLikeQuestion(trimmedIn) && !startsWithAnswerPreamble(trimmedIn) && startsWithAnswerPreamble(trimmedOut) {
            return .failure(.answeredQuestion)
        }

        // 2. Length ratio guard (looser for short utterances where removing 2 fillers shifts ratio more).
        let ratio = Double(trimmedOut.count) / Double(trimmedIn.count)
        let bounds: ClosedRange<Double> = trimmedIn.count >= 15 ? (0.55...1.25) : (0.40...1.50)
        if !bounds.contains(ratio) {
            return .failure(.lengthOutOfRange(ratio: ratio))
        }

        // 3. Numeric preservation guard: every ASCII number present in input must survive in output.
        let inputNumbers = extractNumbers(trimmedIn)
        if !inputNumbers.isEmpty {
            let outputNumberCounts = countMap(extractNumbers(trimmedOut))
            var inputCounts = countMap(inputNumbers)
            var missing: [String] = []
            for num in inputNumbers where (inputCounts[num] ?? 0) > 0 {
                let needed = inputCounts[num] ?? 0
                let present = outputNumberCounts[num] ?? 0
                if present < needed {
                    missing.append(num)
                }
                inputCounts[num] = 0
            }
            if !missing.isEmpty {
                return .failure(.missingNumbers(missing))
            }
        }

        return .success(trimmedOut)
    }

    static func extractNumbers(_ text: String) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return numberRegex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    private static func countMap(_ items: [String]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for item in items { counts[item, default: 0] += 1 }
        return counts
    }

    private static func looksLikeQuestion(_ text: String) -> Bool {
        questionMarkers.contains { text.contains($0) }
    }

    private static func startsWithAnswerPreamble(_ text: String) -> Bool {
        answerPrefixes.contains { text.hasPrefix($0) }
    }
}
