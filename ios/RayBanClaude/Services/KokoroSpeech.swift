import Foundation
import FluidAudio
import Network

/// Kokoro-82M text-to-speech on the iPhone (CoreML via FluidAudio's `KokoroAneManager`).
///
/// The model is NOT bundled with the app: it is downloaded once (Settings → Language & Voice)
/// into Application Support/fluidaudio (FluidAudio's default on iOS) and loaded from there afterwards.
/// Until then – and whenever loading or synthesis fails – the app speaks with the Apple voice.
@MainActor
final class KokoroSpeech: ObservableObject {
    static let shared = KokoroSpeech()

    enum State: Equatable {
        case notDownloaded
        case downloading(Double)
        /// Downloaded earlier, not loaded into memory yet
        case downloaded
        case loading
        case ready
        case failed(String)

        var label: String {
            switch self {
            case .notDownloaded: return "Not downloaded"
            case .downloading(let fraction): return "Downloading … \(Int(fraction * 100)) %"
            case .downloaded: return "Downloaded"
            case .loading: return "Loading …"
            case .ready: return "Ready"
            case .failed(let message): return message
            }
        }
    }

    @Published private(set) var state: State

    private var manager: KokoroAneManager?
    private var loadTask: Task<Bool, Never>?
    private var monitor: NWPathMonitor?
    /// Set after the first complete download – the files then stay in Application Support
    private static let downloadedKey = "KokoroModelDownloaded"
    private static let crashKey = "KokoroLoadAttempts"

    private init() {
        state = UserDefaults.standard.bool(forKey: Self.downloadedKey) ? .downloaded : .notDownloaded
    }

    var isDownloaded: Bool {
        switch state {
        case .notDownloaded, .downloading: return false
        case .failed: return UserDefaults.standard.bool(forKey: Self.downloadedKey)
        case .downloaded, .loading, .ready: return true
        }
    }

    var isReady: Bool { state == .ready }

    /// Download the model (about 100 MB, once) and load it. Shows progress in `state`.
    func download(voice: String) {
        guard loadTask == nil else { return }
        state = .downloading(0)
        loadTask = Task { [weak self] in
            do {
                try await KokoroAneResourceDownloader.ensureModels { progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in KokoroSpeech.shared.downloadProgressed(fraction) }
                }
                UserDefaults.standard.set(true, forKey: Self.downloadedKey)
            } catch {
                print("[Kokoro] Download failed: \(error)")
                self?.state = .failed("Download failed – check the internet connection and try again")
                self?.loadTask = nil
                return false
            }
            self?.loadTask = nil
            return await self?.load(voice: voice) ?? false
        }
    }

    /// First start: fetch the voice by itself, but only on Wi-Fi (about 100 MB)
    func downloadOnWiFi(voice: String) {
        guard state == .notDownloaded, monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied, !path.isExpensive, !path.isConstrained else { return }
            monitor.cancel()
            Task { @MainActor in
                KokoroSpeech.shared.monitor = nil
                if KokoroSpeech.shared.state == .notDownloaded { KokoroSpeech.shared.download(voice: voice) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "voice-download"))
    }

    private func downloadProgressed(_ fraction: Double) {
        guard case .downloading = state else { return }
        state = .downloading(min(max(fraction, 0), 1))
    }

    /// Load the downloaded model into memory (a few seconds). Safe to call repeatedly.
    @discardableResult
    func load(voice: String) async -> Bool {
        if state == .ready { return true }
        guard isDownloaded else { return false }
        if let loadTask { return await loadTask.value }
        // Did loading the voice crash the app the last two times? Then the built-in voice takes over for good.
        let crashes = UserDefaults.standard.integer(forKey: Self.crashKey)
        guard crashes < 2 else {
            state = .failed("This voice doesn't run on this iPhone – using the built-in one")
            return false
        }
        UserDefaults.standard.set(crashes + 1, forKey: Self.crashKey)
        state = .loading
        let task = Task<Bool, Never> { [weak self] in
            let manager = KokoroAneManager(defaultVoice: voice)
            do {
                // Finds the cached models; fetches only small missing pieces (G2P, voice pack)
                try await manager.initialize(preloadVoices: [voice])
                self?.manager = manager
                self?.state = .ready
                return true
            } catch {
                print("[Kokoro] Loading failed: \(error)")
                self?.state = .failed("Could not load the voice – using the Apple voice")
                return false
            }
        }
        loadTask = task
        let ok = await task.value
        UserDefaults.standard.set(0, forKey: Self.crashKey) // survived
        loadTask = nil
        return ok
    }

    /// Synthesize one piece of text → 24 kHz WAV. Throws if the model is not ready.
    func synthesize(_ text: String, voice: String, speed: Double) async throws -> Data {
        guard let manager, state == .ready else { throw KokoroSpeechError.notReady }
        let clamped = min(max(speed, KokoroVoiceOption.speedRange.lowerBound), KokoroVoiceOption.speedRange.upperBound)
        return try await manager.synthesize(text: text, voice: voice, speed: Float(clamped))
    }

    /// Delete the downloaded model to free storage.
    func deleteModel() async {
        loadTask?.cancel()
        loadTask = nil
        await manager?.cleanup()
        manager = nil
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: support.appendingPathComponent("fluidaudio"))
        }
        UserDefaults.standard.set(false, forKey: Self.downloadedKey)
        state = .notDownloaded
    }

    /// Kokoro (English variant) only speaks English – other languages use the Apple voice.
    static func supports(languageCode: String) -> Bool {
        languageCode.lowercased().hasPrefix("en")
    }
}

enum KokoroSpeechError: Error {
    case notReady
}
