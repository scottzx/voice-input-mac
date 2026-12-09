import Foundation

/// A single Pinyin candidate returned by `PinyinEngine`.
public struct PinyinCandidate: Equatable, Sendable {
    public let text: String
    /// Number of raw characters consumed from the front of the composing buffer.
    /// When `< input.count`, selecting this candidate commits `text` and leaves
    /// the remaining suffix composing for seamless continuous Chinese typing.
    public let consumedCount: Int
    public let isFallbackASCII: Bool

    public init(text: String, consumedCount: Int, isFallbackASCII: Bool = false) {
        self.text = text
        self.consumedCount = consumedCount
        self.isFallbackASCII = isFallbackASCII
    }
}

/// Lightweight, 100% offline Simplified Chinese Pinyin engine designed for iOS Keyboard Extensions
/// (< 2 MB RAM, < 1 ms per keystroke, zero network or ML framework dependencies).
///
/// Supports:
/// - Full Mandarin syllable segmentation (DP with explicit `'` separator support, e.g. `xi'an`)
/// - Exact multi-character phrases, prefix completion (`nih` -> `你好`), and 简拼 initials (`nh` -> `你好`)
/// - Multi-word DP sentence composition (`woxiangxiugai` -> `我想修改`)
/// - Partial prefix selection (tap `你好` during `nihaoma` -> commits `你好`, keeps `ma`)
/// - Lightweight MRU/frequency learning for personalized candidate ranking
public final class PinyinEngine: @unchecked Sendable {
    public struct QueryResult: Equatable, Sendable {
        public let displayPinyin: String
        public let candidates: [PinyinCandidate]
    }

    private let syllableToChars: [String: [String]]
    private let validSyllables: Set<String>
    private let sortedSyllables: [String]
    private let exactKeyToPhrases: [String: [String]]
    private let compactToPhrases: [String: [(sylKey: String, phrase: String)]]
    private let initialsToPhrases: [String: [String]]
    private let allPhrases: [(syls: [String], compact: String, phrase: String)]

    private var userFrequency: [String: Int] = [:]
    private let maxTrackedFrequency = 256

    public init(tsvContent: String) {
        var s2c: [String: [String]] = [:]
        var exact: [String: [String]] = [:]
        var compact: [String: [(String, String)]] = [:]
        var initials: [String: [String]] = [:]
        var phrasesList: [([String], String, String)] = []

        for rawLine in tsvContent.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }
            let kind = parts[0]
            let key = String(parts[1]).lowercased()
            let val = String(parts[2])
            if kind == "C" {
                let chars = val.map { String($0) }
                if !chars.isEmpty {
                    s2c[key] = chars
                }
            } else if kind == "P" {
                let words = val.split(separator: ",").map(String.init).filter { !$0.isEmpty }
                guard !words.isEmpty else { continue }
                exact[key, default: []].append(contentsOf: words)
                let syls = key.split(separator: "'").map(String.init)
                let joined = syls.joined()
                let initKey = syls.compactMap { $0.first.map(String.init) }.joined()
                for w in words {
                    compact[joined, default: []].append((key, w))
                    if initKey.count >= 2 {
                        initials[initKey, default: []].append(w)
                    }
                    phrasesList.append((syls, joined, w))
                }
            }
        }

        self.syllableToChars = s2c
        self.validSyllables = Set(s2c.keys)
        self.sortedSyllables = s2c.keys.sorted()
        self.exactKeyToPhrases = exact
        self.compactToPhrases = compact
        self.initialsToPhrases = initials
        self.allPhrases = phrasesList
    }

    public static func loadBundled(
        bundle: Bundle = .main,
        resourceName: String = "pinyin_lexicon",
        fileExtension: String = "tsv"
    ) -> PinyinEngine {
        if let url = bundle.url(forResource: resourceName, withExtension: fileExtension),
           let content = try? String(contentsOf: url, encoding: .utf8) {
            return PinyinEngine(tsvContent: content)
        }
        return PinyinEngine(tsvContent: "")
    }

    public func loadUserFrequency(_ saved: [String: Int]) {
        userFrequency = saved
    }

    public func exportUserFrequency() -> [String: Int] {
        userFrequency
    }

    public func recordSelection(_ text: String) {
        guard !text.isEmpty, text.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) else {
            return
        }
        userFrequency[text, default: 0] += 1
        if userFrequency.count > maxTrackedFrequency {
            let trimmed = userFrequency.sorted { $0.value > $1.value }.prefix(maxTrackedFrequency)
            userFrequency = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
    }

    /// Segments raw lowercase input (allowing explicit `'` separators) into valid Mandarin
    /// syllables plus an optional trailing incomplete prefix (e.g. `"nih"` -> `(["ni"], "h")`).
    public func segment(_ raw: String) -> (syllables: [String], remainder: String) {
        let cleaned = normalizeInput(raw)
        guard !cleaned.isEmpty else { return ([], "") }

        let groups = cleaned.split(separator: "'", omittingEmptySubsequences: true).map(String.init)
        var allSyllables: [String] = []
        var trailingRemainder = ""

        for (idx, group) in groups.enumerated() {
            let isLast = idx == groups.count - 1
            let (syls, rem) = segmentContiguous(group)
            allSyllables.append(contentsOf: syls)
            if !rem.isEmpty {
                if isLast {
                    trailingRemainder = rem
                } else {
                    allSyllables.append(rem)
                }
            }
        }
        return (allSyllables, trailingRemainder)
    }

    public func query(_ rawInput: String, limit: Int = 36) -> QueryResult {
        let cleaned = normalizeInput(rawInput)
        guard !cleaned.isEmpty else {
            return QueryResult(displayPinyin: "", candidates: [])
        }

        let (syllables, remainder) = segment(cleaned)
        var displayParts = syllables
        if !remainder.isEmpty {
            displayParts.append(remainder)
        }
        let displayPinyin = displayParts.joined(separator: "'")
        let fullConsumed = rawInput.count
        let compactClean = cleaned.replacingOccurrences(of: "'", with: "")

        var results: [PinyinCandidate] = []
        var seenTexts: Set<String> = []

        func appendCandidate(_ text: String, consumed: Int, isFallback: Bool = false) {
            guard !text.isEmpty, seenTexts.insert(text).inserted else { return }
            results.append(PinyinCandidate(text: text, consumedCount: min(consumed, fullConsumed), isFallbackASCII: isFallback))
        }

        // 1. Exact full-input phrase matches (respecting explicit apostrophes if given)
        var exactMatches: [String] = []
        if remainder.isEmpty && !syllables.isEmpty {
            let key = syllables.joined(separator: "'")
            if let direct = exactKeyToPhrases[key] {
                exactMatches.append(contentsOf: direct)
            }
            if !cleaned.contains("'"), let alt = compactToPhrases[compactClean] {
                for item in alt where !exactMatches.contains(item.phrase) {
                    exactMatches.append(item.phrase)
                }
            }
        }
        for phrase in sortByUserFrequency(exactMatches) {
            appendCandidate(phrase, consumed: fullConsumed)
        }

        // 2. Prefix-completed phrase matches when trailing remainder is an incomplete syllable
        //    (e.g. "nih" -> "ni'hao" -> "你好", "shur" -> "shu'ru" -> "输入")
        if !remainder.isEmpty && !syllables.isEmpty {
            let prefixMatched = matchingPhrasesForSyllablesPlusPrefix(syllables: syllables, trailingPrefix: remainder)
            for phrase in sortByUserFrequency(prefixMatched).prefix(8) {
                appendCandidate(phrase, consumed: fullConsumed)
            }
        }

        // 3. Multi-word DP sentence composition for 2+ syllables (e.g. "woxiangxiugai" -> "我想修改")
        if syllables.count >= 2 && remainder.isEmpty {
            if let composed = composeSentence(syllables: syllables) {
                appendCandidate(composed, consumed: fullConsumed)
            }
        }

        // 4. 简拼 (Initials) phrase matches when user types 2-6 letters (e.g. "nh" -> "你好", "srf" -> "输入法")
        if !cleaned.contains("'"), compactClean.count >= 2, compactClean.count <= 6 {
            if let initPhrases = initialsToPhrases[compactClean] {
                for phrase in sortByUserFrequency(initPhrases).prefix(8) {
                    appendCandidate(phrase, consumed: fullConsumed)
                }
            }
        }

        // 5. Partial prefix phrase matches (longest prefix first) so selecting "你好" during "nihaoma"
        //    commits "你好" and leaves "ma" composing.
        if syllables.count >= 2 {
            let maxPrefix = remainder.isEmpty ? syllables.count - 1 : syllables.count
            for prefixLen in stride(from: maxPrefix, through: 2, by: -1) {
                let prefixSyls = Array(syllables.prefix(prefixLen))
                let prefixKey = prefixSyls.joined(separator: "'")
                let consumed = consumedLength(in: rawInput, forSyllables: prefixSyls)
                if let phrases = exactKeyToPhrases[prefixKey] {
                    for phrase in sortByUserFrequency(phrases).prefix(4) {
                        appendCandidate(phrase, consumed: consumed)
                    }
                }
            }
        }

        // 6. Leading syllable single-character candidates (frequency ordered)
        if let firstSyl = syllables.first {
            let consumed = (syllables.count == 1 && remainder.isEmpty)
                ? fullConsumed
                : consumedLength(in: rawInput, forSyllables: [firstSyl])
            if let chars = syllableToChars[firstSyl] {
                for ch in sortByUserFrequency(chars) {
                    appendCandidate(ch, consumed: consumed)
                    if results.count >= limit - 1 { break }
                }
            }
        } else if !remainder.isEmpty {
            // Pure prefix like "zh", "sh", "n", "x" -> show top chars from syllables starting with remainder
            let prefixChars = singleCharsForPrefix(remainder, maxCount: max(12, limit - 1))
            for ch in sortByUserFrequency(prefixChars) {
                appendCandidate(ch, consumed: fullConsumed)
                if results.count >= limit - 1 { break }
            }
        }

        // 7. Always offer raw ASCII fallback so mixed English terms can be committed cleanly
        let rawASCII = rawInput.replacingOccurrences(of: "'", with: "")
        if !rawASCII.isEmpty {
            appendCandidate(rawASCII, consumed: fullConsumed, isFallback: true)
        }

        if results.count > limit {
            results = Array(results.prefix(limit))
        }
        return QueryResult(displayPinyin: displayPinyin, candidates: results)
    }

    // MARK: - Segmentation & DP Composition

    private func normalizeInput(_ raw: String) -> String {
        let lower = raw.lowercased()
        let filtered = lower.unicodeScalars.filter {
            ($0.value >= 97 && $0.value <= 122) || $0.value == 39 // a-z or '
        }
        return String(String.UnicodeScalarView(filtered))
    }

    private func segmentContiguous(_ text: String) -> ([String], String) {
        let chars = Array(text)
        let n = chars.count
        guard n > 0 else { return ([], "") }

        // DP: dp[i] = best (penalty, syllableCount, split) for prefix chars[0..<i]
        // Prefer full valid syllables (penalty 0), fewest syllables, and longer syllables.
        struct State {
            var valid: Bool
            var sylCount: Int
            var prev: Int
        }
        var dp = Array(repeating: State(valid: false, sylCount: Int.max, prev: -1), count: n + 1)
        dp[0] = State(valid: true, sylCount: 0, prev: -1)

        for i in 0..<n where dp[i].valid {
            let maxLen = min(6, n - i)
            for len in stride(from: maxLen, through: 1, by: -1) {
                let candidate = String(chars[i..<(i + len)])
                guard validSyllables.contains(candidate) else { continue }
                let nextCount = dp[i].sylCount + 1
                // Prefer fewer syllables; on ties prefer earlier longer first syllable (stride high->low).
                if !dp[i + len].valid || nextCount < dp[i + len].sylCount {
                    dp[i + len] = State(valid: true, sylCount: nextCount, prev: i)
                }
            }
        }

        // If the entire string segmented cleanly, backtrack from n.
        if dp[n].valid {
            return (backtrack(chars: chars, dpPrev: dp.map(\.prev), end: n), "")
        }

        // Otherwise find the longest prefix `bestEnd` that segmented cleanly AND whose suffix
        // is a valid syllable prefix (so "nih" splits into ["ni"] + "h", "shur" -> ["shu"] + "r").
        for end in stride(from: n - 1, through: 0, by: -1) where dp[end].valid {
            let suffix = String(chars[end..<n])
            if isSyllablePrefix(suffix) {
                let syls = backtrack(chars: chars, dpPrev: dp.map(\.prev), end: end)
                return (syls, suffix)
            }
        }

        // Fallback: longest valid prefix with whatever remains
        for end in stride(from: n - 1, through: 1, by: -1) where dp[end].valid {
            let syls = backtrack(chars: chars, dpPrev: dp.map(\.prev), end: end)
            return (syls, String(chars[end..<n]))
        }

        return ([], text)
    }

    private func backtrack(chars: [Character], dpPrev: [Int], end: Int) -> [String] {
        var result: [String] = []
        var cur = end
        while cur > 0 {
            let prev = dpPrev[cur]
            guard prev >= 0 else { break }
            result.append(String(chars[prev..<cur]))
            cur = prev
        }
        return result.reversed()
    }

    private func isSyllablePrefix(_ prefix: String) -> Bool {
        guard !prefix.isEmpty, prefix.count <= 6 else { return false }
        return sortedSyllables.contains { $0.hasPrefix(prefix) }
    }

    /// Composes a natural multi-word Chinese phrase/sentence from syllables via DP:
    /// prefers longer dictionary phrases first, falling back to top-frequency single chars.
    private func composeSentence(syllables: [String]) -> String? {
        let n = syllables.count
        guard n >= 2 else { return nil }

        var dpScore = Array(repeating: Int.min / 4, count: n + 1)
        var dpText = Array(repeating: "", count: n + 1)
        dpScore[0] = 0

        for i in 0..<n where dpScore[i] > Int.min / 8 {
            let maxSpan = min(4, n - i)
            var matchedPhrase = false
            for span in stride(from: maxSpan, through: 2, by: -1) {
                let key = syllables[i..<(i + span)].joined(separator: "'")
                if let phrases = exactKeyToPhrases[key], let best = sortByUserFrequency(phrases).first {
                    let boost = min(20, userFrequency[best] ?? 0)
                    // Strongly reward multi-character dictionary phrases over char-by-char output
                    let score = dpScore[i] + span * 25 + boost
                    if score > dpScore[i + span] {
                        dpScore[i + span] = score
                        dpText[i + span] = dpText[i] + best
                        matchedPhrase = true
                    }
                }
            }
            if let chars = syllableToChars[syllables[i]], let bestChar = sortByUserFrequency(chars).first {
                let boost = min(10, userFrequency[bestChar] ?? 0)
                let score = dpScore[i] + (matchedPhrase ? 4 : 6) + boost
                if score > dpScore[i + 1] {
                    dpScore[i + 1] = score
                    dpText[i + 1] = dpText[i] + bestChar
                }
            }
        }

        let composed = dpText[n]
        return composed.isEmpty ? nil : composed
    }

    private func matchingPhrasesForSyllablesPlusPrefix(
        syllables: [String],
        trailingPrefix: String
    ) -> [String] {
        var matches: [String] = []
        let targetCount = syllables.count + 1
        for entry in allPhrases where entry.syls.count == targetCount {
            if Array(entry.syls.prefix(syllables.count)) == syllables,
               entry.syls[syllables.count].hasPrefix(trailingPrefix) {
                matches.append(entry.phrase)
            }
        }
        return matches
    }

    private func singleCharsForPrefix(_ prefix: String, maxCount: Int) -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        // Take top 3 most frequent chars from each matching syllable so common words appear immediately.
        let matchingSyls = sortedSyllables.filter { $0.hasPrefix(prefix) }
        for rank in 0..<4 {
            for syl in matchingSyls {
                if let chars = syllableToChars[syl], rank < chars.count {
                    let ch = chars[rank]
                    if seen.insert(ch).inserted {
                        out.append(ch)
                        if out.count >= maxCount { return out }
                    }
                }
            }
        }
        return out
    }

    private func consumedLength(in rawInput: String, forSyllables target: [String]) -> Int {
        let neededAlpha = target.reduce(0) { $0 + $1.count }
        var seenAlpha = 0
        var idx = 0
        for ch in rawInput {
            idx += 1
            if ch.isASCII && ch.isLetter {
                seenAlpha += 1
                if seenAlpha >= neededAlpha {
                    // Consume any immediately following explicit apostrophe too
                    let rest = rawInput.dropFirst(idx)
                    if rest.first == "'" {
                        idx += 1
                    }
                    return idx
                }
            }
        }
        return rawInput.count
    }

    private func sortByUserFrequency(_ items: [String]) -> [String] {
        guard !userFrequency.isEmpty, items.count > 1 else { return items }
        return items.enumerated().sorted { lhs, rhs in
            let lf = userFrequency[lhs.element] ?? 0
            let rf = userFrequency[rhs.element] ?? 0
            if lf != rf { return lf > rf }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}
