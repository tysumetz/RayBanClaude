import Foundation

/// Keeps J.A.R.V.I.S. from hearing and answering itself, and finds out whether you interrupted it.
///
/// While it is speaking, the microphone also picks up its own voice. Everything that matches
/// the words just spoken is ignored; only new words count as you talking.
enum EchoGuard {
    struct Interruption: Equatable {
        /// So many recognized words belong to its own voice – your words start after them
        let skipWords: Int
        let text: String
    }

    private static let stopWords: Set<String> = ["stop", "wait", "cancel", "quiet", "enough", "pause", "jarvis"]
    private static let stopPhrases: [[String]] = [["hold", "on"], ["never", "mind"], ["shut", "up"], ["be", "quiet"], ["thats", "enough"]]
    private static let minNovelWords = 3
    private static let minNovelShare = 0.6

    /// - Parameter natural: also react to normal talking, not just "stop", "wait", … (only sensible with the
    ///   glasses or a headset – a loudspeaker next to the microphone causes too many false alarms)
    static func interruption(heard: String, spoken: String, natural: Bool) -> Interruption? {
        let tokens = TextMatch.tokens(heard)
        guard !tokens.isEmpty else { return nil }
        let words = tokens.map(\.normalized)
        let known = Set(TextMatch.words(spoken))

        func result(from index: Int) -> Interruption {
            Interruption(skipWords: index, text: tokens[index...].map(\.original).joined(separator: " "))
        }

        for index in words.indices {
            if stopWords.contains(words[index]), !known.contains(words[index]) { return result(from: index) }
            for phrase in stopPhrases where index + phrase.count <= words.count {
                if Array(words[index..<(index + phrase.count)]) == phrase, !phrase.allSatisfy(known.contains) { return result(from: index) }
            }
        }

        guard natural else { return nil }
        let isNovel = words.map { word in !known.contains { similar($0, word) } }
        for index in words.indices where isNovel[index] {
            let tail = isNovel[index...]
            let novel = tail.filter { $0 }.count
            if novel >= minNovelWords, Double(novel) / Double(tail.count) >= minNovelShare { return result(from: index) }
        }
        return nil
    }

    /// Your words without its own voice in front
    static func strip(_ heard: String, skipWords: Int) -> String {
        TextMatch.tokens(heard).dropFirst(skipWords).map(\.original).joined(separator: " ")
    }

    /// Is this text just the tail of what J.A.R.V.I.S. said itself?
    static func isEcho(_ heard: String, of spoken: String) -> Bool {
        let words = TextMatch.words(heard)
        guard words.count >= 3 else { return false }
        let spokenWords = TextMatch.words(spoken)
        // In the same order – otherwise a normal follow-up with common words would be swallowed
        var position = 0
        var matched = 0
        for word in words {
            if let found = spokenWords[position...].firstIndex(where: { similar($0, word) }), found - position < 4 || matched == 0 {
                matched += 1
                position = found + 1
            }
        }
        return Double(matched) / Double(words.count) >= 0.8
    }

    /// Same word, or a longer one with a single misheard letter
    static func similar(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let x = Array(a), y = Array(b)
        guard min(x.count, y.count) >= 5, abs(x.count - y.count) <= 1 else { return false }
        var i = 0, j = 0, edits = 0
        while i < x.count, j < y.count {
            if x[i] == y[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if x.count > y.count { i += 1 } else if y.count > x.count { j += 1 } else { i += 1; j += 1 }
        }
        return edits + (x.count - i) + (y.count - j) <= 1
    }
}
