import Foundation

/// Detects the wake word “Hey Jarvis” in the speech recognition text
/// and returns the rest of the sentence as the command.
///
/// “Jarvis” alone is deliberately not enough – otherwise every mention would trigger it.
/// The list contains typical mishearings by the speech recognizer.
enum WakeWord {
    struct Match: Equatable {
        /// The actual command starts here in the original text
        let commandStart: String.Index
    }

    /// Word sequences (already normalized: lowercase, no accents)
    static let phrases: [[String]] = {
        let names = ["jarvis", "jarvus", "jervis", "javis", "jarves", "jarvas", "gervais", "jarviss"]
        let greetings = ["hey", "hay", "hi", "hello", "ok", "okay", "yo"]
        return greetings.flatMap { greeting in names.map { [greeting, $0] } }
    }()

    /// Helps the speech recognizer spell these words correctly
    static let contextualStrings = ["Hey Jarvis", "Jarvis"]

    /// Display text in the app
    static let displayName = "“Hey Jarvis”"

    static func normalize(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US")).lowercased()
    }

    /// Earliest wake word in the text, or nil
    static func match(in text: String) -> Match? {
        var words: [(word: String, range: Range<String.Index>)] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { substring, range, _, _ in
            if let substring { words.append((normalize(substring), range)) }
        }
        for start in words.indices {
            for phrase in phrases where start + phrase.count <= words.count {
                let candidate = words[start..<(start + phrase.count)].map(\.word)
                if candidate == phrase {
                    return Match(commandStart: words[start + phrase.count - 1].range.upperBound)
                }
            }
        }
        return nil
    }

    /// Command after the wake word, without leading punctuation (“Hey Jarvis, what do you see?” → “what do you see?”)
    static func command(in text: String) -> String? {
        guard let match = match(in: text) else { return nil }
        let trimSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return String(text[match.commandStart...]).trimmingCharacters(in: trimSet)
    }

    /// Does J.A.R.V.i.S. say its own name in this text? Then hearing it is no interruption.
    static func isSpoken(in text: String) -> Bool { match(in: text) != nil }
}
