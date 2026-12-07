import Foundation

/// Deterministic user-maintained replacement map for domain/proper-noun ASR typos
/// (e.g. `元购工场 => 原构工场`, `克劳德 => Claude`). Longest keys apply first.
public struct HotwordRule: Codable, Equatable, Hashable, Sendable {
    public var wrong: String
    public var correct: String

    public init(wrong: String, correct: String) {
        self.wrong = wrong
        self.correct = correct
    }
}

public enum HotwordDictionary {
    /// Parses lines in `错词 => 正确词`, `错词 -> 正确词`, or `错词 = 正确词` format.
    /// Blank lines and `#` comments are ignored. Duplicate keys keep the last entry.
    public static func parse(_ text: String) -> [HotwordRule] {
        var order: [String] = []
        var map: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let (wrong, correct) = splitRule(line) else { continue }
            guard !wrong.isEmpty, !correct.isEmpty, wrong != correct else { continue }
            if map[wrong] == nil {
                order.append(wrong)
            }
            map[wrong] = correct
        }
        return order.compactMap { key in
            map[key].map { HotwordRule(wrong: key, correct: $0) }
        }
    }

    public static func format(_ rules: [HotwordRule]) -> String {
        rules.map { "\($0.wrong) => \($0.correct)" }.joined(separator: "\n")
    }

    /// Applies rules deterministically, longest `wrong` phrase first to avoid partial collisions.
    public static func apply(_ text: String, rules: [HotwordRule]) -> String {
        guard !text.isEmpty, !rules.isEmpty else { return text }
        let sorted = rules.sorted {
            if $0.wrong.count != $1.wrong.count {
                return $0.wrong.count > $1.wrong.count
            }
            return $0.wrong < $1.wrong
        }
        var result = text
        for rule in sorted where !rule.wrong.isEmpty && rule.wrong != rule.correct {
            result = result.replacingOccurrences(of: rule.wrong, with: rule.correct)
        }
        return result
    }

    public static func apply(_ text: String, rawRules: String) -> String {
        apply(text, rules: parse(rawRules))
    }

    private static func splitRule(_ line: String) -> (String, String)? {
        for separator in ["=>", "->", "→", "="] {
            if let range = line.range(of: separator) {
                let left = line[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let right = line[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                return (left, right)
            }
        }
        return nil
    }
}
