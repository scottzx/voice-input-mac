import Foundation

public enum PolishGuardrailRejection: Error, Equatable, Sendable {
    case empty
    case lengthOutOfRange(ratio: Double)
    case missingNumbers([String])
    case answeredQuestion
    case droppedContent(segment: String, recall: Double)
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

        // 4. Content & clause preservation guard: reject outputs where a small local LLM
        //    silently drops an entire sentence/clause (e.g. drops the first 20-char sentence
        //    and keeps only the second sentence while still passing the coarse length ratio).
        if let drop = detectDroppedContent(input: trimmedIn, output: trimmedOut) {
            return .failure(drop)
        }

        return .success(trimmedOut)
    }

    private static let oralFillerChars: Set<Character> = [
        "嗯", "啊", "呃", "哦", "唉", "哎", "呢", "吧", "嘛", "呀", "喔", "噢",
    ]
    private static let clauseBoundaryChars = CharacterSet(charactersIn: "。！？!?\n")

    private static func detectDroppedContent(input: String, output: String) -> PolishGuardrailRejection? {
        let outCore = coreCharacters(of: output)
        let inCore = coreCharacters(of: input)
        guard inCore.count >= 18 else { return nil }

        // 4a. Multi-sentence check: every major sentence (>= 8 core chars) must retain >= 35%
        //     ordered character recall in the polished output.
        let clauses = input
            .components(separatedBy: clauseBoundaryChars)
            .map { coreCharacters(of: $0) }
            .filter { $0.count >= 8 }
        if clauses.count >= 2 {
            for (idx, clause) in clauses.enumerated() {
                let recall = orderedRecall(of: clause, in: outCore)
                if recall < 0.35 {
                    return .droppedContent(segment: "clause\(idx + 1)", recall: recall)
                }
            }
        }

        // 4b. Head & tail slice check (covers unpunctuated fast speech with 2+ spoken clauses):
        //     both the first 35% and last 35% of content chars must retain >= 35% ordered recall.
        let sliceLen = max(6, Int(Double(inCore.count) * 0.35))
        let head = Array(inCore.prefix(sliceLen))
        let headRecall = orderedRecall(of: head, in: outCore)
        if headRecall < 0.35 {
            return .droppedContent(segment: "head", recall: headRecall)
        }
        let tail = Array(inCore.suffix(sliceLen))
        let tailRecall = orderedRecall(of: tail, in: outCore)
        if tailRecall < 0.35 {
            return .droppedContent(segment: "tail", recall: tailRecall)
        }
        return nil
    }

    private static func coreCharacters(of text: String) -> [Character] {
        text.lowercased().filter { ch in
            guard !oralFillerChars.contains(ch) else { return false }
            return ch.isLetter || ch.isNumber
        }
    }

    private static func orderedRecall(of segment: [Character], in target: [Character]) -> Double {
        guard !segment.isEmpty else { return 1.0 }
        guard !target.isEmpty else { return 0.0 }
        var prev = [Int](repeating: 0, count: target.count + 1)
        var curr = [Int](repeating: 0, count: target.count + 1)
        for ch in segment {
            for j in 0..<target.count {
                if ch == target[j] {
                    curr[j + 1] = prev[j] + 1
                } else {
                    curr[j + 1] = max(curr[j], prev[j + 1])
                }
            }
            swap(&prev, &curr)
            for j in 0...target.count { curr[j] = 0 }
        }
        return Double(prev[target.count]) / Double(segment.count)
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
