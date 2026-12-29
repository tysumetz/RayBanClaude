import Foundation
import Speech
import AVFoundation

// MARK: - ElevenLabs voices (optional, paid)

struct ElevenLabsVoice: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String

    /// With the eleven_flash_v2_5 model, all voices also speak German.
    static let allVoices: [ElevenLabsVoice] = [
        ElevenLabsVoice(id: "XB0fDUnXU5powFXDhCwa", name: "Charlotte", description: "Warm, female"),
        ElevenLabsVoice(id: "21m00Tcm4TlvDq8ikWAM", name: "Rachel", description: "Calm, female"),
        ElevenLabsVoice(id: "EXAVITQu4vr4xnSDxMaL", name: "Sarah", description: "Soft, female"),
        ElevenLabsVoice(id: "MF3mGyEYCl7XYWbV9V6O", name: "Elli", description: "Young, female"),
        ElevenLabsVoice(id: "29vD33N1CtxCmqQRPOHJ", name: "Drew", description: "Balanced, male"),
        ElevenLabsVoice(id: "2EiwWnXFnvU5JabPnv8n", name: "Clyde", description: "Deep, male"),
        ElevenLabsVoice(id: "TxGEqnHWrfWFTfGW9XjX", name: "Josh", description: "Young, male"),
        ElevenLabsVoice(id: "pNInz6obpgDQGcFmaJgB", name: "Adam", description: "Clear, male"),
    ]

    static func voice(for id: String) -> ElevenLabsVoice {
        allVoices.first { $0.id == id } ?? allVoices[0]
    }
}

/// Direct ElevenLabs call from the iPhone (gateway mode only; in channel mode the PC generates the audio)
struct ElevenLabsTTSClient {
    let apiKey: String

    func synthesize(text: String, voiceId: String) async throws -> Data {
        guard let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceId)/stream") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.timeoutInterval = 15
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": String(text.prefix(2500)),
            "model_id": "eleven_flash_v2_5",
            "voice_settings": ["stability": 0.5, "similarity_boost": 0.75],
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            // Provider error text only goes to the log, not the UI
            print("[Speech] ElevenLabs error: \(String(data: data, encoding: .utf8) ?? "-")")
            throw URLError(.badServerResponse)
        }
        return data
    }
}

// MARK: - MP3 playback

@MainActor
final class AudioDataPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioDataPlayer()
    private var player: AVAudioPlayer?
    private var completion: (() -> Void)?

    /// Plays in the existing `.playAndRecord` session – no switching to `.playback`
    /// (that broke the Bluetooth route on the glasses). The voice-quality setting decides
    /// whether playback uses call audio (Standard) or A2DP (high quality).
    func play(data: Data, rate: Float = 1, completion: @escaping () -> Void) {
        stop()
        do {
            try AudioSessionManager.shared.beginPlayback()
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.isMeteringEnabled = true
            if rate != 1 {
                player.enableRate = true
                player.rate = rate
            }
            self.player = player
            self.completion = completion
            if !player.play() { finish() }
        } catch {
            print("[Audio] Playback failed: \(error)")
            completion()
        }
    }

    /// Loudness of the voice right now – for the orb
    func updateLevel() {
        guard let player, player.isPlaying else { return }
        player.updateMeters()
        AudioLevels.shared.setVoice(AudioLevels.normalize(pow(10, player.averagePower(forChannel: 0) / 20)))
    }

    /// Cancels without triggering the completion callback (otherwise listening would start twice).
    func stop() {
        completion = nil
        player?.stop()
        player = nil
    }

    private func finish() {
        let done = completion
        completion = nil
        player = nil
        done?()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in self.finish() }
    }
}

// MARK: - Speech input and output

/// What the app is listening for.
enum ListenMode: Equatable {
    /// Waits for “Hey Jarvis”
    case standby
    /// Records your question
    case command
    /// J.A.R.V.i.S. is talking – listens whether you interrupt
    case bargeIn
}

@MainActor
final class SpeechManager: NSObject, ObservableObject {
    @Published private(set) var transcribedText: String = ""
    @Published private(set) var listenMode: ListenMode?
    @Published private(set) var isSpeaking: Bool = false

    var isListening: Bool { listenMode != nil }

    /// Recognized command after a speech pause
    var onSpeechPause: ((String) -> Void)?
    /// Wake word recognized – the command is now being recorded
    var onWakeWord: (() -> Void)?
    /// You started talking while J.A.R.V.i.S. was speaking – it is already quiet, your question is being recorded
    var onBargeIn: (() -> Void)?
    /// The first sound of an answer is playing
    var onFirstSound: (() -> Void)?
    /// Speech output finished naturally (not on cancellation)
    var onSpeechFinished: (() -> Void)?
    /// Short diagnostic note when the PC's voice audio could not be used (shown in the transcript)
    var onVoiceNote: ((String) -> Void)?
    /// Command listening ended without a command (error, timeout, nothing said)
    var onListeningStopped: ((String?) -> Void)?

    /// Wake word active? Then it returns to standby after every command.
    var wakeWordEnabled = false
    /// Can you interrupt J.A.R.V.i.S. by talking?
    var bargeInEnabled = true
    /// When you said your last word (for the speed measurement)
    private(set) var lastWordAt = Date.distantPast

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    /// Recording runs continuously (also with the iPhone locked) – only the recognition switches.
    /// It used to be stopped after every sentence; in the background iOS then won't let it restart.
    private let audioEngine = AVAudioEngine()
    private let sink = RecognitionSink()
    private var tapInstalled = false
    private var languageCode: String = ClaudeConfig.defaultLanguage

    private var elevenLabsClient: ElevenLabsTTSClient?
    private var elevenLabsVoiceId: String = ElevenLabsVoice.allVoices[0].id
    private let appleSynthesizer = AVSpeechSynthesizer()
    private var voiceEngine: VoiceEngine = .apple
    private var naturalVoice: String = NaturalVoiceOption.defaultId
    private var naturalSpeed: Double = 1.0
    /// Every answer gets a number – a cancelled answer must not play its remaining parts
    private var speechGeneration = 0
    /// Pieces of the answer that still have to be spoken
    private var speechQueue: [String] = []
    /// More pieces of this answer may still arrive
    private var answerIsOpen = false
    private var isPlayingPiece = false
    private var reportedFirstSound = false
    /// The next piece is already being turned into audio while the current one plays
    private var prepared: (text: String, audio: Task<Data?, Never>)?
    private var currentUtterance: AVSpeechUtterance?
    /// Everything said aloud in this answer – so that it doesn't answer itself
    private var spokenText = ""
    private var speechEndedAt = Date.distantPast

    private var silenceTimer: Timer?
    private var noSpeechTimer: Timer?
    private var standbyRefreshTimer: Timer?
    private var pauseThreshold: TimeInterval = EndpointPolicy.defaultPause
    private var pauseHandled = false
    /// Command came via the wake word → only the part after it counts
    private var viaWakeWord = false
    /// Command came by interrupting → these first words were its own voice
    private var bargeInSkip: Int?
    private var bargeInRestarts = 0
    /// Only new words restart the pause timer, not a corrected comma
    private var lastWords: [String] = []
    /// Every recognition session gets a number – callbacks from old sessions are ignored
    private var generation = 0
    private var standbyRetries = 0

    /// Restart standby regularly: recognition via Apple's servers is limited to about a minute;
    /// on-device the limit doesn't apply – then less often (otherwise the text grows endlessly, and in the
    /// background every restart is more likely to fail)
    private let standbyRefreshInterval: TimeInterval = 50
    private let onDeviceStandbyRefreshInterval: TimeInterval = 240
    /// How long to wait for the command after the wake word
    private let wakeCommandTimeout: TimeInterval = 7
    /// This soon after speaking, a sentence that matches the answer is its own echo
    private let echoWindow: TimeInterval = 4
    private let maxBargeInRestarts = 5

    override init() {
        super.init()
        appleSynthesizer.delegate = self
        setLanguage(languageCode)
        // Glasses connected/disconnected, phone call, etc.: the input format changes, the recording must be set up again
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audioEngine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engineConfigurationChanged() }
        }
    }

    // MARK: Settings

    /// Language for recognition and voice (used to be fixed to English – German was not understood).
    func setLanguage(_ code: String) {
        languageCode = code
        speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: code))
    }

    func configureElevenLabs(apiKey: String, voiceId: String) {
        elevenLabsClient = apiKey.isEmpty ? nil : ElevenLabsTTSClient(apiKey: apiKey)
        elevenLabsVoiceId = voiceId
    }

    func configureVoice(engine: VoiceEngine, naturalVoice: String, naturalSpeed: Double) {
        voiceEngine = engine
        self.naturalVoice = naturalVoice
        self.naturalSpeed = naturalSpeed
        // Load the downloaded model in the background so the first answer doesn't wait for it
        if engine == .natural, NaturalVoice.supports(languageCode: languageCode), NaturalVoice.shared.isDownloaded {
            Task { await NaturalVoice.shared.load(voice: naturalVoice) }
        }
    }

    func setPauseThreshold(_ threshold: TimeInterval) {
        pauseThreshold = threshold
    }

    func requestAuthorization() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech == .authorized && mic
    }

    // MARK: Listening (Apple speech recognition, on-device when possible)

    /// Waits for the wake word. Without the wake word setting, it just stops.
    func enterStandby() {
        guard wakeWordEnabled, !isSpeaking else {
            stopListening()
            return
        }
        do {
            try startListening(mode: .standby)
        } catch {
            scheduleStandbyRestart()
        }
    }

    /// - Parameter noSpeechTimeout: If no word comes within this time, listening ends (e.g. after an answer).
    func startListening(mode: ListenMode = .command, noSpeechTimeout: TimeInterval? = nil) throws {
        if isSpeaking, mode != .bargeIn { stopSpeaking() }
        stopListening()

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            throw SpeechError.recognizerUnavailable(languageCode)
        }
        try ensureEngineRunning()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = WakeWord.contextualStrings
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true // Privacy: speech does not leave the iPhone
        }
        recognitionRequest = request
        sink.set(request)

        generation += 1
        let session = generation
        pauseHandled = false
        viaWakeWord = false
        bargeInSkip = nil
        lastWords = []
        transcribedText = ""
        listenMode = mode

        if mode == .standby {
            let interval = request.requiresOnDeviceRecognition ? onDeviceStandbyRefreshInterval : standbyRefreshInterval
            standbyRefreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == session, self.listenMode == .standby else { return }
                    self.enterStandby()
                }
            }
        } else if let noSpeechTimeout {
            startNoSpeechTimer(noSpeechTimeout, session: session)
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.generation == session, self.listenMode != nil else { return }
                if let text { self.handleTranscript(text, isFinal: isFinal) }
                if failed && !self.pauseHandled { self.handleRecognitionEnd() }
            }
        }
    }

    func stopListening() {
        generation += 1 // discard in-flight callbacks
        silenceTimer?.invalidate()
        silenceTimer = nil
        noSpeechTimer?.invalidate()
        noSpeechTimer = nil
        standbyRefreshTimer?.invalidate()
        standbyRefreshTimer = nil
        sink.set(nil) // recording continues but no longer goes to any recognition
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        listenMode = nil
        transcribedText = ""
    }

    // MARK: Recording (runs continuously while listening)

    /// Start recording if it isn't running yet – with the format of the active route
    /// (iPhone 48 kHz, glasses/HFP 8–16 kHz).
    private func ensureEngineRunning() throws {
        try AudioSessionManager.shared.configureForVoiceChat()
        if !tapInstalled {
            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                throw SpeechError.inputNotReady
            }
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [sink] buffer, _ in
                sink.append(buffer)
                AudioLevels.shared.setMicrophone(rms: Self.loudness(of: buffer))
            }
            tapInstalled = true
        }
        if !audioEngine.isRunning {
            audioEngine.prepare()
            try audioEngine.start()
        }
    }

    private nonisolated static func loudness(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }
        return (sum / Float(count)).squareRoot()
    }

    /// Release the microphone completely (no wake word, app disconnected) – the orange dot disappears too
    func releaseMicrophone() {
        stopListening()
        if audioEngine.isRunning { audioEngine.stop() }
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    /// Route or format changed – set up recording again and continue where we left off
    private func engineConfigurationChanged() {
        let mode = listenMode
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if audioEngine.isRunning { audioEngine.stop() }
        switch mode {
        case .standby: enterStandby()
        case .command: handleRecognitionEnd()
        case .bargeIn: listenForBargeIn()
        case nil: break
        }
    }

    /// Listen for an interruption while speaking
    private func listenForBargeIn() {
        guard bargeInEnabled, isSpeaking, bargeInRestarts <= maxBargeInRestarts,
              !AudioSessionManager.shared.isInPlaybackSetup else { return }
        bargeInRestarts += 1
        do {
            try startListening(mode: .bargeIn)
        } catch {
            print("[Speech] Interrupting is not possible right now: \(error.localizedDescription)")
        }
    }

    /// Your words cut in: quiet immediately, and keep recording with the same recognition
    private func checkForBargeIn(_ text: String) {
        let skip: Int
        if let command = WakeWord.command(in: text), !WakeWord.isSpoken(in: spokenText) {
            viaWakeWord = true
            transcribedText = command
            skip = 0
        } else if let found = EchoGuard.interruption(heard: text, spoken: spokenText,
                                                     natural: AudioSessionManager.shared.isBluetoothInputActive) {
            transcribedText = found.text
            skip = found.skipWords
        } else {
            return
        }
        bargeInSkip = viaWakeWord ? nil : skip
        listenMode = .command
        silenceSpeech()
        lastWordAt = Date()
        onBargeIn?()
        if transcribedText.isEmpty {
            startNoSpeechTimer(wakeCommandTimeout, session: generation)
        } else {
            resetSilenceTimer()
        }
    }

    private func handleTranscript(_ text: String, isFinal: Bool) {
        switch listenMode {
        case .standby:
            standbyRetries = 0
            // Nothing is shown in standby – only listening for the wake word
            guard let command = WakeWord.command(in: text) else { return }
            listenMode = .command
            viaWakeWord = true
            standbyRefreshTimer?.invalidate()
            standbyRefreshTimer = nil
            Chime.shared.play()
            onWakeWord?()
            transcribedText = command
            lastWordAt = Date()
            if command.isEmpty {
                startNoSpeechTimer(wakeCommandTimeout, session: generation)
            } else {
                resetSilenceTimer()
            }
        case .command:
            let heard: String
            if viaWakeWord {
                heard = WakeWord.command(in: text) ?? text
            } else if let bargeInSkip {
                heard = EchoGuard.strip(text, skipWords: bargeInSkip)
            } else {
                heard = text
            }
            guard !heard.isEmpty else { return }
            noSpeechTimer?.invalidate()
            noSpeechTimer = nil
            transcribedText = heard
            let words = TextMatch.words(heard)
            if words != lastWords || silenceTimer == nil {
                lastWords = words
                lastWordAt = Date()
                resetSilenceTimer()
            }
            if isFinal { handlePause() }
        case .bargeIn:
            checkForBargeIn(text)
        case nil:
            break
        }
    }

    /// Recognition ended (error, silence, Apple's time limit)
    private func handleRecognitionEnd() {
        if listenMode == .standby {
            scheduleStandbyRestart()
            return
        }
        if listenMode == .bargeIn {
            stopListening()
            listenForBargeIn()
            return
        }
        let heard = transcribedText
        stopListening()
        onListeningStopped?(heard.isEmpty ? nil : heard)
    }

    /// Restart standby with a growing pause if recognition fails repeatedly
    private func scheduleStandbyRestart() {
        stopListening()
        standbyRetries += 1
        let delay = min(0.3 * Double(standbyRetries), 5.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.listenMode == nil, !self.isSpeaking, self.wakeWordEnabled else { return }
            self.enterStandby()
        }
    }

    private func startNoSpeechTimer(_ timeout: TimeInterval, session: Int) {
        noSpeechTimer?.invalidate()
        noSpeechTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == session, self.transcribedText.isEmpty else { return }
                self.stopListening()
                self.onListeningStopped?(nil)
            }
        }
    }

    private func resetSilenceTimer() {
        silenceTimer?.invalidate()
        let session = generation
        silenceTimer = Timer.scheduledTimer(withTimeInterval: EndpointPolicy.pause(after: transcribedText, base: pauseThreshold), repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == session else { return }
                self.handlePause()
            }
        }
    }

    /// Pause or final result – passed on only ONCE per utterance (used to be doubled at times).
    private func handlePause() {
        guard !pauseHandled, listenMode == .command else { return }
        let text = transcribedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        pauseHandled = true
        stopListening()
        if Date().timeIntervalSince(speechEndedAt) < echoWindow, EchoGuard.isEcho(text, of: spokenText) {
            onListeningStopped?(nil) // that was its own voice
            return
        }
        onSpeechPause?(text)
    }

    // MARK: Speaking

    /// Say a finished text.
    func speak(_ text: String) {
        beginAnswer()
        for piece in SpeechSegmenter.split(text) { say(piece) }
        endAnswer()
    }

    /// A new answer begins; its pieces follow with `say(_:)`. Anything still being said is dropped.
    func beginAnswer() {
        stopSpeaking()
        answerIsOpen = true
        spokenText = ""
        reportedFirstSound = false
        bargeInRestarts = 0
    }

    /// Say one piece of the current answer – right away or after the pieces before it.
    func say(_ text: String) {
        guard answerIsOpen, !text.isEmpty else { return }
        if !isSpeaking {
            isSpeaking = true
            stopListening()
        }
        speechQueue.append(text)
        if isPlayingPiece { prepareNext() } else { playNext() }
    }

    /// No more pieces will follow.
    func endAnswer() {
        guard answerIsOpen else { return }
        answerIsOpen = false
        if isSpeaking, !isPlayingPiece { playNext() }
    }

    private func playNext() {
        guard isSpeaking, !isPlayingPiece else { return }
        guard !speechQueue.isEmpty else {
            if !answerIsOpen { finishSpeaking() }
            return // otherwise the next piece is still on its way
        }
        let text = speechQueue.removeFirst()
        isPlayingPiece = true
        guard let audio = prepared?.text == text ? prepared?.audio : synthesis(of: text) else {
            prepared = nil
            speakWithApple(text)
            return
        }
        prepared = nil
        let generation = speechGeneration
        Task {
            let data = await audio.value
            guard isCurrent(generation) else { return }
            if let data {
                prepareOutput()
                started(text)
                AudioDataPlayer.shared.play(data: data, rate: voiceEngine == .natural ? Float(naturalSpeed) : 1) { [weak self] in
                    self?.pieceFinished(generation)
                }
                prepareNext()
            } else {
                speakWithApple(text)
            }
        }
    }

    private func pieceFinished(_ generation: Int) {
        guard isCurrent(generation) else { return }
        isPlayingPiece = false
        playNext()
    }

    /// Turn the next piece into audio while the current one is still playing – no gap between sentences
    private func prepareNext() {
        guard prepared == nil, let next = speechQueue.first, let audio = synthesis(of: next) else { return }
        prepared = (next, audio)
    }

    /// Audio from the natural voice or ElevenLabs; nil = the built-in voice speaks directly
    private func synthesis(of text: String) -> Task<Data?, Never>? {
        switch voiceEngine {
        case .elevenLabs:
            guard let client = elevenLabsClient else { return nil }
            let voice = elevenLabsVoiceId
            return Task { try? await client.synthesize(text: text, voiceId: voice) }
        case .natural where NaturalVoice.supports(languageCode: languageCode):
            let natural = NaturalVoice.shared
            guard natural.isReady else {
                // Not downloaded or still loading → built-in voice for now
                if natural.isDownloaded { Task { await natural.load(voice: naturalVoice) } }
                return nil
            }
            let voice = naturalVoice
            return Task { try? await natural.synthesize(text, voice: voice) }
        case .natural, .apple:
            return nil
        }
    }

    /// A piece can be heard now
    private func started(_ text: String) {
        spokenText += " " + text
        if !reportedFirstSound {
            reportedFirstSound = true
            onFirstSound?()
        }
        if listenMode == nil { listenForBargeIn() }
    }

    /// Play voice audio (MP3) that arrived inside the PC's reply.
    func playAudioData(_ data: Data) {
        beginAnswer()
        answerIsOpen = false
        isSpeaking = true
        play(data)
    }

    /// Play audio generated by the PC (channel mode, with token header).
    func playRemoteAudio(request: URLRequest, fallbackText: String) {
        beginAnswer()
        answerIsOpen = false
        isSpeaking = true
        isPlayingPiece = true
        let generation = speechGeneration
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                guard isCurrent(generation) else { return }
                play(data)
            } catch {
                print("[Speech] Audio from the PC could not be played (\(error.localizedDescription)) – iPhone voice")
                onVoiceNote?("Voice audio from the PC failed (\(error.localizedDescription)) – using the iPhone voice")
                guard isCurrent(generation) else { return }
                speakWithApple(fallbackText)
            }
        }
    }

    /// Finished audio from the PC, in one piece
    private func play(_ audio: Data) {
        isPlayingPiece = true
        prepareOutput()
        let generation = speechGeneration
        AudioDataPlayer.shared.play(data: audio) { [weak self] in self?.pieceFinished(generation) }
    }

    /// Quiet immediately; everything still planned is dropped.
    func stopSpeaking() {
        silenceSpeech()
        if listenMode == .bargeIn { stopListening() }
        AudioSessionManager.shared.endPlayback()
    }

    /// Same, but a question that is just being recorded goes on
    func stopSpeakingKeepingMicrophone() {
        silenceSpeech()
        if listenMode == .bargeIn { stopListening() }
    }

    private func silenceSpeech() {
        if isSpeaking { speechEndedAt = Date() }
        speechGeneration += 1
        answerIsOpen = false
        isPlayingPiece = false
        speechQueue.removeAll()
        prepared?.audio.cancel()
        prepared = nil
        currentUtterance = nil
        AudioDataPlayer.shared.stop()
        if appleSynthesizer.isSpeaking { appleSynthesizer.stopSpeaking(at: .immediate) }
        isSpeaking = false
    }

    private func isCurrent(_ generation: Int) -> Bool {
        isSpeaking && generation == speechGeneration
    }

    private func finishSpeaking() {
        guard isSpeaking else { return }
        isSpeaking = false
        speechEndedAt = Date()
        if listenMode == .bargeIn { stopListening() }
        AudioSessionManager.shared.endPlayback()
        onSpeechFinished?()
    }

    private func speakWithApple(_ text: String) {
        prepareOutput()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice(for: languageCode)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        currentUtterance = utterance
        isPlayingPiece = true
        started(text)
        appleSynthesizer.speak(utterance)
    }

    /// Experimental voice quality: release the glasses microphone and switch to A2DP before playback.
    /// If that fails, fall back to Standard for the rest of the app session.
    private func prepareOutput() {
        let audio = AudioSessionManager.shared
        do {
            if audio.quality == .highQualityWhileSpeaking, !audio.whileSpeakingDisabled, !audio.isInPlaybackSetup,
               !audio.glassesSessionOpen {
                releaseMicrophone() // listening is paused anyway; it restarts after the answer
            }
            try audio.beginPlayback()
        } catch {
            print("[Audio] High-quality playback setup failed: \(error)")
            audio.disableWhileSpeaking()
            try? audio.configureForVoiceChat()
            onVoiceNote?("High-quality voice failed – back to Standard voice quality for now")
        }
    }

    /// Best installed voice: for English a British one if a good one is installed, otherwise the language's best
    private static func bestVoice(for code: String) -> AVSpeechSynthesisVoice? {
        let all = AVSpeechSynthesisVoice.speechVoices()
        if code.hasPrefix("en"), let british = all.first(where: { $0.language == "en-GB" && $0.gender == .male && $0.quality != .default }) {
            return british
        }
        let voices = all.filter { $0.language == code }
        return voices.first { $0.quality == .premium }
            ?? voices.first { $0.quality == .enhanced }
            ?? AVSpeechSynthesisVoice(language: code)
    }
}

extension SpeechManager: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finished = ObjectIdentifier(utterance)
        Task { @MainActor in
            // An utterance that was cancelled must not move the queue on
            guard let current = self.currentUtterance, ObjectIdentifier(current) == finished else { return }
            self.currentUtterance = nil
            self.pieceFinished(self.speechGeneration)
        }
    }

    /// The built-in voice doesn't report its loudness – every word gives the orb a small pulse
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange,
                                       utterance: AVSpeechUtterance) {
        AudioLevels.shared.setVoice(0.45 + Float(min(characterRange.length, 10)) * 0.05)
    }
}

/// Passes the audio buffers of the continuous recording on to the currently active recognition.
/// Called from the audio thread – hence a lock instead of the main actor.
final class RecognitionSink: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.request = request
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let current = request
        lock.unlock()
        current?.append(buffer)
    }
}

enum SpeechError: LocalizedError {
    case recognizerUnavailable(String)
    case inputNotReady

    var errorDescription: String? {
        switch self {
        case .recognizerUnavailable(let code):
            return "Speech recognition for \(code) is not available – check the language in Settings"
        case .inputNotReady:
            return "Microphone not ready yet – please tap again"
        }
    }
}
