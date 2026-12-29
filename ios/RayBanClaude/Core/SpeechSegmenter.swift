import Foundation

/// Cuts a streamed answer into pieces that can be spoken straight away.
///
/// The first piece may already end at a comma so J.A.R.V.I.S. starts talking early;
/// afterwards only whole sentences are spoken, which sounds natural.
struct SpeechSegmenter {
    /// Shortest first piece that may end at a comma or similar
    private let minFirstClause = 24
    /// Without any punctuation, cut at a space after this many characters
    private let maxSegment = 240

    private var buffer: [Character] = []
    private var emittedAnything = false

    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…"]
    private static let clauseEnds: Set<Character> = [",", ";", ":", "—", "–"]
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]"]
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "ave", "blvd", "rd", "vs", "etc", "approx", "no", "dept", "inc", "ltd", "co",
    ]

    /// Add new text; returns every piece that is ready to be spoken.
    mutating func feed(_ delta: String) -> [String] {
        buffer.append(contentsOf: delta)
        var pieces: [String] = []
        while let end = nextBoundary() {
            let raw = String(buffer[0..<end])
            buffer.removeFirst(end)
            let piece = Self.speakable(raw)
            if !piece.isEmpty {
                pieces.append(piece)
                emittedAnything = true
            }
        }
        return pieces
    }

    /// The answer is complete – returns the rest.
    mutating func finish() -> String? {
        let piece = Self.speakable(String(buffer))
        buffer.removeAll()
        guard !piece.isEmpty else { return nil }
        emittedAnything = true
        return piece
    }

    /// Splits a finished text in one go.
    static func split(_ text: String) -> [String] {
        var segmenter = SpeechSegmenter()
        var pieces = segmenter.feed(text)
        if let rest = segmenter.finish() { pieces.append(rest) }
        return pieces
    }

    /// Index just behind the next piece, or nil if more text is needed
    private func nextBoundary() -> Int? {
        for index in buffer.indices {
            let character = buffer[index]
            if character == "\n" { return index + 1 }
            if Self.sentenceEnds.contains(character) {
                var end = index + 1
                while end < buffer.count, Self.sentenceEnds.contains(buffer[end]) || Self.closers.contains(buffer[end]) { end += 1 }
                // The next character must be known: "3.5" and "J.A.R" are not sentence ends
                guard end < buffer.count else { return nil }
                if buffer[end].isWhitespace, !(character == "." && isAbbreviation(endingAt: index)) { return end + 1 }
            } else if !emittedAnything, Self.clauseEnds.contains(character), index + 1 >= minFirstClause,
                      index + 1 < buffer.count, buffer[index + 1].isWhitespace {
                return index + 2
            }
        }
        if buffer.count > maxSegment, let space = buffer.prefix(maxSegment).lastIndex(where: { $0.isWhitespace }), space > 0 {
            return space + 1
        }
        return nil
    }

    private func isAbbreviation(endingAt dot: Int) -> Bool {
        var start = dot
        while start > 0, !buffer[start - 1].isWhitespace { start -= 1 }
        let word = String(buffer[start..<dot]).lowercased().trimmingCharacters(in: .punctuationCharacters)
        if word.count == 1, word.first?.isLetter == true, word != "i" { return true }
        // "p.m.", "J.A.R.V.I.S.", "U.S."
        if word.contains("."), word.contains(where: \.isLetter), !word.contains("/") { return word.split(separator: ".").allSatisfy { $0.count == 1 } }
        // List number at the start: "1. First …"
        if !word.isEmpty, word.allSatisfy(\.isNumber), start == 0, word.count <= 2 { return true }
        return Self.abbreviations.contains(word)
    }

    /// Text without characters that must not be read aloud
    static func speakable(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"https?://\S+"#, with: "the link", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[*_`#]+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^\s*[-•]\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "J.A.R.V.I.S.", with: "Jarvis", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "J.A.R.V.I.S", with: "Jarvis", options: .caseInsensitive)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.contains { $0.isLetter || $0.isNumber } ? text : ""
    }
}
