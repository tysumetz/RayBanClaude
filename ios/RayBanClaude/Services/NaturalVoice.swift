import Foundation
import FluidAudio
import Network
import UIKit

/// Natural voice on the iPhone itself: Phonon 31m by Gradium (Apache 2.0), run by FluidAudio.
/// Free, works offline once downloaded, and nothing you hear leaves the phone.
///
/// The model is not bundled: it is fetched once over Wi-Fi. Until it is ready – and whenever anything
/// fails – the built-in iPhone voice speaks.
///
/// Kokoro was used here before, but it can crash on iOS 26.4 and newer because of a system bug
/// (FluidAudio issue #844). A crash cannot be caught, hence the marker below: if the app died three
/// times while this voice was working, it switches itself off.
@MainActor
final class NaturalVoice: ObservableObject {
    static let shared = NaturalVoice()

    enum State: Equatable {
        case notDownloaded
        case downloading(Double)
        /// Downloaded earlier, not loaded into memory yet
        case downloaded
        case loading
        case ready
        case failed(String)
        /// Crashed repeatedly on this iPhone
        case switchedOff

        var label: String {
            switch self {
            case .notDownloaded: return "Not downloaded"
            case .downloading(let fraction): return "Downloading … \(Int(fraction * 100)) %"
            case .downloaded: return "Downloaded"
            case .loading: return "Getting ready …"
            case .ready: return "Ready"
            case .failed(let message): return message
            case .switchedOff: return "Off – it crashed on this iPhone"
            }
        }
    }

    @Published private(set) var state: State

    private var manager: PocketTtsSmallManager?
    private var loadTask: Task<Bool, Never>?
    private var monitor: NWPathMonitor?
    private var activeJobs = 0
    private var goodRuns = 0

    private static let downloadedKey = "NaturalVoiceDownloaded"
    private static let busyKey = "NaturalVoiceBusy"
    private static let crashKey = "NaturalVoiceCrashes"
    private static let maxCrashes = 3
    /// After this many sentences without a problem, old crashes are forgotten
    private static let runsUntilTrusted = 30

    private init() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: Self.busyKey) {
            // The app ended while the voice was working
            defaults.set(defaults.integer(forKey: Self.crashKey) + 1, forKey: Self.crashKey)
            defaults.set(false, forKey: Self.busyKey)
        }
        if defaults.integer(forKey: Self.crashKey) >= Self.maxCrashes {
            state = .switchedOff
        } else {
            state = defaults.bool(forKey: Self.downloadedKey) ? .downloaded : .notDownloaded
        }
        // Closing the app by hand is not a crash
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in
            UserDefaults.standard.set(false, forKey: "NaturalVoiceBusy")
        }
    }

    var isDownloaded: Bool { UserDefaults.standard.bool(forKey: Self.downloadedKey) && state != .switchedOff }

    var isReady: Bool { state == .ready }

    // MARK: Download

    /// Download the model once and get it ready. Shows progress in `state`.
    func download(voice: String) {
        guard loadTask == nil, state != .switchedOff else { return }
        state = .downloading(0)
        loadTask = Task { [weak self] in
            do {
                _ = try await PocketTtsSmallDownloader.ensurePack(.phonon31m) { progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in NaturalVoice.shared.downloadProgressed(fraction) }
                }
                UserDefaults.standard.set(true, forKey: Self.downloadedKey)
                self?.state = .downloaded
            } catch {
                print("[Voice] Download failed: \(error)")
                self?.state = .failed("Download failed – check the internet and try again")
                self?.loadTask = nil
                return false
            }
            self?.loadTask = nil
            return await self?.load(voice: voice) ?? false
        }
    }

    /// First start: fetch the voice by itself, but only on Wi-Fi
    func downloadOnWiFi(voice: String) {
        guard state == .notDownloaded, monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied, !path.isExpensive, !path.isConstrained else { return }
            monitor.cancel()
            Task { @MainActor in
                NaturalVoice.shared.monitor = nil
                if NaturalVoice.shared.state == .notDownloaded { NaturalVoice.shared.download(voice: voice) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "voice-download"))
    }

    private func downloadProgressed(_ fraction: Double) {
        guard case .downloading = state else { return }
        state = .downloading(min(max(fraction, 0), 1))
    }

    // MARK: Use

    /// Load the downloaded model into memory. The very first time iOS prepares it, which can take a minute or two.
    /// Safe to call repeatedly.
    @discardableResult
    func load(voice: String) async -> Bool {
        if state == .ready { return true }
        guard isDownloaded else { return false }
        if let loadTask { return await loadTask.value }
        state = .loading
        let task = Task<Bool, Never> { [weak self] in
            let manager = PocketTtsSmallManager(model: .phonon31m, defaultVoice: voice)
            self?.begin()
            defer { self?.end() }
            do {
                try await manager.initialize()
                // One short word now, so the first real answer doesn't have to wait
                _ = try await manager.synthesize(text: "Ready.", voice: voice)
                self?.manager = manager
                self?.state = .ready
                return true
            } catch {
                print("[Voice] Loading failed: \(error)")
                self?.state = .failed("Could not start this voice – using the iPhone voice")
                return false
            }
        }
        loadTask = task
        let ok = await task.value
        loadTask = nil
        return ok
    }

    /// One piece of text → 24 kHz WAV. Throws if the model is not ready.
    func synthesize(_ text: String, voice: String) async throws -> Data {
        guard let manager, state == .ready else { throw NaturalVoiceError.notReady }
        begin()
        defer { end() }
        let audio = try await manager.synthesize(text: text, voice: voice)
        goodRuns += 1
        if goodRuns == Self.runsUntilTrusted { UserDefaults.standard.set(0, forKey: Self.crashKey) }
        return audio
    }

    /// Try again after it switched itself off (button in Settings)
    func switchOnAgain() {
        guard state == .switchedOff else { return }
        UserDefaults.standard.set(0, forKey: Self.crashKey)
        state = UserDefaults.standard.bool(forKey: Self.downloadedKey) ? .downloaded : .notDownloaded
    }

    /// Delete the downloaded model to free storage.
    func deleteModel() async {
        loadTask?.cancel()
        loadTask = nil
        manager = nil
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: support.appendingPathComponent("fluidaudio"))
        }
        UserDefaults.standard.set(false, forKey: Self.downloadedKey)
        state = .notDownloaded
    }

    /// Phonon 31m only speaks English – other languages use the iPhone voice.
    static func supports(languageCode: String) -> Bool { languageCode.lowercased().hasPrefix("en") }

    // MARK: Crash marker

    private func begin() {
        activeJobs += 1
        if activeJobs == 1 { UserDefaults.standard.set(true, forKey: Self.busyKey) }
    }

    private func end() {
        activeJobs = max(0, activeJobs - 1)
        if activeJobs == 0 { UserDefaults.standard.set(false, forKey: Self.busyKey) }
    }
}

enum NaturalVoiceError: Error {
    case notReady
}
