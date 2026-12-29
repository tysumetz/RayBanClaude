import Foundation

/// Simple requests the iPhone answers itself – instantly, free and without internet.
/// When in doubt, nothing is recognized here and Claude answers.
enum LocalCommand: Equatable {
    case time
    case date
    case stop
    case repeatLast
    case newConversation
    case timer(seconds: Int)
    case cancelTimers

    private static let timePhrases: Set<String> = [
        "what time is it", "whats the time", "what is the time", "what time is it now", "what time is it right now", "tell me the time", "do you have the time", "time",
    ]
    private static let datePhrases: Set<String> = [
        "whats the date", "what is the date", "whats todays date", "what is todays date", "what day is it", "what day is it today", "what is the date today", "whats the date today",
        "what day is today", "whats today", "todays date",
    ]
    private static let stopPhrases: Set<String> = [
        "stop", "stop it", "stop talking", "cancel", "cancel that", "never mind", "nevermind", "be quiet", "quiet", "shut up", "thats enough", "enough", "forget it", "stop please", "okay stop", "ok stop",
    ]
    private static let repeatPhrases: Set<String> = ["repeat that", "say that again", "can you repeat that", "what did you say", "repeat", "come again", "say it again"]
    private static let newPhrases: Set<String> = ["new conversation", "start a new conversation", "start over", "clear the conversation", "reset the conversation"]
    private static let cancelTimerPhrases: Set<String> = ["cancel the timer", "cancel my timer", "stop the timer", "cancel timer", "cancel all timers", "cancel my timers", "stop my timer"]

    static func parse(_ text: String) -> LocalCommand? {
        var words = TextMatch.words(text)
        // "Hey Jarvis, what time is it please"
        while let first = words.first, ["please", "jarvis", "hey"].contains(first) { words.removeFirst() }
        while words.count > 1, let last = words.last, ["please", "jarvis"].contains(last) { words.removeLast() }
        let phrase = words.joined(separator: " ")
        guard !phrase.isEmpty else { return nil }
        if timePhrases.contains(phrase) { return .time }
        if datePhrases.contains(phrase) { return .date }
        if stopPhrases.contains(phrase) { return .stop }
        if repeatPhrases.contains(phrase) { return .repeatLast }
        if newPhrases.contains(phrase) { return .newConversation }
        if cancelTimerPhrases.contains(phrase) { return .cancelTimers }
        return timerSeconds(words).map { .timer(seconds: $0) }
    }

    /// "set a timer for 1 hour and 20 minutes" – only plain timers, anything with a name goes to Claude
    private static func timerSeconds(_ words: [String]) -> Int? {
        var rest = words
        for lead in [["can", "you"], ["could", "you"]] where rest.starts(with: lead) { rest.removeFirst(lead.count) }
        let starts = [["set", "a", "timer", "for"], ["set", "timer", "for"], ["start", "a", "timer", "for"], ["timer", "for"], ["set", "me", "a", "timer", "for"], ["start", "timer", "for"]]
        var duration: [String]?
        if let start = starts.first(where: { rest.starts(with: $0) }) {
            duration = Array(rest.dropFirst(start.count))
        } else if let last = rest.last, last == "timer" {
            // "set a 10 minute timer"
            var middle = Array(rest.dropLast())
            for lead in [["set", "me", "a"], ["set", "a"], ["start", "a"], ["set"], ["start"]] where middle.starts(with: lead) {
                middle.removeFirst(lead.count)
                duration = middle
                break
            }
        }
        guard let duration, !duration.isEmpty else { return nil }
        var total = 0.0
        var number: Double?
        for word in duration {
            if word == "and" { continue }
            if word == "half", let current = number { number = current + 0.5; continue }
            if ["a", "an"].contains(word) {
                if number == nil { number = 1 }
                continue
            }
            if let value = value(of: word) {
                number = combine(number, value)
                continue
            }
            let factor: Double
            switch word {
            case "second", "seconds", "sec", "secs": factor = 1
            case "minute", "minutes", "min", "mins": factor = 60
            case "hour", "hours", "hr", "hrs": factor = 3600
            default: return nil // unknown word → let Claude understand it
            }
            guard let current = number else { return nil }
            total += current * factor
            number = nil
        }
        guard number == nil, total >= 1, total <= 24 * 3600 else { return nil }
        return Int(total.rounded())
    }

    private static let numberWords: [String: Double] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90,
    ]

    private static func value(of word: String) -> Double? { Double(word) ?? numberWords[word] }

    /// "twenty five" → 25
    private static func combine(_ current: Double?, _ value: Double) -> Double {
        if let current, current >= 20, current.truncatingRemainder(dividingBy: 10) == 0, value < 10 { return current + value }
        return value
    }

    // MARK: Spoken answers

    static func spokenTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        "It's \(format("h:mm a", date, timeZone))."
    }

    static func spokenDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        "It's \(format("EEEE, MMMM d", date, timeZone))."
    }

    static func spokenDuration(_ seconds: Int) -> String {
        let parts = [(seconds / 3600, "hour"), (seconds % 3600 / 60, "minute"), (seconds % 60, "second")]
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return parts.joined(separator: " and ")
    }

    private static func format(_ pattern: String, _ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
