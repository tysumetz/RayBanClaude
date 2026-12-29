import Foundation

/// Current loudness of the microphone and of the voice (0…1) for the animated orb.
/// Written from the audio thread, read by the display – hence a lock and no UI updates.
final class AudioLevels: @unchecked Sendable {
    static let shared = AudioLevels()

    private let lock = NSLock()
    private var microphone: Float = 0
    private var voice: Float = 0
    private var voiceUpdated = Date.distantPast

    func setMicrophone(rms: Float) {
        let level = Self.normalize(rms)
        lock.lock(); defer { lock.unlock() }
        microphone += (level - microphone) * (level > microphone ? 0.6 : 0.2)
    }

    func setVoice(_ level: Float) {
        lock.lock(); defer { lock.unlock() }
        voice = min(max(level, 0), 1)
        voiceUpdated = Date()
    }

    var microphoneLevel: Float {
        lock.lock(); defer { lock.unlock() }
        return microphone
    }

    /// Falls off by itself if no new value arrives (the built-in voice only reports the start of each word)
    var voiceLevel: Float {
        lock.lock(); defer { lock.unlock() }
        let age = Float(Date().timeIntervalSince(voiceUpdated))
        return voice * max(0, 1 - age * 3)
    }

    /// -50 dB … -10 dB → 0…1
    static func normalize(_ rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        return min(max((20 * log10(rms) + 50) / 40, 0), 1)
    }
}
