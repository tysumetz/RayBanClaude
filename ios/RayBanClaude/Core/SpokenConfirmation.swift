import Foundation

/// Understands "yes" and "no" before calls, messages and approvals.
///
/// Only a clear yes counts. A new request that merely contains a word like "call" or "go"
/// must never confirm the action that is still waiting.
enum SpokenConfirmation {
    private static let yesWords: Set<String> = [
        "yes", "yeah", "yep", "yup", "sure", "okay", "ok", "allow", "approve", "approved", "confirm", "confirmed", "absolutely", "correct",
        "ja", "jawohl", "klar", "gerne", "erlauben", "si", "dale", "claro", "listo", "permitir", "vale", "adelante",
    ]
    /// Short orders that also mean yes, but only when nothing else is said
    private static let yesPhrases: Set<String> = [
        "do it", "go ahead", "go for it", "send it", "send", "call", "call him", "call her", "call them", "start", "start it", "go", "please do", "lets go", "sounds good", "looks good", "thats right",
    ]
    private static let noWords: Set<String> = [
        "no", "nope", "nah", "dont", "stop", "cancel", "never", "deny", "reject", "wait", "wrong", "nein", "nicht", "stopp", "abbrechen", "cancelar", "cancela", "nunca",
    ]
    private static let fillers: Set<String> = ["please", "jarvis", "hey", "thanks", "thank", "you", "do", "it", "that", "thats", "go", "ahead", "send", "call", "him", "her", "them", "now", "the", "start", "fine", "good"]
    private static let longestNo = 5

    /// true = yes, false = no, nil = something else
    static func answer(in text: String) -> Bool? {
        let words = TextMatch.words(text)
        guard !words.isEmpty else { return nil }
        if words.count <= longestNo, words.contains(where: noWords.contains) { return false } // when in doubt, no
        if yesPhrases.contains(words.joined(separator: " ")) { return true }
        let hasYes = words.contains(where: yesWords.contains)
        return hasYes && words.allSatisfy { yesWords.contains($0) || fillers.contains($0) } ? true : nil
    }
}
