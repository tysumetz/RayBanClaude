import Foundation

/// How Bluetooth audio is set up for the glasses (Settings → Language & Voice → Voice quality).
enum VoiceQuality: String, Codable, CaseIterable, Identifiable {
    /// Glasses microphone + call audio (HFP) all the time – the behaviour before this setting existed.
    case standard
    /// Glasses speakers in high quality (A2DP), microphone = iPhone.
    case highQualityPhoneMic
    /// Glasses microphone for listening, switches to high quality (A2DP) only while J.A.R.V.i.S. speaks.
    case highQualityWhileSpeaking

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "Standard"
        case .highQualityPhoneMic: return "High quality, iPhone mic"
        case .highQualityWhileSpeaking: return "High quality while speaking (experimental)"
        }
    }

    var footer: String {
        switch self {
        case .standard:
            return "Standard: the glasses microphone stays open, so iOS keeps the glasses in phone-call mode and the voice sounds muffled."
        case .highQualityPhoneMic:
            return "High quality, iPhone mic: the voice plays in full quality on the glasses, but \"Hey Jarvis\" is heard by the iPhone microphone – keep the phone uncovered, not deep in a pocket."
        case .highQualityWhileSpeaking:
            return "Experimental: listens through the glasses and switches to full quality only while J.A.R.V.i.S. speaks. Each switch takes a moment, listening may not resume while the iPhone is locked, and it falls back to Standard if the glasses camera reports a problem."
        }
    }
}

/// Which engine reads Claude's answers aloud (only for answers spoken by the iPhone itself –
/// in PC mode with an ElevenLabs voice set in the dashboard, the PC sends the audio).
enum VoiceEngine: String, Codable, CaseIterable, Identifiable {
    /// Phonon on the iPhone (free, offline after a one-time download, English only)
    case natural
    /// The built-in iPhone voice (AVSpeechSynthesizer)
    case apple
    /// ElevenLabs (paid, needs a key)
    case elevenLabs

    var id: String { rawValue }

    var label: String {
        switch self {
        case .natural: return "Natural (free, on the iPhone)"
        case .apple: return "iPhone voice"
        case .elevenLabs: return "ElevenLabs"
        }
    }
}

/// A selectable natural voice. The ids are voice names of Phonon.
struct NaturalVoiceOption: Identifiable, Hashable {
    let id: String
    let name: String

    static let all: [NaturalVoiceOption] = [
        NaturalVoiceOption(id: "en_gb_Hugh", name: "Hugh – British, male"),
        NaturalVoiceOption(id: "en_gb_Maeve", name: "Maeve – British, female"),
        NaturalVoiceOption(id: "en_us_Easton", name: "Easton – American, male"),
        NaturalVoiceOption(id: "en_us_Miles", name: "Miles – American, male"),
        NaturalVoiceOption(id: "en_us_Zoey", name: "Zoey – American, female"),
        NaturalVoiceOption(id: "en_us_Juniper", name: "Juniper – American, female"),
    ]

    static let defaultId = "en_gb_Hugh"
    static let speedRange: ClosedRange<Double> = 0.8...1.4
}
