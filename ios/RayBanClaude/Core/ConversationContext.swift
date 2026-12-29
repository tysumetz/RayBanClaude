import Foundation

/// What was said so far – short enough to stay fast and cheap, long enough for follow-up questions.
struct ConversationContext {
    struct Turn {
        let question: String
        var answer: String
        let image: Data?
        let date: Date
    }

    private(set) var turns: [Turn] = []
    private let maxTurns = 12
    private let maxCharacters = 9_000
    /// Photos stay in the conversation this long ("and what does the other one cost?")
    private let imageLifetime: TimeInterval = 180

    mutating func add(question: String, answer: String, image: Data? = nil, at date: Date = Date()) {
        turns.append(Turn(question: question, answer: answer, image: image, date: date))
        if turns.count > maxTurns { turns.removeFirst(turns.count - maxTurns) }
        while turns.count > 1, turns.reduce(0, { $0 + $1.question.count + $1.answer.count }) > maxCharacters { turns.removeFirst() }
    }

    mutating func reset() { turns.removeAll() }

    /// Only the newest photo is sent again, and only while it is fresh
    func messages(now: Date = Date()) -> [[String: Any]] {
        let imageIndex = turns.lastIndex { $0.image != nil && now.timeIntervalSince($0.date) < imageLifetime }
        return turns.enumerated().flatMap { index, turn -> [[String: Any]] in
            var content: [[String: Any]] = []
            if index == imageIndex, let image = turn.image { content.append(Self.imageBlock(image)) }
            content.append(["type": "text", "text": turn.question.isEmpty ? "(Photo)" : turn.question])
            return [
                ["role": "user", "content": content],
                ["role": "assistant", "content": [["type": "text", "text": turn.answer.isEmpty ? "(No answer.)" : turn.answer]]],
            ]
        }
    }

    static func imageBlock(_ jpeg: Data) -> [String: Any] {
        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]]
    }
}
