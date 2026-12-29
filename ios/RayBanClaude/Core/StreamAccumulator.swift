import Foundation

/// Puts the event stream of the Claude API back together into a complete answer
/// and reports new text the moment it arrives.
struct StreamAccumulator {
    enum Event: Equatable {
        case text(String)
        /// A tool on Anthropic's side (web search) has started
        case serverTool(String)
        case finished
    }

    struct StreamError: Error, Equatable {
        let type: String
    }

    private var blocks: [Int: [String: Any]] = [:]
    private var partialInput: [Int: String] = [:]
    private(set) var stopReason = ""
    private(set) var usage: [String: Any] = [:]
    private(set) var isFinished = false

    /// Content blocks in the original order – must go back to Claude unchanged within a turn
    var content: [[String: Any]] { blocks.keys.sorted().compactMap { blocks[$0] } }

    /// One line of the stream ("data: {…}"); everything else is ignored
    mutating func consume(line: String) throws -> Event? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return try consume(json)
    }

    private mutating func consume(_ json: [String: Any]) throws -> Event? {
        let index = json["index"] as? Int ?? 0
        switch json["type"] as? String {
        case "message_start":
            merge(usage: (json["message"] as? [String: Any])?["usage"])
        case "content_block_start":
            guard let block = json["content_block"] as? [String: Any] else { return nil }
            blocks[index] = block
            if block["type"] as? String == "server_tool_use" { return .serverTool(block["name"] as? String ?? "") }
            if block["type"] as? String == "text", let text = block["text"] as? String, !text.isEmpty { return .text(text) }
        case "content_block_delta":
            return apply(delta: json["delta"] as? [String: Any] ?? [:], to: index)
        case "content_block_stop":
            if let partial = partialInput.removeValue(forKey: index), !partial.isEmpty,
               let data = partial.data(using: .utf8), let input = try? JSONSerialization.jsonObject(with: data) {
                blocks[index]?["input"] = input
            }
        case "message_delta":
            if let reason = (json["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
            merge(usage: json["usage"])
        case "message_stop":
            isFinished = true
            return .finished
        case "error":
            throw StreamError(type: (json["error"] as? [String: Any])?["type"] as? String ?? "unknown")
        default:
            break // ping and future events
        }
        return nil
    }

    private mutating func apply(delta: [String: Any], to index: Int) -> Event? {
        func append(_ key: String, _ value: Any?) {
            guard let value = value as? String else { return }
            let existing = blocks[index]?[key] as? String ?? ""
            blocks[index]?[key] = existing + value
        }
        switch delta["type"] as? String {
        case "text_delta":
            append("text", delta["text"])
            return (delta["text"] as? String).flatMap { $0.isEmpty ? nil : .text($0) }
        case "thinking_delta":
            append("thinking", delta["thinking"])
        case "signature_delta":
            append("signature", delta["signature"])
        case "input_json_delta":
            partialInput[index, default: ""] += delta["partial_json"] as? String ?? ""
        case "citations_delta":
            if let citation = delta["citation"] {
                let existing = blocks[index]?["citations"] as? [Any] ?? []
                blocks[index]?["citations"] = existing + [citation]
            }
        default:
            break
        }
        return nil
    }

    /// Token counts in the stream are cumulative → the newest value counts
    private mutating func merge(usage new: Any?) {
        guard let new = new as? [String: Any] else { return }
        for (key, value) in new where !(value is NSNull) { usage[key] = value }
    }
}
