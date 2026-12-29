import Foundation

/// How much thinking a question needs
enum ModelTier: String, Codable, CaseIterable {
    /// Quick facts, phone actions, small talk
    case fast
    /// Everything normal
    case balanced
    /// "Think hard about this"
    case deep

    /// Model line at Anthropic – the exact model is looked up, not hard-coded
    var line: String {
        switch self {
        case .fast: return "haiku"
        case .balanced: return "sonnet"
        case .deep: return "opus"
        }
    }
}

/// Picks the right brain for a question (setting "Automatic")
enum ModelRouter {
    struct Decision: Equatable {
        let tier: ModelTier
        let effort: String
    }

    static let automatic = "auto"

    private static let deepPhrases = [
        "think hard", "think harder", "think deeply", "think really hard", "think carefully", "think long", "deep dive", "take your time", "really think", "use your best brain",
    ]
    private static let researchPhrases = ["research", "look into", "find out everything", "investigate"]
    /// Hints that a wrong quick answer would be bad
    private static let carefulWords: Set<String> = [
        "brainstorm", "strategy", "compare", "analyze", "analyse", "explain", "why", "plan", "business", "pitch", "client", "invest", "contract", "legal", "law", "tax", "taxes",
        "doctor", "medicine", "medication", "symptom", "symptoms", "pain", "heart", "chest", "dose", "pills", "blood", "should", "better", "best", "worst", "difference", "advice",
        "write", "draft", "email", "idea", "ideas", "calculate", "percent", "code", "error", "fix", "help", "recommend", "price", "cost", "cheaper", "news", "latest", "today", "tonight",
        "current", "currently", "open", "score", "stock", "weather", "traffic", "near", "nearby", "website", "review", "reviews", "search", "google",
    ]
    private static let actionStarts = [
        "call", "text", "message", "remind me", "set a reminder", "set an alarm", "wake me", "set a timer", "navigate", "take me to", "directions to", "drive to", "remember", "forget", "where am i",
        "save this photo", "take a photo", "take a picture",
    ]
    private static let quickStarts: Set<String> = ["who", "what", "whats", "whos", "when", "where", "wheres", "how", "is", "are", "was", "did", "does", "do", "can", "hi", "hello", "hey", "thanks", "thank", "good", "yes", "no", "okay"]
    private static let maxQuickWords = 10

    static func decide(question: String, hasImage: Bool) -> Decision {
        let words = TextMatch.words(question)
        let text = words.joined(separator: " ")
        if deepPhrases.contains(where: text.contains) { return Decision(tier: .deep, effort: "high") }
        if researchPhrases.contains(where: text.contains) { return Decision(tier: .balanced, effort: "medium") }
        if hasImage { return Decision(tier: .balanced, effort: "low") }
        if actionStarts.contains(where: { text == $0 || text.hasPrefix($0 + " ") }), words.count <= 25 {
            return Decision(tier: .fast, effort: "low")
        }
        let careful = words.contains(where: carefulWords.contains)
        if !careful, words.count <= maxQuickWords, let first = words.first, quickStarts.contains(first) {
            return Decision(tier: .fast, effort: "low")
        }
        return Decision(tier: .balanced, effort: "low")
    }
}

/// Models currently offered by Anthropic, one per line. Refreshed from the API so the app doesn't go stale.
struct ModelCatalog: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let id: String
        let name: String
        let line: String
        let supportsEffort: Bool
        let canDisableThinking: Bool
    }

    var entries: [Entry]
    var fetched: Date

    /// Used until the first refresh (state: December 2026)
    static let builtIn = ModelCatalog(entries: [
        Entry(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", line: "haiku", supportsEffort: true, canDisableThinking: true),
        Entry(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", line: "sonnet", supportsEffort: true, canDisableThinking: false),
        Entry(id: "claude-opus-5-6", name: "Claude Opus 5.6", line: "opus", supportsEffort: true, canDisableThinking: false),
    ], fetched: .distantPast)

    func entry(for tier: ModelTier) -> Entry {
        entries.first { $0.line == tier.line }
            ?? Self.builtIn.entries.first { $0.line == tier.line }
            ?? Self.builtIn.entries[1]
    }

    func entry(id: String) -> Entry {
        entries.first { $0.id == id } ?? Self.builtIn.entries.first { $0.id == id }
            ?? Entry(id: id, name: id, line: Self.line(ofUnknown: id), supportsEffort: true, canDisableThinking: false)
    }

    private static func line(ofUnknown id: String) -> String {
        ModelTier.allCases.map(\.line).first { id.contains($0) } ?? "sonnet"
    }

    /// Newest active model of each line from the answer of `GET /v1/models`. Nil if nothing usable is in it.
    static func parse(_ data: Data, now: Date) -> ModelCatalog? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["data"] as? [[String: Any]] else { return nil }
        var newest: [String: (created: String, entry: Entry)] = [:]
        for model in models {
            guard let id = model["id"] as? String, let line = model["line"] as? String,
                  ModelTier.allCases.contains(where: { $0.line == line }) else { continue }
            if let lifecycle = model["lifecycle"] as? String, lifecycle != "active" { continue }
            let created = model["created_at"] as? String ?? ""
            if let existing = newest[line], existing.created >= created { continue }
            let capabilities = model["capabilities"] as? [String: Any]
            let effort = capabilities?["effort"] as? [String: Any]
            let thinking = (capabilities?["thinking"] as? [String: Any])?["types"] as? [String: Any]
            let entry = Entry(
                id: id, name: model["display_name"] as? String ?? id, line: line,
                supportsEffort: effort?["supported"] as? Bool ?? false,
                canDisableThinking: (thinking?["disabled"] as? [String: Any])?["supported"] as? Bool ?? false
            )
            newest[line] = (created, entry)
        }
        guard !newest.isEmpty else { return nil }
        let entries = ModelTier.allCases.compactMap { newest[$0.line]?.entry }
        return ModelCatalog(entries: entries, fetched: now)
    }
}
