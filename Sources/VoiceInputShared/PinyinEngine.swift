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
/// - Bidirectional Fuzzy Pinyin (`z↔zh`, `c↔ch`, `s↔sh`, `l↔n`, `f↔h`, `r↔l`, `an↔ang`, `en↔eng`, `in↔ing`, `ian↔iang`, `uan↔uang`)
/// - Continuous multi-word (2-3+ words) DP sentence composition with exact + fuzzy + trailing-prefix completion
/// - Multi-word continuous 简拼 initials composition (`wmxz` -> `我们现在`)
/// - Partial prefix selection (tap `你好` during `nihaoma` -> commits `你好`, keeps `ma`)
/// - Lightweight MRU/frequency learning for personalized candidate ranking
/// - Complete homophone coverage for a single typed syllable (every character of that syllable
///   stays selectable, so rare characters such as 赋 under "fu" are never truncated away)
public final class PinyinEngine: @unchecked Sendable {
    public struct QueryResult: Equatable, Sendable {
        public let displayPinyin: String
        public let candidates: [PinyinCandidate]
    }

    private let syllableToChars: [String: [String]]
    private let validSyllables: Set<String>
    private let sortedSyllables: [String]
    private var exactKeyToPhrases: [String: [String]]
    private var compactToPhrases: [String: [(sylKey: String, phrase: String)]]
    private var initialsToPhrases: [String: [String]]
    private var allPhrases: [(syls: [String], compact: String, phrase: String)]
    private var fuzzyKeyToPhrases: [String: [(syls: [String], phrase: String)]]
    private let fuzzyBucketToSyllables: [String: [String]]

    /// Each tap is one Unix timestamp. A word's rank is the sum of these taps after
    /// a 7-day half-life, so recent repeated choices stay ahead of older ones.
    private var selectionTaps: [String: [TimeInterval]] = [:]
    private var userPhrases: [String: [String]] = [:]
    private let usageHalfLife: TimeInterval = 7 * 24 * 60 * 60
    private let usageHorizon: TimeInterval = 120 * 24 * 60 * 60
    /// Words grouped by their first syllable, so a word can be picked by typing that syllable
    /// alone ("tian" -> 天赋 / 天气 / 添加).
    private let firstSyllableToPhrases: [String: [String]]

    public init(tsvContent: String) {
        var s2c: [String: [String]] = [:]
        var exact: [String: [String]] = [:]
        var compact: [String: [(String, String)]] = [:]
        var initials: [String: [String]] = [:]
        var phrasesList: [([String], String, String)] = []
        var fuzzyPhrases: [String: [(syls: [String], phrase: String)]] = [:]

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
                let fuzzyKey = syls.map(Self.fuzzyCanonical).joined(separator: "'")
                for w in words {
                    compact[joined, default: []].append((key, w))
                    if initKey.count >= 2 {
                        initials[initKey, default: []].append(w)
                    }
                    phrasesList.append((syls, joined, w))
                    fuzzyPhrases[fuzzyKey, default: []].append((syls, w))
                }
            }
        }

        var fuzzySylBuckets: [String: [String]] = [:]
        for syl in s2c.keys.sorted() {
            fuzzySylBuckets[Self.fuzzyCanonical(syl), default: []].append(syl)
        }

        // Words grouped by their first syllable. The lexicon file is written in frequency order,
        // so this list keeps that order (常用词 first, 成语 last).
        var firstSylPhrases: [String: [String]] = [:]
        for entry in phrasesList where !entry.0.isEmpty {
            firstSylPhrases[entry.0[0], default: []].append(entry.2)
        }

        // 简拼 (initials) buckets keep the lexicon order, which is the global frequency order:
        // everyday words like "我们"/"现在" come ahead of rarer ones like "外卖"/"下载".

        self.syllableToChars = s2c
        self.validSyllables = Set(s2c.keys)
        self.sortedSyllables = s2c.keys.sorted()
        self.exactKeyToPhrases = exact
        self.compactToPhrases = compact
        self.initialsToPhrases = initials
        self.allPhrases = phrasesList
        self.fuzzyKeyToPhrases = fuzzyPhrases
        self.fuzzyBucketToSyllables = fuzzySylBuckets
        self.firstSyllableToPhrases = firstSylPhrases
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

    /// Old installs only stored a tap count. Treat those taps as having just happened
    /// so an existing habit is not thrown away on the first launch after this change.
    public func loadUserFrequency(_ saved: [String: Int]) {
        let now = Date().timeIntervalSince1970
        for (text, count) in saved where count > 0 && selectionTaps[text] == nil {
            selectionTaps[text] = Array(repeating: now, count: min(count, 64))
        }
    }

    public func exportUserFrequency() -> [String: Int] {
        selectionTaps.mapValues { $0.count }
    }

    public func loadSelectionTaps(_ saved: [String: [Double]]) {
        selectionTaps = saved.mapValues { pruneTaps($0, now: Date().timeIntervalSince1970) }
    }

    public func exportSelectionTaps() -> [String: [Double]] {
        let now = Date().timeIntervalSince1970
        return selectionTaps.compactMapValues { taps in
            let kept = pruneTaps(taps, now: now)
            return kept.isEmpty ? nil : kept
        }
    }

    public func loadUserPhrases(_ saved: [String: [String]]) {
        for (rawKey, words) in saved {
            let syls = rawKey.lowercased().split(separator: "'").map(String.init).filter { !$0.isEmpty }
            guard syls.count >= 2 else { continue }
            let key = syls.joined(separator: "'")
            for word in words {
                guard word.count == syls.count, containsHanzi(word) else { continue }
                if !(userPhrases[key]?.contains(word) ?? false) {
                    userPhrases[key, default: []].append(word)
                }
                indexPhrase(syls: syls, phrase: word)
            }
        }
    }

    public func exportUserPhrases() -> [String: [String]] {
        userPhrases
    }

    /// Learns a personal multi-character phrase (e.g. user-typed idioms, names, project terms,
    /// or multi-tap composed words) into the live indexes and boosts its personal frequency.
    public func learnUserPhrase(syllables: [String], phrase: String) {
        let cleanedSyls = syllables
            .map { $0.lowercased().filter { $0.isASCII && $0.isLetter } }
            .filter { !$0.isEmpty }
        guard cleanedSyls.count >= 2,
              cleanedSyls.count <= 10,
              phrase.count == cleanedSyls.count,
              containsHanzi(phrase) else {
            return
        }
        let key = cleanedSyls.joined(separator: "'")
        if !(userPhrases[key]?.contains(phrase) ?? false) {
            userPhrases[key, default: []].append(phrase)
        }
        indexPhrase(syls: cleanedSyls, phrase: phrase)
        recordSelection(phrase)
    }

    public func learnUserPhrase(rawPinyin: String, phrase: String) {
        let (syls, rem) = segment(rawPinyin)
        guard rem.isEmpty, syls.count == phrase.count else { return }
        learnUserPhrase(syllables: syls, phrase: phrase)
    }

    public func recordSelection(_ text: String, at date: Date = Date()) {
        guard !text.isEmpty, containsHanzi(text) else {
            return
        }
        let now = date.timeIntervalSince1970
        selectionTaps[text, default: []].append(now)
        selectionTaps[text] = pruneTaps(selectionTaps[text] ?? [], now: now)
    }

    private func containsHanzi(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
    }

    private func indexPhrase(syls: [String], phrase: String) {
        let key = syls.joined(separator: "'")
        if !(exactKeyToPhrases[key]?.contains(phrase) ?? false) {
            exactKeyToPhrases[key, default: []].append(phrase)
        }
        let joined = syls.joined()
        if !(compactToPhrases[joined]?.contains(where: { $0.phrase == phrase }) ?? false) {
            compactToPhrases[joined, default: []].append((key, phrase))
        }
        let initKey = syls.compactMap { $0.first.map(String.init) }.joined()
        if initKey.count >= 2, !(initialsToPhrases[initKey]?.contains(phrase) ?? false) {
            initialsToPhrases[initKey, default: []].append(phrase)
        }
        let fuzzyKey = syls.map(Self.fuzzyCanonical).joined(separator: "'")
        if !(fuzzyKeyToPhrases[fuzzyKey]?.contains(where: { $0.phrase == phrase && $0.syls == syls }) ?? false) {
            fuzzyKeyToPhrases[fuzzyKey, default: []].append((syls, phrase))
        }
        if !allPhrases.contains(where: { $0.phrase == phrase && $0.syls == syls }) {
            allPhrases.append((syls, joined, phrase))
        }
    }

    /// Sum of tap weights. A tap just now is 1, and the weight halves every 7 days.
    private func usageScore(_ text: String, now: TimeInterval = Date().timeIntervalSince1970) -> Double {
        guard let taps = selectionTaps[text], !taps.isEmpty else { return 0 }
        return taps.reduce(0) { total, tap in
            let age = now - tap
            guard age >= 0, age <= usageHorizon else { return total }
            return total + pow(0.5, age / usageHalfLife)
        }
    }

    private func pruneTaps(_ taps: [TimeInterval], now: TimeInterval) -> [TimeInterval] {
        taps.filter { now - $0 <= usageHorizon }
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

        // 1b. Fuzzy full-input phrase matches (e.g. "surufa" -> "输入法", "womeng" -> "我们")
        if remainder.isEmpty && syllables.count >= 2 {
            let fuzzyMatches = fuzzyPhraseMatches(for: syllables, includeExact: false)
            for item in fuzzyMatches.prefix(6) {
                appendCandidate(item.phrase, consumed: fullConsumed)
            }
        }

        // 2. Prefix-completed phrase & multi-word matches when trailing remainder is an incomplete syllable
        //    (e.g. "nih" -> "你好", "woxiangxiug" -> "我想修改", "womengmingt" -> "我们明天")
        if !remainder.isEmpty && !syllables.isEmpty {
            let exactPrefixMatched = matchingPhrasesForSyllablesPlusPrefix(
                syllables: syllables,
                trailingPrefix: remainder,
                allowFuzzy: false
            )
            for phrase in sortByUserFrequency(exactPrefixMatched).prefix(8) {
                appendCandidate(phrase, consumed: fullConsumed)
            }

            let composedTrailing = composeWithTrailingPrefix(syllables: syllables, trailingPrefix: remainder)
            for sentence in composedTrailing.prefix(4) {
                appendCandidate(sentence, consumed: fullConsumed)
            }

            let fuzzyPrefixMatched = matchingPhrasesForSyllablesPlusPrefix(
                syllables: syllables,
                trailingPrefix: remainder,
                allowFuzzy: true
            )
            for phrase in sortByUserFrequency(fuzzyPrefixMatched).prefix(4) {
                appendCandidate(phrase, consumed: fullConsumed)
            }
        }

        // 3. Continuous multi-word (2-3+ words) DP sentence composition (exact + fuzzy)
        //    (e.g. "woxiangxiugai" -> "我想修改", "womengmingtiankaishi" -> "我们明天开始")
        if syllables.count >= 2 && remainder.isEmpty {
            for composed in composeSentences(syllables: syllables, maxResults: 3) {
                appendCandidate(composed, consumed: fullConsumed)
            }
        }

        // 4. 简拼 (Initials) phrase matches + multi-word continuous 简拼 (e.g. "srf" -> "输入法", "wmxz" -> "我们现在")
        if !cleaned.contains("'"), compactClean.count >= 2, compactClean.count <= 8 {
            if let initPhrases = initialsToPhrases[compactClean] {
                // Crowded initials like "jc" (经常/检查/监测) need more than a handful of slots,
                // otherwise a real word that is already in the lexicon stays unreachable.
                for phrase in sortByUserFrequency(initPhrases).prefix(24) {
                    appendCandidate(phrase, consumed: fullConsumed)
                }
            }
            if compactClean.count >= 4 {
                for composedInit in composeInitialsSentence(compactClean, maxResults: 6) {
                    appendCandidate(composedInit, consumed: fullConsumed)
                }
            }
        }

        // 5. Partial prefix phrase matches (longest prefix first, exact then fuzzy) so selecting
        //    word 1 of a 2-3 word continuous buffer commits word 1 and keeps remaining words composing.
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
                let fuzzyPrefix = fuzzyPhraseMatches(for: prefixSyls, includeExact: false)
                for item in fuzzyPrefix.prefix(3) {
                    appendCandidate(item.phrase, consumed: consumed)
                }
            }
            // When trailing remainder is still incomplete, also offer the full composed prefix up to syllables
            if !remainder.isEmpty {
                let consumed = consumedLength(in: rawInput, forSyllables: syllables)
                for composedPrefix in composeSentences(syllables: syllables, maxResults: 2) {
                    appendCandidate(composedPrefix, consumed: consumed)
                }
            }
        }

        // A single typed syllable owns the whole candidate budget: its homophone list must stay
        // complete, otherwise rare characters (e.g. 赋 under "fu") can never be reached.
        let isSingleSyllable = syllables.count == 1 && remainder.isEmpty

        // 6. Leading syllable single-character candidates (exact top chars, then fuzzy neighbors, then remaining exact)
        //    A single syllable can carry 50+ homophones (e.g. "ji" -> 56 characters), so for a
        //    single-syllable input the exact homophone list is never truncated: otherwise rare
        //    characters such as 赋 ("fu") would be impossible to select.
        if let firstSyl = syllables.first {
            let consumed = isSingleSyllable
                ? fullConsumed
                : consumedLength(in: rawInput, forSyllables: [firstSyl])
            let exactChars = sortByUserFrequency(syllableToChars[firstSyl] ?? [])
            let fuzzyChars = fuzzySingleChars(for: firstSyl, maxCount: 8)
            let leadingExactCount = min(8, exactChars.count)

            if isSingleSyllable {
                // A complete syllable can stand for a whole word: after the top characters,
                // offer the words that start with it ("tian" -> 天赋 / 天气 / 添加), so a word
                // can be picked by its first syllable alone.
                for ch in exactChars.prefix(4) {
                    appendCandidate(ch, consumed: consumed)
                }
                for phrase in sortByUserFrequency(firstSyllableToPhrases[firstSyl] ?? []).prefix(8) {
                    appendCandidate(phrase, consumed: consumed)
                }
                for ch in exactChars.dropFirst(4).prefix(max(0, leadingExactCount - 4)) {
                    appendCandidate(ch, consumed: consumed)
                }
            } else {
                for ch in exactChars.prefix(leadingExactCount) {
                    appendCandidate(ch, consumed: consumed)
                    if results.count >= limit - 1 { break }
                }
            }
            if results.count < limit - 1 {
                for ch in sortByUserFrequency(fuzzyChars) {
                    appendCandidate(ch, consumed: consumed)
                    if results.count >= limit - 1 { break }
                }
            }
            if exactChars.count > leadingExactCount {
                for ch in exactChars.dropFirst(leadingExactCount) {
                    appendCandidate(ch, consumed: consumed)
                    if !isSingleSyllable, results.count >= limit - 1 { break }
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

        // Anything the user has actually tapped outranks an untapped lexicon word.
        // Untapped words keep the order they were found in, which is the lexicon frequency order.
        if !selectionTaps.isEmpty {
            let boosted = results.enumerated().filter { usageScore($0.element.text) > 0 }
            if !boosted.isEmpty {
                let ranked = boosted.sorted { lhs, rhs in
                    let ls = usageScore(lhs.element.text)
                    let rs = usageScore(rhs.element.text)
                    if ls != rs { return ls > rs }
                    return lhs.offset < rhs.offset
                }.map(\.element)
                let rest = results.filter { usageScore($0.text) == 0 }
                results = ranked + rest
            }
        }

        // Single-syllable input keeps its complete homophone list (see step 6); every other
        // input is capped at `limit`.
        if !isSingleSyllable, results.count > limit {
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

    /// Beam-DP multi-word Chinese sentence composer: supports 2-3+ word continuous input
    /// with both exact and fuzzy phrase transitions, returning top distinct compositions.
    private func composeSentences(
        syllables: [String],
        maxResults: Int = 3,
        allowCharacterGlue: Bool = false
    ) -> [String] {
        let n = syllables.count
        guard n >= 2 else { return [] }

        let beamWidth = max(2, maxResults)
        struct BeamEntry {
            let score: Int
            let text: String
        }
        var dp: [[BeamEntry]] = Array(repeating: [], count: n + 1)
        dp[0] = [BeamEntry(score: 0, text: "")]

        func insertBeam(_ bucket: inout [BeamEntry], entry: BeamEntry) {
            if let existingIdx = bucket.firstIndex(where: { $0.text == entry.text }) {
                if entry.score > bucket[existingIdx].score {
                    bucket[existingIdx] = entry
                    bucket.sort { $0.score > $1.score }
                }
                return
            }
            bucket.append(entry)
            bucket.sort { $0.score > $1.score }
            if bucket.count > beamWidth {
                bucket.removeLast()
            }
        }

        for i in 0..<n where !dp[i].isEmpty {
            let maxSpan = min(5, n - i)
            var matchedExactPhrase = false
            for span in stride(from: maxSpan, through: 2, by: -1) {
                let slice = Array(syllables[i..<(i + span)])
                let key = slice.joined(separator: "'")
                if let phrases = exactKeyToPhrases[key] {
                    let topPhrases = sortByUserFrequency(phrases).prefix(2)
                    for (rank, phrase) in topPhrases.enumerated() {
                        let boost = min(20, Int(usageScore(phrase).rounded()))
                        let gain = span * 32 + boost - rank * 3
                        for base in dp[i] {
                            insertBeam(&dp[i + span], entry: BeamEntry(score: base.score + gain, text: base.text + phrase))
                        }
                        matchedExactPhrase = true
                    }
                }
                let fuzzyMatches = fuzzyPhraseMatches(for: slice, includeExact: false)
                for (rank, item) in fuzzyMatches.prefix(2).enumerated() {
                    let boost = min(16, Int(usageScore(item.phrase).rounded()))
                    let gain = span * 24 - item.distance * 5 + boost - rank * 3
                    for base in dp[i] {
                        insertBeam(&dp[i + span], entry: BeamEntry(score: base.score + gain, text: base.text + item.phrase))
                    }
                }
            }
            // Bare characters are not words. Only glue them when a caller explicitly asks;
            // the candidate strip must not lead with inventions such as 里品 or 础啦.
            if allowCharacterGlue, let chars = syllableToChars[syllables[i]] {
                let topChars = sortByUserFrequency(chars).prefix(2)
                for (rank, ch) in topChars.enumerated() {
                    let boost = min(10, Int(usageScore(ch).rounded()))
                    let gain = (matchedExactPhrase ? 5 : 8) + boost - rank * 2
                    for base in dp[i] {
                        insertBeam(&dp[i + 1], entry: BeamEntry(score: base.score + gain, text: base.text + ch))
                    }
                }
            } else if allowCharacterGlue, let fuzzyFallback = fuzzySingleChars(for: syllables[i], maxCount: 1).first {
                for base in dp[i] {
                    insertBeam(&dp[i + 1], entry: BeamEntry(score: base.score + 3, text: base.text + fuzzyFallback))
                }
            }
        }

        return dp[n].prefix(maxResults).map(\.text).filter { !$0.isEmpty }
    }

    /// Composes a continuous multi-word sentence when the final syllable is still an incomplete prefix
    /// (e.g. `woxiangxiug` -> `我想修改`, `womengmingt` -> `我们明天`).
    private func composeWithTrailingPrefix(syllables: [String], trailingPrefix: String) -> [String] {
        let n = syllables.count
        guard n >= 2, !trailingPrefix.isEmpty else { return [] }

        var out: [String] = []
        var seen: Set<String> = []
        let maxTail = min(3, n - 1)
        for tailLen in stride(from: maxTail, through: 1, by: -1) {
            let tailSyls = Array(syllables[(n - tailLen)..<n])
            let tailExact = matchingPhrasesForSyllablesPlusPrefix(
                syllables: tailSyls,
                trailingPrefix: trailingPrefix,
                allowFuzzy: false
            )
            let tailFuzzy = tailExact.isEmpty
                ? matchingPhrasesForSyllablesPlusPrefix(syllables: tailSyls, trailingPrefix: trailingPrefix, allowFuzzy: true)
                : []
            let tailCandidates = sortByUserFrequency(tailExact.isEmpty ? tailFuzzy : tailExact)
            guard !tailCandidates.isEmpty else { continue }

            let headSyls = Array(syllables[0..<(n - tailLen)])
            let headTexts: [String]
            if headSyls.count == 1 {
                // A single character plus a real word is still a made-up compound.
                headTexts = []
            } else {
                var heads: [String] = []
                let headKey = headSyls.joined(separator: "'")
                if let direct = exactKeyToPhrases[headKey] {
                    heads.append(contentsOf: sortByUserFrequency(direct).prefix(2))
                }
                for f in fuzzyPhraseMatches(for: headSyls, includeExact: false).prefix(2) where !heads.contains(f.phrase) {
                    heads.append(f.phrase)
                }
                for c in composeSentences(syllables: headSyls, maxResults: 2) where !heads.contains(c) {
                    heads.append(c)
                }
                headTexts = heads
            }

            for head in headTexts.prefix(2) {
                for tail in tailCandidates.prefix(2) {
                    let combined = head + tail
                    if seen.insert(combined).inserted {
                        out.append(combined)
                        if out.count >= 4 { return out }
                    }
                }
            }
        }
        return out
    }

    /// Composes 2-3 word continuous 简拼 initials (e.g. `wmxz` -> `我们现在`, `wxxg` -> `我想修改`).
    private func composeInitialsSentence(_ compact: String, maxResults: Int = 6) -> [String] {
        let chars = Array(compact)
        let n = chars.count
        guard n >= 4, n <= 8 else { return [] }

        struct Entry {
            let score: Int
            let text: String
        }
        var dp: [[Entry]] = Array(repeating: [], count: n + 1)
        dp[0] = [Entry(score: 0, text: "")]

        for i in 0..<n where !dp[i].isEmpty {
            let maxSpan = min(4, n - i)
            for span in stride(from: maxSpan, through: 2, by: -1) {
                let chunk = String(chars[i..<(i + span)])
                guard let words = initialsToPhrases[chunk], !words.isEmpty else { continue }
                let topWords = sortByUserFrequency(words).prefix(3)
                for (rank, w) in topWords.enumerated() {
                    let boost = min(15, Int(usageScore(w).rounded()))
                    let gain = span * 20 + boost - rank * 3
                    for base in dp[i] {
                        let candidate = Entry(score: base.score + gain, text: base.text + w)
                        if !dp[i + span].contains(where: { $0.text == candidate.text }) {
                            dp[i + span].append(candidate)
                        }
                    }
                }
                dp[i + span].sort { $0.score > $1.score }
                if dp[i + span].count > maxResults {
                    dp[i + span] = Array(dp[i + span].prefix(maxResults))
                }
            }
        }

        return dp[n].prefix(maxResults).map(\.text).filter { !$0.isEmpty }
    }

    private func matchingPhrasesForSyllablesPlusPrefix(
        syllables: [String],
        trailingPrefix: String,
        allowFuzzy: Bool
    ) -> [String] {
        var matches: [String] = []
        let targetCount = syllables.count + 1
        let fuzzyPrefixes = allowFuzzy ? Self.fuzzyPrefixVariants(trailingPrefix) : [trailingPrefix]
        for entry in allPhrases where entry.syls.count == targetCount {
            let headMatches: Bool
            if !allowFuzzy {
                headMatches = Array(entry.syls.prefix(syllables.count)) == syllables
            } else {
                var allOk = true
                var anyFuzzy = false
                for idx in 0..<syllables.count {
                    guard let dist = Self.fuzzySyllableDistance(syllables[idx], entry.syls[idx]) else {
                        allOk = false
                        break
                    }
                    if dist > 0 { anyFuzzy = true }
                }
                let tailExact = entry.syls[syllables.count].hasPrefix(trailingPrefix)
                let tailFuzzy = fuzzyPrefixes.contains { entry.syls[syllables.count].hasPrefix($0) }
                if allOk && tailFuzzy && (anyFuzzy || !tailExact) {
                    matches.append(entry.phrase)
                }
                continue
            }
            if headMatches, entry.syls[syllables.count].hasPrefix(trailingPrefix) {
                matches.append(entry.phrase)
            }
        }
        return matches
    }

    // MARK: - Fuzzy Pinyin Helpers

    private func fuzzyPhraseMatches(for syllables: [String], includeExact: Bool) -> [(phrase: String, distance: Int)] {
        let canonicalKey = syllables.map(Self.fuzzyCanonical).joined(separator: "'")
        guard let bucket = fuzzyKeyToPhrases[canonicalKey], !bucket.isEmpty else { return [] }
        var matched: [(phrase: String, distance: Int, order: Int)] = []
        var seen: Set<String> = []
        for (order, entry) in bucket.enumerated() where entry.syls.count == syllables.count {
            var totalDist = 0
            var ok = true
            for idx in 0..<syllables.count {
                guard let d = Self.fuzzySyllableDistance(syllables[idx], entry.syls[idx]) else {
                    ok = false
                    break
                }
                totalDist += d
            }
            guard ok else { continue }
            if !includeExact && totalDist == 0 { continue }
            if seen.insert(entry.phrase).inserted {
                matched.append((entry.phrase, totalDist, order))
            }
        }
        matched.sort { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            let lf = usageScore(lhs.phrase)
            let rf = usageScore(rhs.phrase)
            if lf != rf { return lf > rf }
            return lhs.order < rhs.order
        }
        return matched.map { ($0.phrase, $0.distance) }
    }

    private func fuzzySingleChars(for syllable: String, maxCount: Int) -> [String] {
        let bucket = fuzzyBucketToSyllables[Self.fuzzyCanonical(syllable)] ?? []
        let neighbors = bucket.filter { cand in
            cand != syllable && Self.fuzzySyllableDistance(syllable, cand) != nil
        }
        guard !neighbors.isEmpty else { return [] }
        var out: [String] = []
        var seen: Set<String> = []
        for rank in 0..<4 {
            for syl in neighbors {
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

    private static func splitInitialFinal(_ syl: String) -> (initial: String, final: String) {
        if syl.hasPrefix("zh") || syl.hasPrefix("ch") || syl.hasPrefix("sh") {
            let idx = syl.index(syl.startIndex, offsetBy: 2)
            return (String(syl[..<idx]), String(syl[idx...]))
        }
        if let first = syl.first, "bpmfdtnlgkhjqxrzcsyw".contains(first) {
            let idx = syl.index(after: syl.startIndex)
            return (String(first), String(syl[idx...]))
        }
        return ("", syl)
    }

    /// Coarse canonical bucket key for O(1) fuzzy lookup (always validated by `fuzzySyllableDistance`
    /// so non-transitive pairs like `n` vs `r` never false-match).
    private static func fuzzyCanonical(_ syl: String) -> String {
        let (ini, fin) = splitInitialFinal(syl)
        let normIni: String
        switch ini {
        case "zh": normIni = "z"
        case "ch": normIni = "c"
        case "sh": normIni = "s"
        case "n", "r": normIni = "l"
        case "h": normIni = "f"
        default: normIni = ini
        }
        let normFin: String
        if fin.hasSuffix("ang") {
            normFin = String(fin.dropLast(1)) // ang -> an, iang -> ian, uang -> uan
        } else if fin.hasSuffix("eng") {
            normFin = String(fin.dropLast(1)) // eng -> en
        } else if fin.hasSuffix("ing") {
            normFin = String(fin.dropLast(1)) // ing -> in
        } else {
            normFin = fin
        }
        return normIni + normFin
    }

    /// Exact bidirectional fuzzy syllable distance:
    /// `z↔zh`, `c↔ch`, `s↔sh`, `l↔n`, `r↔l`, `f↔h`,
    /// `an↔ang`, `en↔eng`, `in↔ing`, `ian↔iang`, `uan↔uang`.
    private static func fuzzySyllableDistance(_ a: String, _ b: String) -> Int? {
        if a == b { return 0 }
        let (ia, fa) = splitInitialFinal(a)
        let (ib, fb) = splitInitialFinal(b)

        let iniDist: Int
        if ia == ib {
            iniDist = 0
        } else if isFuzzyInitialPair(ia, ib) {
            iniDist = 1
        } else {
            return nil
        }

        let finDist: Int
        if fa == fb {
            finDist = 0
        } else if isFuzzyFinalPair(fa, fb) {
            finDist = 1
        } else {
            return nil
        }

        return iniDist + finDist
    }

    private static func isFuzzyInitialPair(_ a: String, _ b: String) -> Bool {
        switch (a, b) {
        case ("z", "zh"), ("zh", "z"),
             ("c", "ch"), ("ch", "c"),
             ("s", "sh"), ("sh", "s"),
             ("l", "n"), ("n", "l"),
             ("r", "l"), ("l", "r"),
             ("f", "h"), ("h", "f"):
            return true
        default:
            return false
        }
    }

    private static func isFuzzyFinalPair(_ a: String, _ b: String) -> Bool {
        switch (a, b) {
        case ("an", "ang"), ("ang", "an"),
             ("en", "eng"), ("eng", "en"),
             ("in", "ing"), ("ing", "in"),
             ("ian", "iang"), ("iang", "ian"),
             ("uan", "uang"), ("uang", "uan"):
            return true
        default:
            return false
        }
    }

    private static func fuzzyPrefixVariants(_ prefix: String) -> [String] {
        var variants = [prefix]
        let swaps: [(String, String)] = [
            ("zh", "z"), ("z", "zh"),
            ("ch", "c"), ("c", "ch"),
            ("sh", "s"), ("s", "sh"),
            ("n", "l"), ("l", "n"),
            ("r", "l"), ("l", "r"),
            ("f", "h"), ("h", "f"),
        ]
        for (from, to) in swaps where prefix.hasPrefix(from) {
            if from.count == 1 && (prefix.hasPrefix("zh") || prefix.hasPrefix("ch") || prefix.hasPrefix("sh")) {
                continue
            }
            let replaced = to + prefix.dropFirst(from.count)
            if !variants.contains(replaced) {
                variants.append(replaced)
            }
        }
        return variants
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
        guard items.count > 1, !selectionTaps.isEmpty else { return items }
        return items.enumerated().sorted { lhs, rhs in
            let lf = usageScore(lhs.element)
            let rf = usageScore(rhs.element)
            if lf != rf { return lf > rf }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}
