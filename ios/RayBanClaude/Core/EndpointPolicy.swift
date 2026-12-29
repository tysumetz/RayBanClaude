import Foundation

/// Decides how long to wait after the last word before a question counts as finished.
///
/// Complete-sounding questions go out quickly; if the sentence clearly is not over
/// ("remind me to …", "and …", "um"), J.A.R.V.I.S. waits longer.
enum EndpointPolicy {
    static let defaultPause: TimeInterval = 0.75
    private static let shortest: TimeInterval = 0.5
    private static let longest: TimeInterval = 3.0
    private static let midSentenceExtra: TimeInterval = 1.1
    private static let commaExtra: TimeInterval = 0.6
    private static let numberExtra: TimeInterval = 0.4
    private static let singleWordExtra: TimeInterval = 0.5

    /// Words after which almost always something follows
    private static let openWords: Set<String> = [
        "and", "or", "but", "so", "because", "if", "when", "while", "that", "which", "who", "than", "then", "like",
        "the", "a", "an", "my", "your", "his", "her", "their", "our", "this", "these", "those", "some", "any",
        "to", "for", "with", "from", "of", "in", "on", "at", "by", "about", "into", "between", "near", "around",
        "is", "are", "was", "were", "am", "be", "can", "could", "should", "would", "will", "does", "do", "did",
        "i", "im", "ive", "id", "we", "very", "really", "just", "also", "maybe", "um", "uh", "uhm", "hmm", "er", "well", "okay", "ok",
        "whats", "wheres", "hows", "lets", "say", "tell", "text", "call", "remind", "set",
    ]
    /// Phrases that end in an open word but are complete
    private static let completeEndings = [
        "what is this", "what is that", "who is this", "read this", "like this", "look at this", "where am i", "who am i", "how are you", "what can you do",
        "what should i do", "turn it on", "come on", "hold on", "go on", "im in", "log in", "what time is it", "about this", "look at that", "say that", "do that",
        "thats okay", "its okay", "yes i do", "yes i am", "i think so", "how do i look", "what do i do", "what is it for", "what is it about", "looking at", "talking about",
        "where is it at", "around", "nearby",
    ]
    private static let singleWordCommands: Set<String> = ["stop", "cancel", "yes", "no", "yeah", "nope", "thanks", "pause", "quiet", "hello", "hi", "hey", "repeat"]

    static func pause(after text: String, base: TimeInterval) -> TimeInterval {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = TextMatch.words(trimmed)
        guard let last = words.last else { return base }

        if words.count == 1 {
            return singleWordCommands.contains(last) ? shortest : clamp(base + singleWordExtra)
        }
        let joined = words.joined(separator: " ")
        if !completeEndings.contains(where: { joined == $0 || joined.hasSuffix(" " + $0) }) {
            if openWords.contains(last) { return clamp(base + midSentenceExtra) }
            if trimmed.hasSuffix(",") || trimmed.hasSuffix("…") || trimmed.hasSuffix("-") { return clamp(base + commaExtra) }
        }
        // Phone numbers, amounts: digits often come in groups
        if last.allSatisfy(\.isNumber) { return clamp(base + numberExtra) }
        return clamp(base)
    }

    private static func clamp(_ value: TimeInterval) -> TimeInterval { min(max(value, shortest), longest) }
}

/// Shared word helpers (lowercase, no accents, no punctuation)
enum TextMatch {
    static func normalize(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    static func words(_ text: String) -> [String] {
        tokens(text).map(\.normalized)
    }

    /// Words in their original spelling together with the normalized form
    static func tokens(_ text: String) -> [(original: String, normalized: String)] {
        text.split(whereSeparator: { $0.isWhitespace })
            .map { (original: String($0), normalized: normalize(String($0))) }
            .filter { !$0.normalized.isEmpty }
    }
}
