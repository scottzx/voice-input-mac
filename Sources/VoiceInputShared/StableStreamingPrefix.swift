import Foundation

/// Monotonic LocalAgreement-2 streaming filter for non-streaming ASR models (e.g. SenseVoice).
///
/// Guarantees that emitted partial transcripts **strictly grow forward** (every emitted string
/// starts with the previously emitted string), eliminating backward jumps and punctuation flicker
/// while the user is still speaking. Any earlier homophone/punctuation revision is deferred to
/// the utterance-end draft/polish pass.
public struct StableStreamingPrefix: Sendable, Equatable {
    public private(set) var committed: String = ""
    private var previousHypothesis: String = ""

    private static let trailingUnstablePunctuation = CharacterSet(charactersIn: "，。、！？；：,.!?;: \t\n")

    public init() {}

    public mutating func reset() {
        committed = ""
        previousHypothesis = ""
    }

    /// Feeds a new full-utterance ASR hypothesis and returns an updated monotonically growing
    /// prefix if new characters were confirmed by two consecutive passes, else `nil`.
    public mutating func ingest(_ rawHypothesis: String) -> String? {
        let cleaned = Self.stripTrailingUnstablePunctuation(rawHypothesis)
        guard !cleaned.isEmpty else { return nil }

        let prev = previousHypothesis
        previousHypothesis = cleaned
        guard !prev.isEmpty else {
            // Wait for the second pass to confirm a stable prefix before emitting.
            return nil
        }

        let agreed = Self.longestCommonPrefix(prev, cleaned)
        let agreedChars = Array(agreed)
        let committedChars = Array(committed)

        // Require at least 2 confirmed characters before first emission to avoid 1-char false starts.
        if committedChars.isEmpty {
            guard agreedChars.count >= 2 else { return nil }
            committed = agreed
            return committed
        }

        guard agreedChars.count > committedChars.count else {
            return nil
        }

        if agreed.hasPrefix(committed) {
            committed = agreed
            return committed
        }

        // If an earlier character shifted slightly between passes, still only append confirmed
        // tail characters past `committed.count` so the live box never deletes/jumps backwards.
        // Require the tail immediately before `committed.count` (last 1 char) to still align, or
        // wait until the hypothesis stabilizes.
        let anchorIndex = committedChars.count - 1
        if agreedChars[anchorIndex] == committedChars[anchorIndex] {
            let newTail = String(agreedChars[committedChars.count...])
            guard !newTail.isEmpty else { return nil }
            committed += newTail
            return committed
        }

        return nil
    }

    static func stripTrailingUnstablePunctuation(_ text: String) -> String {
        var scalars = text.unicodeScalars
        while let last = scalars.last, trailingUnstablePunctuation.contains(last) {
            scalars.removeLast()
        }
        return String(scalars)
    }

    static func longestCommonPrefix(_ lhs: String, _ rhs: String) -> String {
        let a = Array(lhs)
        let b = Array(rhs)
        let limit = min(a.count, b.count)
        var i = 0
        while i < limit && a[i] == b[i] {
            i += 1
        }
        return String(a[0..<i])
    }
}
