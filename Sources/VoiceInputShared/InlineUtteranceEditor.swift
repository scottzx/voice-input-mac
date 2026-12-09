import Foundation

/// Stage of an utterance emitted by `DictationSessionEngine` and consumed by `InlineUtteranceEditor`.
public enum UtteranceStage: String, Codable, Equatable, Sendable {
    /// Monotonically growing live partial emitted while the user is still speaking.
    case partial
    /// Immediate raw ASR (+ hotwords) draft emitted right after speech ends, before LLM polish.
    case draft
    /// Final committed text (polished or unpolished). Empty `text` means a stray partial was cancelled.
    case final
}

/// Platform-agnostic inline edit instruction produced by `InlineUtteranceEditor`.
public enum InlineTextOperation: Equatable, Sendable {
    /// Append text directly at the caret with zero backspaces (used by monotonic `.partial`).
    case insert(String)
    /// Delete `deleteCount` trailing characters before the caret, then insert `insertText`.
    case replace(deleteCount: Int, insertText: String)
}

/// Shared inline streaming & in-place polishing state machine used identically by
/// both the iOS Keyboard Extension and macOS `AppState`.
///
/// Enforces:
/// - Pure forward append (`deleteCount == 0`) for monotonic `.partial` updates;
/// - Minimal common-prefix diff for `.draft` / `.final` in-place revisions;
/// - Safe context verification so moving the cursor or switching apps never deletes user text.
public final class InlineUtteranceEditor {
    public struct LastCommitted: Equatable, Sendable {
        public let rawASR: String
        public let finalText: String
        public let usedLLM: Bool
    }

    public private(set) var activeUtterance: (id: String, text: String)?
    public private(set) var lastCommitted: LastCommitted?
    /// Exact trailing substring to be deleted by the most recent `.replace` operation returned by
    /// `apply(...)` or `restoreLastRawASR(...)`, allowing macOS `TextInserter` to perform atomic
    /// AX range selection + single `⌘V` instead of blasting dozens of Backspace keystrokes.
    public private(set) var lastReplacedText: String?

    private var pendingDrafts: [String: String] = [:]
    private var completedIds: [String] = []
    private let maxTrackedDrafts = 12
    private let maxCompletedIds = 32

    public init() {}

    public func reset() {
        activeUtterance = nil
        pendingDrafts.removeAll()
        completedIds.removeAll()
        lastCommitted = nil
        lastReplacedText = nil
    }

    /// Freezes any currently composing utterance (e.g., when user presses Return, Backspace,
    /// switches apps, or starts typing manually) so subsequent edits never delete across it.
    public func commitActive() {
        guard let current = activeUtterance else { return }
        pendingDrafts[current.id] = current.text
        if pendingDrafts.count > maxTrackedDrafts {
            pendingDrafts.removeAll(keepingCapacity: true)
            pendingDrafts[current.id] = current.text
        }
        activeUtterance = nil
    }

    /// Processes an incoming utterance update and returns the exact edit operation to perform,
    /// or `nil` if no text mutation is needed (or if context verification rejected deletion).
    ///
    /// - Parameter verifyTrailingText: Closure returning `true` only when the host text field
    ///   is confirmed to still end with the given `oldText` right before the caret.
    public func apply(
        utteranceId: String,
        stage: UtteranceStage,
        rawASR: String,
        text: String,
        usedLLM: Bool,
        verifyTrailingText: (_ oldText: String) -> Bool
    ) -> InlineTextOperation? {
        lastReplacedText = nil
        switch stage {
        case .partial:
            guard !completedIds.contains(utteranceId), !text.isEmpty else { return nil }
            return applyInline(text, utteranceId: utteranceId, verifyTrailingText: verifyTrailingText)

        case .draft:
            guard !completedIds.contains(utteranceId), !text.isEmpty else { return nil }
            // `.draft` is only emitted right before LLM polish (`.final`). If partial streaming
            // already inserted text and `.draft` requires a large backward rewrite (> 4 deletes),
            // defer the destructive replace to `.final` so we perform one clean rewrite instead of
            // two back-to-back multi-backspace waves.
            if let current = activeUtterance, current.id == utteranceId, !text.hasPrefix(current.text) {
                if case .replace(let deleteCount, _) = Self.minimalDiff(from: current.text, to: text),
                   deleteCount > 4 {
                    lastCommitted = LastCommitted(rawASR: rawASR, finalText: current.text, usedLLM: false)
                    return nil
                }
            }
            let op = applyInline(text, utteranceId: utteranceId, verifyTrailingText: verifyTrailingText)
            lastCommitted = LastCommitted(rawASR: rawASR, finalText: text, usedLLM: false)
            return op

        case .final:
            markCompleted(utteranceId)
            if let current = activeUtterance, current.id == utteranceId {
                activeUtterance = nil
                pendingDrafts.removeValue(forKey: utteranceId)
                if text.isEmpty {
                    guard verifyTrailingText(current.text) else { return nil }
                    lastReplacedText = current.text
                    return .replace(deleteCount: current.text.count, insertText: "")
                }
                if text == current.text {
                    lastCommitted = LastCommitted(rawASR: rawASR, finalText: text, usedLLM: usedLLM)
                    return nil
                }
                if text.hasPrefix(current.text) {
                    let suffix = String(text.dropFirst(current.text.count))
                    lastCommitted = LastCommitted(rawASR: rawASR, finalText: text, usedLLM: usedLLM)
                    return suffix.isEmpty ? nil : .insert(suffix)
                }
                guard verifyTrailingText(current.text) else { return nil }
                lastCommitted = LastCommitted(rawASR: rawASR, finalText: text, usedLLM: usedLLM)
                return recordMinimalDiff(from: current.text, to: text)
            }

            if let draftText = pendingDrafts.removeValue(forKey: utteranceId) {
                guard activeUtterance == nil, !text.isEmpty else { return nil }
                if text == draftText {
                    lastCommitted = LastCommitted(rawASR: rawASR, finalText: text, usedLLM: usedLLM)
                    return nil
                }
                guard verifyTrailingText(draftText) else { return nil }
                lastCommitted = LastCommitted(rawASR: rawASR, finalText: text, usedLLM: usedLLM)
                return recordMinimalDiff(from: draftText, to: text)
            }

            guard !text.isEmpty else { return nil }
            commitActive()
            lastCommitted = LastCommitted(rawASR: rawASR, finalText: text, usedLLM: usedLLM)
            return .insert(text)
        }
    }

    /// Computes a safe restore operation reverting the last LLM-polished utterance back to raw ASR.
    public func restoreLastRawASR(
        verifyTrailingText: (_ oldText: String) -> Bool
    ) -> InlineTextOperation? {
        lastReplacedText = nil
        commitActive()
        guard let last = lastCommitted, last.usedLLM, last.rawASR != last.finalText else {
            return nil
        }
        guard verifyTrailingText(last.finalText) else { return nil }
        lastCommitted = nil
        return recordMinimalDiff(from: last.finalText, to: last.rawASR)
    }

    private func recordMinimalDiff(from oldText: String, to newText: String) -> InlineTextOperation? {
        let op = Self.minimalDiff(from: oldText, to: newText)
        if case .replace(let deleteCount, _) = op, deleteCount > 0 {
            lastReplacedText = String(oldText.suffix(deleteCount))
        }
        return op
    }

    public static func minimalDiff(from oldText: String, to newText: String) -> InlineTextOperation? {
        guard oldText != newText else { return nil }
        let oldChars = Array(oldText)
        let newChars = Array(newText)
        var common = 0
        let limit = min(oldChars.count, newChars.count)
        while common < limit && oldChars[common] == newChars[common] {
            common += 1
        }
        let deleteCount = oldChars.count - common
        let insertTail = common < newChars.count ? String(newChars[common...]) : ""
        if deleteCount == 0 {
            return insertTail.isEmpty ? nil : .insert(insertTail)
        }
        return .replace(deleteCount: deleteCount, insertText: insertTail)
    }

    private func applyInline(
        _ newText: String,
        utteranceId: String,
        verifyTrailingText: (_ oldText: String) -> Bool
    ) -> InlineTextOperation? {
        if let current = activeUtterance {
            if current.id == utteranceId {
                guard newText != current.text else { return nil }
                // Pure forward append: zero backspaces, immune to host context lag.
                if newText.hasPrefix(current.text) {
                    let suffix = String(newText.dropFirst(current.text.count))
                    guard !suffix.isEmpty else { return nil }
                    activeUtterance = (id: utteranceId, text: newText)
                    return .insert(suffix)
                }
                guard verifyTrailingText(current.text) else { return nil }
                activeUtterance = (id: utteranceId, text: newText)
                return recordMinimalDiff(from: current.text, to: newText)
            } else {
                commitActive()
            }
        }
        activeUtterance = (id: utteranceId, text: newText)
        return .insert(newText)
    }

    private func markCompleted(_ id: String) {
        if !completedIds.contains(id) {
            completedIds.append(id)
            if completedIds.count > maxCompletedIds {
                completedIds.removeFirst(completedIds.count - maxCompletedIds)
            }
        }
    }
}
