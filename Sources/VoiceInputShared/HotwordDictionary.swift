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

/// Built-in post-ASR replacement preset categories shared between macOS and iOS.
/// Only includes high-precision phonetic misrecognitions with minimal false-positive risk.
public enum HotwordPresetCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case appleAndDevices
    case devAndAI
    case brandAndProduct
    case latinGarbled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleAndDevices: return "苹果与数码设备"
        case .devAndAI: return "开发与 AI 术语"
        case .brandAndProduct: return "品牌与高频专名"
        case .latinGarbled: return "英文术语纠错"
        }
    }

    public var subtitle: String {
        switch self {
        case .appleAndDevices: return "Mac端、MacBook、iPhone、灵动岛、AirPods、TestFlight"
        case .devAndAI: return "Claude、GitHub、Swift、Xcode、OpenAI、ChatGPT、Codex"
        case .brandAndProduct: return "一芥、原构工场、飞书、macOS、iOS"
        case .latinGarbled: return "GitHub、Xcode、TestFlight、Provisioning Profile、Qwen3 ASR、SenseVoice"
        }
    }

    public var rules: [HotwordRule] {
        switch self {
        case .appleAndDevices:
            return [
                HotwordRule(wrong: "麦克端", correct: "Mac端"),
                HotwordRule(wrong: "迈克端", correct: "Mac端"),
                HotwordRule(wrong: "麦客端", correct: "Mac端"),
                HotwordRule(wrong: "m克", correct: "Mac"),
                HotwordRule(wrong: "麦克布克", correct: "MacBook"),
                HotwordRule(wrong: "爱疯", correct: "iPhone"),
                HotwordRule(wrong: "艾尔波特", correct: "AirPods"),
                HotwordRule(wrong: "灵动导", correct: "灵动岛"),
                HotwordRule(wrong: "玲珑岛", correct: "灵动岛"),
                HotwordRule(wrong: "特斯弗莱", correct: "TestFlight"),
                HotwordRule(wrong: "泰斯弗莱", correct: "TestFlight"),
            ]
        case .devAndAI:
            return [
                HotwordRule(wrong: "克劳德", correct: "Claude"),
                HotwordRule(wrong: "吉特哈布", correct: "GitHub"),
                HotwordRule(wrong: "斯威夫特", correct: "Swift"),
                HotwordRule(wrong: "艾克斯扣", correct: "Xcode"),
                HotwordRule(wrong: "欧盆AI", correct: "OpenAI"),
                HotwordRule(wrong: "查特GPT", correct: "ChatGPT"),
                HotwordRule(wrong: "查特吉皮提", correct: "ChatGPT"),
                HotwordRule(wrong: "吉米尼", correct: "Gemini"),
                HotwordRule(wrong: "派森", correct: "Python"),
                HotwordRule(wrong: "泰尔斯凯", correct: "Tailscale"),
                HotwordRule(wrong: "安提重力", correct: "Antigravity"),
                HotwordRule(wrong: "口德克斯", correct: "Codex"),
            ]
        case .brandAndProduct:
            return [
                HotwordRule(wrong: "一界智能", correct: "一芥智能"),
                HotwordRule(wrong: "一介智能", correct: "一芥智能"),
                HotwordRule(wrong: "一界", correct: "一芥"),
                HotwordRule(wrong: "一介", correct: "一芥"),
                HotwordRule(wrong: "元购工场", correct: "原构工场"),
                HotwordRule(wrong: "费书", correct: "飞书"),
                HotwordRule(wrong: "微辛", correct: "微信"),
                HotwordRule(wrong: "麦克欧斯", correct: "macOS"),
                HotwordRule(wrong: "艾欧斯", correct: "iOS"),
            ]
        case .latinGarbled:
            return [
                HotwordRule(wrong: "provising profilefile", correct: "Provisioning Profile"),
                HotwordRule(wrong: "que3ASR0.6B", correct: "Qwen3 ASR 0.6B"),
                HotwordRule(wrong: "qui3ASR0.6B", correct: "Qwen3 ASR 0.6B"),
                HotwordRule(wrong: "apple arant", correct: "Apple Accelerate"),
                HotwordRule(wrong: "sense voice", correct: "SenseVoice"),
                HotwordRule(wrong: "web socket", correct: "WebSocket"),
                HotwordRule(wrong: "iphone15B", correct: "iPhone 15 Pro"),
                HotwordRule(wrong: "git have", correct: "GitHub"),
                HotwordRule(wrong: "t flight", correct: "TestFlight"),
                HotwordRule(wrong: "que3ASR", correct: "Qwen3 ASR"),
                HotwordRule(wrong: "qui3ASR", correct: "Qwen3 ASR"),
                HotwordRule(wrong: "excode", correct: "Xcode"),
                HotwordRule(wrong: "metal", correct: "Metal"),
            ]
        }
    }
}

public enum HotwordDictionary {
    /// Built-in preset rules for the given enabled categories, deduplicated in category order.
    public static func builtInRules(for categories: [HotwordPresetCategory]) -> [HotwordRule] {
        var seen: Set<String> = []
        var out: [HotwordRule] = []
        for category in HotwordPresetCategory.allCases where categories.contains(category) {
            for rule in category.rules {
                let key = normalizedKey(rule.wrong)
                if seen.insert(key).inserted {
                    out.append(rule)
                }
            }
        }
        return out
    }

    /// Merges enabled built-in presets with user-maintained custom rules.
    /// Custom rules take precedence over built-in rules with the same `wrong` key.
    public static func mergedRules(
        enabledBuiltInCategories: [HotwordPresetCategory],
        customRawText: String
    ) -> [HotwordRule] {
        var order: [String] = []
        var map: [String: HotwordRule] = [:]

        for rule in builtInRules(for: enabledBuiltInCategories) {
            let key = normalizedKey(rule.wrong)
            if map[key] == nil { order.append(key) }
            map[key] = rule
        }
        for rule in parse(customRawText) {
            let key = normalizedKey(rule.wrong)
            if map[key] == nil { order.append(key) }
            map[key] = rule
        }
        return order.compactMap { map[$0] }
    }

    /// Convenience formatted string combining enabled built-in presets + custom rules.
    public static func mergedRawText(
        enabledBuiltInCategories: [HotwordPresetCategory],
        customRawText: String
    ) -> String {
        format(mergedRules(enabledBuiltInCategories: enabledBuiltInCategories, customRawText: customRawText))
    }

    /// Parses lines in `错词 => 正确词`, `错词 -> 正确词`, or `错词 = 正确词` format.
    /// Blank lines and `#` comments are ignored. Duplicate keys keep the last entry.
    public static func parse(_ text: String) -> [HotwordRule] {
        var order: [String] = []
        var map: [String: HotwordRule] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let (wrong, correct) = splitRule(line) else { continue }
            guard !wrong.isEmpty, !correct.isEmpty, wrong != correct else { continue }
            let key = normalizedKey(wrong)
            if map[key] == nil {
                order.append(key)
            }
            map[key] = HotwordRule(wrong: wrong, correct: correct)
        }
        return order.compactMap { map[$0] }
    }

    public static func format(_ rules: [HotwordRule]) -> String {
        rules.map { "\($0.wrong) => \($0.correct)" }.joined(separator: "\n")
    }

    /// Applies rules deterministically, longest `wrong` phrase first to avoid partial collisions.
    /// Rules containing ASCII letters match case-insensitively (e.g. `m克` matches `M克`).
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
            if containsASCIILetter(rule.wrong) {
                result = result.replacingOccurrences(of: rule.wrong, with: rule.correct, options: .caseInsensitive)
            } else {
                result = result.replacingOccurrences(of: rule.wrong, with: rule.correct)
            }
        }
        return result
    }

    public static func apply(_ text: String, rawRules: String) -> String {
        apply(text, rules: parse(rawRules))
    }

    private static func normalizedKey(_ wrong: String) -> String {
        containsASCIILetter(wrong) ? wrong.lowercased() : wrong
    }

    private static func containsASCIILetter(_ s: String) -> Bool {
        s.unicodeScalars.contains { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }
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
