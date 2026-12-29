import Foundation
import Combine
import SwiftUI
import UIKit
import MWDATCore

enum SessionState: String {
    case disconnected = "Disconnected"
    case idle = "Ready"
    case standby = "Say \"Hey Jarvis\""
    case listening = "Listening"
    case thinking = "Thinking"
    case searching = "Searching"
    case speaking = "Speaking"
}

/// Which route a question is currently taking to Claude
enum Route: Equatable {
    /// PC: Claude Code (channel) or gateway
    case pc
    /// No PC: directly to the Claude API
    case direct
    /// Neither PC reachable nor API key available
    case none
}

@MainActor
final class SessionViewModel: ObservableObject {
    @Published private(set) var state: SessionState = .disconnected
    @Published private(set) var transcript: [TranscriptMessage] = []
    @Published private(set) var currentTranscription: String = ""
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var isProcessing: Bool = false
    @Published var errorMessage: String?
    @Published var notice: String?

    @Published var config: ClaudeConfig {
        didSet {
            guard config != oldValue else { return }
            applyConfig()
            config.save()
            if config.wakeWordEnabled != oldValue.wakeWordEnabled, state == .idle || state == .standby { goIdle() }
            if config.memoryEnabled != oldValue.memoryEnabled { syncMemory() }
        }
    }

    /// Connected via Tailscale (away) instead of the home Wi-Fi
    @Published private(set) var viaTailscale = false

    @Published var activeFrameSource: FrameSourceType = .iPhone {
        didSet { if activeFrameSource != oldValue { switchFrameSource() } }
    }
    @Published private(set) var frameSourceStatus: FrameSourceStatus = .disconnected

    /// Pairing from QR code – waiting for confirmation
    @Published var pendingPairing: PairingRequest?
    /// Tool approval from Claude Code – waiting for Allow/Deny
    @Published private(set) var pendingPermission: PermissionRequest?

    @Published var codeToast: DetectedCode?
    /// No PC: questions and tokens since the app started or the last "New" (for the cost line in Settings)
    @Published private(set) var sessionQuestions = 0
    @Published private(set) var sessionCost = 0.0
    /// Model that gave the last answer
    @Published private(set) var lastModelName = ""
    /// Estimated spending this month and measured answer times (stored on the iPhone)
    @Published private(set) var ledger = Stored.load(SpendLedger.self, "SpendLedger") ?? SpendLedger()
    @Published private(set) var latency = Stored.load(LatencyLog.self, "LatencyLog") ?? LatencyLog()
    /// Counts up after every answered question (short pulse of the orb)
    @Published private(set) var completedAnswers = 0

    let modeManager = ModeManager()
    let bridge: ClaudeBridge
    let speechManager = SpeechManager()
    let cameraManager = CameraManager()
    let rayBanManager = RayBanManager()
    let phoneActions = PhoneActionHandler()
    let directClient = DirectClaudeClient()
    /// What Claude remembers about you – in demo mode only in memory
    let memory = MemoryStore(persistent: !DemoMode.isActive)

    private var cancellables = Set<AnyCancellable>()
    private var watchdog: Task<Void, Never>?
    private var lastGatewayMode: String?
    /// Gateway conversation already knows the memory
    private var gatewayMemorySent = false
    /// The photo Claude received last (for "Take a photo" → save to the photo library)
    private var lastPhoto: (data: Data, date: Date)?
    /// For this long the last photo still counts as "the photo from just now"
    private let lastPhotoValidity: TimeInterval = 120
    /// Route of the question currently being processed
    private var processingRoute: Route = .none
    /// The question being answered without the PC – can be cancelled at any time
    private var currentTurn: Task<Void, Never>?
    private var currentTurnID: UUID?
    /// What has arrived of the current answer (kept for follow-up questions after an interruption)
    private var partialAnswer = ""
    private var partialQuestion = ""
    private var pendingSample: LatencySample?
    private var stoppedTalkingAt = Date()
    private var lastSpokenAnswer = ""
    /// Why the last photo did not work, in words
    private var photoProblem: String?

    /// Without a delivery confirmation, a message counts as lost after this time
    private let ackTimeout: UInt64 = 10_000_000_000
    /// Without a reply from Claude, "Thinking" ends after this time
    private let replyTimeout: UInt64 = 180_000_000_000
    /// After a reply, wait this long for a follow-up, then go back to the wake word
    private let followUpTimeout: TimeInterval = 8
    /// After the double tap, wait this long for the question (as after "Hey Jarvis")
    private let gestureListenTimeout: TimeInterval = 7
    /// Glasses errors this soon after an audio switch count as caused by the experimental voice quality
    private let audioSwitchBlameWindow: TimeInterval = 20
    /// Question for the capture button – `VisionIntent` recognizes from it that a photo is needed
    static let gesturePhotoQuestion = "What do you see?"

    init(config: ClaudeConfig = ClaudeConfig.load()) {
        self.config = config
        self.bridge = ClaudeBridge(config: config)
        applyConfig()
        setupBindings()
        setupBridgeCallbacks()
        setupSpeechCallbacks()
        setupPhoneActions()
        memory.onChange = { [weak self] in self?.syncMemory() }
        if DemoMode.isActive {
            loadDemo()
        } else {
            rayBanManager.startMonitoringRegistration()
            // The glasses take priority: if paired, they are the camera (iPhone only as a fallback)
            if rayBanManager.isRegistered { activeFrameSource = .rayBan }
        }
    }

    /// Sample conversation for screenshots (`-demo`): nothing is started or sent
    private func loadDemo() {
        activeFrameSource = .rayBan
        isConnected = true
        frameSourceStatus = .connected
        if DemoMode.showHistory || DemoMode.showConfirmation || DemoMode.state == .speaking {
            transcript = [
                TranscriptMessage(role: .user, text: "What's a good first price for a small website?"),
                TranscriptMessage(role: .assistant, text: "For a small local business, 500 to 1,000 dollars is a fair start. Show them a finished example first, then name the price."),
            ]
        }
        var confirmation: ActionConfirmation?
        if DemoMode.showConfirmation {
            transcript.append(TranscriptMessage(role: .user, text: "Call Mom."))
            transcript.append(TranscriptMessage(role: .system, text: "📱 Follow-up on the iPhone: call Mom (mobile)"))
            confirmation = ActionConfirmation(kind: .call, title: "Call Mom?",
                                              options: [.init(label: "Mom (mobile)", value: "+490000000000")])
        }
        if DemoMode.showConfirmation { phoneActions.showDemo(timerLabel: "Pasta", seconds: 9 * 60 + 41, confirmation: confirmation) }
        memory.loadDemo(["Daughter is named Mia, birthday on May 3", "Drinks espresso without sugar", "Works as a heating engineer"])
        state = DemoMode.state
    }

    // MARK: - Setup

    private func applyConfig() {
        bridge.updateConfig(config)
        speechManager.setLanguage(config.speechLanguage)
        speechManager.setPauseThreshold(config.speechPauseThreshold)
        speechManager.configureElevenLabs(apiKey: config.elevenLabsAPIKey, voiceId: config.elevenLabsVoiceId)
        speechManager.configureVoice(engine: config.voiceEngine, kokoroVoice: config.kokoroVoice, kokoroSpeed: config.kokoroSpeed)
        applyVoiceQuality()
        speechManager.wakeWordEnabled = config.wakeWordEnabled
        speechManager.bargeInEnabled = config.bargeInEnabled
        phoneActions.memory = config.memoryEnabled ? memory : nil
        cameraManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
        rayBanManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
        rayBanManager.gesturesEnabled = config.glassesGestures
    }

    /// Voice quality changed in Settings: apply it now if the microphone is already running
    /// (otherwise it applies the next time the app listens or speaks).
    private func applyVoiceQuality() {
        let audio = AudioSessionManager.shared
        guard audio.quality != config.voiceQuality else { return }
        audio.quality = config.voiceQuality
        if speechManager.isListening && !speechManager.isSpeaking {
            try? audio.configureForVoiceChat() // the recording restarts itself with the new route
        }
    }

    /// Experimental voice quality: if the glasses report a problem shortly after an audio switch,
    /// go back to Standard for this app session and say so in the transcript.
    private func watchForAudioSwitchProblems(_ status: FrameSourceStatus) {
        guard case .error(let message) = status, !message.hasPrefix("Paused") else { return }
        let audio = AudioSessionManager.shared
        guard audio.quality == .highQualityWhileSpeaking, !audio.whileSpeakingDisabled,
              Date().timeIntervalSince(audio.lastReconfiguration) < audioSwitchBlameWindow else { return }
        audio.disableWhileSpeaking()
        transcript.append(TranscriptMessage(role: .system,
            text: "🔈 Glasses problem after switching to high-quality voice – using Standard voice quality until the app restarts"))
    }

    private func setupBindings() {
        // Pass mode and action changes on to the UI. The glasses are deliberately
        // NOT passed on – otherwise every video frame would recompute the whole UI.
        [modeManager.objectWillChange, phoneActions.objectWillChange, memory.objectWillChange].forEach { publisher in
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        }

        bridge.$state
            .sink { [weak self] state in self?.bridgeStateChanged(state) }
            .store(in: &cancellables)

        rayBanManager.$connectionStatus
            .removeDuplicates()
            .sink { [weak self] status in self?.watchForAudioSwitchProblems(status) }
            .store(in: &cancellables)

        bridge.$isRemote
            .sink { [weak self] remote in self?.viaTailscale = remote }
            .store(in: &cancellables)

        // Glasses paired later → use the glasses from now on
        rayBanManager.$isRegistered
            .removeDuplicates()
            .dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in self?.activeFrameSource = .rayBan }
            .store(in: &cancellables)

        rayBanManager.$connectionStatus
            .sink { [weak self] status in
                guard let self, self.activeFrameSource == .rayBan else { return }
                self.frameSourceStatus = status
            }
            .store(in: &cancellables)

        // Touchpad and capture button of the glasses (like Meta AI)
        rayBanManager.onGesture = { [weak self] gesture in self?.handleGlassesGesture(gesture) }

        cameraManager.$connectionStatus
            .sink { [weak self] status in
                guard let self, self.activeFrameSource == .iPhone else { return }
                self.frameSourceStatus = status
            }
            .store(in: &cancellables)

        speechManager.$transcribedText
            .sink { [weak self] text in
                guard let self else { return }
                self.currentTranscription = text
                // Wake the camera while the question is still being spoken ("What does it say on the …") – saves waiting time
                guard self.speechManager.listenMode == .command, !text.isEmpty else { return }
                if self.route == .direct { self.directClient.warmUp() }
                if VisionIntent.needsImage(text) { self.activeSource.prepareCapture() }
            }
            .store(in: &cancellables)

        cameraManager.$lastDetectedCode
            .compactMap { $0 }
            .sink { [weak self] code in self?.handleDetectedCode(code) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .audioInterruptionBegan)
            .sink { [weak self] _ in
                self?.speechManager.stopListening()
                self?.speechManager.stopSpeaking()
                if self?.isConnected == true { self?.state = .idle }
            }
            .store(in: &cancellables)

        // After a call or similar, listen for the wake word again
        NotificationCenter.default.publisher(for: .audioInterruptionEnded)
            .sink { [weak self] _ in self?.goIdle() }
            .store(in: &cancellables)
    }

    private func bridgeStateChanged(_ bridgeState: ClaudeBridge.ConnectionState) {
        isConnected = bridgeState == .connected
        switch bridgeState {
        case .connected:
            errorMessage = nil
        case .failed(let message):
            if route == .direct {
                notice = "PC unreachable – asking directly"
            } else {
                errorMessage = message
            }
            fallthrough
        case .disconnected, .connecting:
            if processingRoute == .pc { finishProcessing() }
            pendingPermission = nil
            if route == .direct {
                activateDirect()
            } else if state != .disconnected {
                speechManager.releaseMicrophone()
                state = .disconnected
            }
        }
    }

    private func setupBridgeCallbacks() {
        bridge.onConnected = { [weak self] in
            guard let self else { return }
            try? AudioSessionManager.shared.configureForVoiceChat()
            self.syncMemory() // Claude on the PC gets the memory list with the first message
            if !self.activeSource.isRunning { self.startActiveFrameSource() }
            self.goIdle()
        }
        bridge.onMemory = { [weak self] op, items in self?.applyMemoryFromPC(op: op, items: items) }
        bridge.onReply = { [weak self] reply in self?.handleReply(reply) }
        bridge.onEdit = { [weak self] id, text in
            guard let self, let index = self.transcript.firstIndex(where: { $0.id == id }) else { return }
            self.transcript[index].text = text
        }
        bridge.onAck = { [weak self] id in
            guard let self, let index = self.transcript.firstIndex(where: { $0.id == id }) else { return }
            self.transcript[index].delivered = true
            self.armWatchdog(replyTimeout: true)
        }
        bridge.onCaptureRequest = { [weak self] id, reason in
            Task { await self?.handleCaptureRequest(id: id, reason: reason) }
        }
        bridge.onPermissionRequest = { [weak self] request in self?.handlePermissionRequest(request) }
        bridge.onPermissionResolved = { [weak self] id in
            if self?.pendingPermission?.id == id { self?.pendingPermission = nil }
        }
        bridge.onPhoneAction = { [weak self] action in
            Task { await self?.handlePhoneAction(action) }
        }
        bridge.onServerError = { [weak self] message in
            self?.errorMessage = message
            self?.finishProcessing()
        }
    }

    private func setupSpeechCallbacks() {
        speechManager.onSpeechPause = { [weak self] text in
            guard let self else { return }
            self.stoppedTalkingAt = self.speechManager.lastWordAt
            Task { await self.handleUserSpeech(text, spoken: true) }
        }
        speechManager.onVoiceNote = { [weak self] note in
            self?.transcript.append(TranscriptMessage(role: .system, text: "🔈 [build \(Self.buildNumber)] \(note)"))
        }
        speechManager.onWakeWord = { [weak self] in
            guard let self else { return }
            self.haptic(.medium)
            self.cancelTurn() // a new question replaces the one still being answered
            self.directClient.warmUp()
            self.state = .listening
        }
        speechManager.onBargeIn = { [weak self] in
            guard let self else { return }
            self.haptic(.rigid)
            self.cancelTurn()
            self.directClient.warmUp()
            self.state = .listening
        }
        speechManager.onFirstSound = { [weak self] in
            guard let self, self.currentTurnID != nil || self.pendingSample != nil else { return }
            self.state = .speaking
            // "Let me look that up" doesn't count as an answer
            guard self.pendingSample?.firstSound == nil, self.pendingSample?.firstText != nil else { return }
            self.pendingSample?.firstSound = Date().timeIntervalSince(self.stoppedTalkingAt)
        }
        speechManager.onSpeechFinished = { [weak self] in
            guard let self, self.state == .speaking else { return }
            self.completedAnswers += 1
            // canTalk instead of isConnected – otherwise there was never a follow-up without a PC (direct)
            if self.config.autoListen && self.canTalk {
                // Wait briefly for a follow-up – with the wake word, return to standby afterwards
                let timeout = self.config.wakeWordEnabled ? self.followUpTimeout : nil
                if AudioSessionManager.shared.needsSettleDelay {
                    // Experimental voice quality just switched back to the glasses mic – give the route a moment
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self, self.state == .speaking, !self.speechManager.isSpeaking else { return }
                        self.startListening(noSpeechTimeout: timeout)
                    }
                } else {
                    self.startListening(noSpeechTimeout: timeout)
                }
            } else {
                self.goIdle()
            }
        }
        // Listening ended without a command (silence, error) → back to standby
        speechManager.onListeningStopped = { [weak self] _ in
            guard let self, self.state == .listening else { return }
            self.goIdle()
        }
    }

    private func setupPhoneActions() {
        phoneActions.latestPhoto = { [weak self] in
            guard let self else { return nil }
            if let recent = self.lastPhoto, Date().timeIntervalSince(recent.date) < self.lastPhotoValidity {
                return recent.data
            }
            return await self.takePhoto()
        }
        phoneActions.onTimerFired = { [weak self] timer in
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            let text = timer.isAlarm ? "Alarm: \(timer.label)." : "Your timer \(timer.label) has finished."
            self?.transcript.append(TranscriptMessage(role: .system, text: "⏱ \(text)"))
            self?.speak(text, audioPath: nil)
        }
    }

    /// PC connected → PC; otherwise (if allowed and API key present) direct; otherwise nothing
    var route: Route {
        if config.connectionMode == .direct { return config.hasDirectKey ? .direct : .none }
        if isConnected { return .pc }
        return config.directFallback && config.hasDirectKey ? .direct : .none
    }

    /// Can a question be asked right now (PC or direct)?
    var canTalk: Bool { route != .none }

    /// Resting state without active recording: with wake word "Say Hey Jarvis", otherwise "Ready"
    private var restingState: SessionState {
        guard canTalk else { return .disconnected }
        return config.wakeWordEnabled ? .standby : .idle
    }

    /// Back to the resting state – with the wake word, the app listens for "Hey Jarvis" again.
    func goIdle() {
        guard !speechManager.isSpeaking else { return }
        if canTalk && config.wakeWordEnabled {
            speechManager.enterStandby()
        } else {
            speechManager.releaseMicrophone() // without the wake word nobody needs the microphone
        }
        state = isProcessing ? (state == .searching ? .searching : .thinking) : restingState
    }

    // MARK: - Foreground / Background

    /// Locked or in your pocket: with pocket mode the app keeps listening through the glasses
    /// (background audio), otherwise it releases the microphone. Back in the foreground it resumes.
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            if !config.listenWhenLocked {
                speechManager.releaseMicrophone()
                // End the glasses session cleanly before the app is suspended – otherwise the glasses can get stuck
                rayBanManager.releaseCamera()
                if state == .standby || state == .listening { state = .idle }
            }
        case .active:
            Task { await phoneActions.refreshTimers() }
            // If the glasses were released before suspending, the gestures come back now
            if activeFrameSource == .rayBan, canTalk { rayBanManager.restoreGestureSession() }
            if !speechManager.isSpeaking, !speechManager.isListening, state != .disconnected { goIdle() }
        default:
            break
        }
    }

    // MARK: - Connection

    func connect() async {
        errorMessage = nil
        if config.connectionMode.usesPC {
            if config.baseURL != nil, !config.channelToken.isEmpty {
                await bridge.connect()
            } else if !config.hasDirectKey {
                errorMessage = "Not paired yet – scan the QR code in the PC dashboard or set up \"No PC\" in Settings"
            }
        }
        if route == .direct {
            directClient.refreshModels(apiKey: config.anthropicAPIKey)
            activateDirect()
        }
        if route == .none && config.connectionMode == .direct {
            errorMessage = DirectError.missingKey.localizedDescription
        }
    }

    /// Get going without a PC: start the camera and listen for the wake word
    private func activateDirect() {
        if !activeSource.isRunning { startActiveFrameSource() }
        if state == .disconnected || state == .idle || state == .standby { goIdle() }
    }

    func disconnect() {
        speechManager.releaseMicrophone()
        speechManager.stopSpeaking()
        cameraManager.stop()
        rayBanManager.stop()
        bridge.disconnect()
        frameSourceStatus = .disconnected
        state = .disconnected
    }

    /// Links into the app: pairing (`raybanclaude://pair?…`) or callback from the Meta AI app.
    func handleIncomingURL(_ url: URL) {
        if let pairing = PairingRequest(url: url) {
            pendingPairing = pairing
            return
        }
        guard URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .contains(where: { $0.name == "metaWearablesAction" }) == true else {
            if url.host == PairingRequest.urlHost {
                errorMessage = "Invalid pairing code – generate a new one in the dashboard"
            }
            return
        }
        Task {
            do {
                _ = try await Wearables.shared.handleUrl(url)
            } catch {
                errorMessage = "Meta AI callback failed: \(error.localizedDescription)"
            }
        }
    }

    func confirmPairing() {
        guard let pairing = pendingPairing else { return }
        pendingPairing = nil
        var updated = config
        updated.gatewayHost = pairing.host
        updated.remoteHost = pairing.remote ?? ""
        updated.gatewayPort = pairing.port
        updated.channelToken = pairing.token
        updated.connectionMode = .channel
        config = updated
        notice = pairing.remote == nil
            ? "Paired with \(pairing.host)"
            : "Paired – via Wi-Fi at home, via Tailscale when away"
        Task { await connect() }
    }

    func connectGlasses() async {
        await rayBanManager.register()
    }

    // MARK: - Frame source

    private func switchFrameSource() {
        cameraManager.stop()
        rayBanManager.stop()
        frameSourceStatus = .disconnected
        if canTalk { startActiveFrameSource() }
    }

    private func startActiveFrameSource() {
        do {
            switch activeFrameSource {
            case .iPhone: try cameraManager.start()
            case .rayBan: try rayBanManager.start()
            }
        } catch {
            frameSourceStatus = .error(error.localizedDescription)
            errorMessage = error.localizedDescription
        }
    }

    private var activeSource: any FrameSource {
        switch activeFrameSource {
        case .iPhone: return cameraManager
        case .rayBan: return rayBanManager
        }
    }

    // MARK: - QR codes / barcodes

    private func handleDetectedCode(_ code: DetectedCode) {
        if modeManager.activeMode.id == VisionMode.qrScanner.id {
            Task { await sendText("I scanned a \(code.typeLabel) code: \(code.value). What is this?") }
            return
        }
        codeToast = code
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.codeToast?.timestamp == code.timestamp { self?.codeToast = nil }
        }
    }

    func sendCodeToChat(_ code: DetectedCode) {
        codeToast = nil
        Task { await sendText("I scanned a \(code.typeLabel) code: \(code.value). What is this?") }
    }

    func copyCodeToClipboard(_ code: DetectedCode) {
        UIPasteboard.general.string = code.value
        codeToast = nil
        notice = "Copied"
    }

    // MARK: - Speech

    /// Microphone button: listen immediately in standby or idle, cancel while listening
    func toggleListening() {
        if speechManager.listenMode == .command {
            speechManager.stopListening()
            goIdle()
        } else {
            cancelTurn()
            startListening()
        }
    }

    func startListening(noSpeechTimeout: TimeInterval? = nil) {
        if route == .direct { directClient.warmUp() }
        do {
            try speechManager.startListening(mode: .command, noSpeechTimeout: noSpeechTimeout)
            state = .listening
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            goIdle()
        }
    }

    func interruptSpeaking() {
        cancelTurn()
        speechManager.stopSpeaking()
        startListening()
    }

    // MARK: - Glasses gestures

    /// Like Meta AI: double tap → listen immediately (no wake word, even in the middle of an answer),
    /// capture button → photo and "What do you see?", back → cancel.
    private func handleGlassesGesture(_ gesture: GlassesGesture) {
        guard activeFrameSource == .rayBan else { return }
        guard canTalk else {
            notice = "Not connected – pair with the PC or set up \"No PC\""
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        switch gesture {
        case .listen:
            cancelTurn()
            startListening(noSpeechTimeout: gestureListenTimeout)
        case .photo:
            cancelTurn()
            speechManager.stopSpeaking()
            rayBanManager.prepareCapture() // Wake the camera before the question goes out
            Task { await sendText(Self.gesturePhotoQuestion) }
        case .cancel:
            cancelTurn()
            speechManager.stopSpeaking()
            speechManager.stopListening()
            goIdle()
        }
    }

    // MARK: - Sending

    func sendText(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await handleUserSpeech(trimmed)
    }

    private func handleUserSpeech(_ text: String, spoken: Bool = false) async {
        if !spoken { stoppedTalkingAt = Date() }
        // Open approval or follow-up question? Then "yes"/"no" is the answer to it.
        if let request = pendingPermission, let allow = Self.interpretYesNo(text) {
            await answerPermission(request, allow: allow)
            goIdle()
            return
        }
        if let confirmation = phoneActions.confirmation, confirmation.options.count == 1, let yes = Self.interpretYesNo(text) {
            if yes { confirmAction(confirmation.options[0]) } else { dismissAction() }
            goIdle()
            return
        }
        // Time, timers, "stop" … – instantly and without internet
        if let command = LocalCommand.parse(text) {
            await handleLocal(command, text: text)
            return
        }
        if processingRoute == .direct { cancelTurn() } // the newest question counts
        guard !isProcessing else {
            notice = "Still answering – one moment"
            goIdle()
            return
        }
        // This used to be "guard isConnected" – that completely blocked the no-PC (direct) route
        let currentRoute = route
        guard currentRoute != .none else {
            errorMessage = "Not connected – pair with the PC or set up \"No PC\""
            goIdle()
            return
        }

        let id = "ios-\(UUID().uuidString.prefix(8))"
        let viaChannel = currentRoute == .pc && config.connectionMode == .channel
        transcript.append(TranscriptMessage(id: id, role: .user, text: text, delivered: !viaChannel))
        currentTranscription = ""
        isProcessing = true
        processingRoute = currentRoute
        errorMessage = nil
        if currentRoute == .direct {
            startDirectTurn(text: text)
            return
        }
        goIdle() // while Claude is thinking, the app keeps responding to "Hey Jarvis"
        // Like Meta AI: photo only if the question needs one – otherwise the camera stays off
        let image = VisionIntent.needsImage(text) ? await photoForQuestion() : nil

        if viaChannel {
            do {
                armWatchdog(replyTimeout: false)
                try await bridge.send(.init(id: id, text: text, source: activeFrameSource, mode: modeManager.activeMode, image: image))
            } catch {
                errorMessage = error.localizedDescription
                finishProcessing()
            }
        } else {
            await sendViaGateway(text: text, image: image)
        }
    }

    /// Photo for a question: iPhone viewfinder → current frame; glasses → briefly turn the camera on, take a photo, turn it off again
    private func photoForQuestion() async -> Data? {
        if activeFrameSource == .iPhone, let frame = activeSource.consumeFrame() {
            lastPhoto = (frame, Date())
            return frame
        }
        let photo = await takePhoto()
        if photo == nil {
            notice = photoProblem ?? "No camera image – asking without one"
        }
        return photo
    }

    /// Take a fresh photo and remember it as "the photo from just now". A picture that didn't work is never
    /// replaced silently by one from another camera – `photoProblem` then says what went wrong.
    private func takePhoto() async -> Data? {
        photoProblem = nil
        var captured = await activeSource.capturePhoto()
        var origin = activeFrameSource.shortLabel
        if captured == nil, activeFrameSource == .rayBan {
            photoProblem = rayBanManager.photoProblem ?? "The glasses camera isn't ready."
            if config.phoneCameraFallback, let fallback = await iPhoneFallbackPhoto() {
                captured = fallback
                origin = "iPhone, because the glasses weren't ready"
            }
        }
        if let data = captured, RayBanManager.isNearlyBlack(data) {
            photoProblem = "The picture came out completely black. Something may be covering the camera, or it's too dark."
            captured = nil
        }
        guard let photo = captured else {
            transcript.append(TranscriptMessage(role: .system, text: "⚠️ No photo: \(photoProblem ?? "camera not ready")"))
            return nil
        }
        photoProblem = nil
        lastPhoto = (photo, Date())
        transcript.append(TranscriptMessage(role: .system, text: "📸 Photo (\(origin))"))
        return photo
    }

    /// Fallback photo with the iPhone camera (only when the app is in the foreground – otherwise iOS blocks the camera)
    private func iPhoneFallbackPhoto() async -> Data? {
        guard UIApplication.shared.applicationState == .active else { return nil }
        let wasRunning = cameraManager.isRunning
        if !wasRunning {
            guard (try? cameraManager.start()) != nil else { return nil }
            // Let the camera start up and expose briefly (max. 2 s)
            for _ in 0..<20 where !cameraManager.isRunning {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let photo = await cameraManager.capturePhoto()
        if !wasRunning { cameraManager.stop() }
        return photo
    }

    // MARK: - Without the PC: streamed answers

    private func startDirectTurn(text: String) {
        let id = UUID()
        currentTurnID = id
        partialQuestion = text
        partialAnswer = ""
        pendingSample = LatencySample(date: Date(), tier: "", sent: Date().timeIntervalSince(stoppedTalkingAt))
        speechManager.beginAnswer()
        goIdle() // shows "Thinking" and keeps listening for "Hey Jarvis"
        currentTurn = Task { [weak self] in await self?.runDirectTurn(id: id, text: text) }
    }

    /// Stops the current answer completely: no more text, no more sound, no further actions.
    private func cancelTurn() {
        guard processingRoute == .direct, currentTurnID != nil else {
            pendingSample = nil
            return
        }
        currentTurn?.cancel()
        currentTurn = nil
        currentTurnID = nil
        pendingSample = nil
        speechManager.stopSpeakingKeepingMicrophone()
        // So that "go on" or "no, I meant …" makes sense afterwards
        directClient.note(question: partialQuestion,
                          answer: partialAnswer.isEmpty ? "(The user interrupted before I answered.)" : partialAnswer + " (interrupted by the user)")
        finishProcessing()
    }

    private func runDirectTurn(id: UUID, text: String) async {
        guard ledger.spent(in: Date()) < config.monthlyLimit else {
            endTurn(id, saying: DirectError.limitReached.localizedDescription)
            return
        }
        var question = text
        var image: Data?
        // Like Meta AI: photo only if the question needs one – otherwise the camera stays off
        if VisionIntent.needsImage(text) {
            image = await photoForQuestion()
            guard currentTurnID == id else { return }
            if image == nil {
                question += "\n(No photo was possible. Reason: \(photoProblem ?? "the camera is not ready") Tell the user this if they need the photo.)"
            }
        }

        var segmenter = SpeechSegmenter()
        var messageID: String?
        var lastUpdate = Date.distantPast
        var announced = false
        do {
            let answer = try await directClient.ask(
                question, image: image, mode: modeManager.activeMode, config: config,
                memory: config.memoryEnabled ? memory.texts : nil,
                onProgress: { [weak self] progress in
                    guard let self, self.currentTurnID == id else { return }
                    switch progress {
                    case .text(let piece):
                        if self.pendingSample?.firstText == nil {
                            self.pendingSample?.firstText = Date().timeIntervalSince(self.stoppedTalkingAt)
                        }
                        self.partialAnswer += piece
                        for ready in segmenter.feed(piece) { self.speechManager.say(ready) }
                        // Show new text at most about ten times per second
                        if messageID == nil {
                            let message = TranscriptMessage(role: .assistant, text: self.partialAnswer)
                            messageID = message.id
                            self.transcript.append(message)
                        } else if Date().timeIntervalSince(lastUpdate) > 0.1 {
                            lastUpdate = Date()
                            self.updateMessage(messageID, text: self.partialAnswer)
                        }
                    case .searching:
                        if !self.speechManager.isSpeaking { self.state = .searching }
                        if self.partialAnswer.isEmpty, !announced, self.config.spokenAcknowledgments {
                            announced = true
                            self.speechManager.say("Let me look that up.")
                        }
                    case .tool:
                        // What was said before the action is complete – don't wait for the next sentence
                        if let rest = segmenter.finish() { self.speechManager.say(rest) }
                        if !self.partialAnswer.isEmpty, !self.partialAnswer.hasSuffix(" ") { self.partialAnswer += " " }
                    }
                },
                executeTool: { [weak self] name, input in
                    guard let self, self.currentTurnID == id else {
                        return DirectClaudeClient.ToolOutput(text: "Cancelled by the user", isError: true)
                    }
                    return await self.executeDirectTool(name: name, input: input)
                }
            )
            guard currentTurnID == id else { return }
            if partialAnswer.trimmingCharacters(in: .whitespaces).isEmpty {
                transcript.append(TranscriptMessage(role: .assistant, text: answer.text, toolCalls: answer.toolsUsed))
                for ready in segmenter.feed(answer.text) { speechManager.say(ready) }
            } else {
                updateMessage(messageID, text: answer.text, tools: answer.toolsUsed)
            }
            if let rest = segmenter.finish() { speechManager.say(rest) }
            pendingSample?.fullText = Date().timeIntervalSince(stoppedTalkingAt)
            pendingSample?.tier = answer.tier.rawValue
            lastSpokenAnswer = answer.text
            record(answer)
            closeTurn(id)
        } catch is CancellationError {
            return // `cancelTurn` has already cleaned up
        } catch {
            guard currentTurnID == id else { return }
            let known = DirectError.from(error)
            if !partialAnswer.isEmpty {
                updateMessage(messageID, text: partialAnswer)
                directClient.note(question: text, answer: partialAnswer + " (connection lost)")
            }
            endTurn(id, saying: known.localizedDescription)
        }
    }

    /// Problem instead of an answer: say it aloud (the phone is usually in the pocket) and show it
    private func endTurn(_ id: UUID, saying message: String) {
        guard currentTurnID == id else { return }
        errorMessage = message
        speechManager.say(message)
        pendingSample = nil
        closeTurn(id)
    }

    private func closeTurn(_ id: UUID) {
        currentTurn = nil
        currentTurnID = nil
        finishProcessing()
        speechManager.endAnswer()
        if speechManager.isSpeaking { state = .speaking } else { goIdle() }
        Task { [weak self] in
            // The first sound may come a moment after the last text → save the measurement afterwards
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, let sample = self.pendingSample, sample.fullText != nil, sample.firstSound != nil else { return }
            self.pendingSample = nil
            self.latency.add(sample)
            Stored.save(self.latency, "LatencyLog")
        }
    }

    private func updateMessage(_ id: String?, text: String, tools: [String] = []) {
        guard let id, let index = transcript.lastIndex(where: { $0.id == id }) else { return }
        transcript[index].text = text
        if !tools.isEmpty { transcript[index].toolCalls = tools }
    }

    private func record(_ answer: DirectClaudeClient.Answer) {
        let cost = answer.usage.estimatedCost(line: answer.modelLine)
        sessionQuestions += 1
        sessionCost += cost
        lastModelName = answer.modelName
        ledger.add(cost, at: Date())
        Stored.save(ledger, "SpendLedger")
    }

    // MARK: - Commands the iPhone handles itself

    private func handleLocal(_ command: LocalCommand, text: String) async {
        cancelTurn()
        if command == .stop {
            speechManager.stopSpeaking()
            haptic(.light)
            goIdle()
            return
        }
        transcript.append(TranscriptMessage(role: .user, text: text))
        currentTranscription = ""
        let answer: String
        switch command {
        case .time:
            answer = LocalCommand.spokenTime(Date())
        case .date:
            answer = LocalCommand.spokenDate(Date())
        case .repeatLast:
            answer = lastSpokenAnswer.isEmpty ? "I haven't said anything yet." : lastSpokenAnswer
        case .newConversation:
            resetConversation()
            answer = "Okay, fresh start."
        case .timer(let seconds):
            let result = await phoneActions.handle(PhoneAction(id: UUID().uuidString, kind: .timer, durationSeconds: seconds))
            transcript.append(TranscriptMessage(role: .system, text: (result.ok ? "📱 " : "⚠️ ") + result.message))
            answer = result.ok ? "Timer set for \(LocalCommand.spokenDuration(seconds))." : "I couldn't set the timer. \(result.message)"
        case .cancelTimers:
            let result = await phoneActions.cancelTimers(matching: nil)
            answer = result.ok ? "Timer cancelled." : "No timer is running."
        case .stop:
            return
        }
        transcript.append(TranscriptMessage(role: .assistant, text: answer))
        if command != .newConversation, command != .repeatLast { directClient.note(question: text, answer: answer) }
        lastSpokenAnswer = answer
        speak(answer, audioPath: nil)
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard config.hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    private func executeDirectTool(name: String, input: [String: Any]) async -> DirectClaudeClient.ToolOutput {
        switch name {
        case "take_photo":
            guard let photo = await takePhoto() else {
                return DirectClaudeClient.ToolOutput(text: "No photo. Reason: \(photoProblem ?? "camera not ready")", isError: true)
            }
            return DirectClaudeClient.ToolOutput(text: "Current photo", imageJPEG: photo)
        case "phone_action":
            guard let kind = (input["action"] as? String).flatMap(PhoneAction.Kind.init(rawValue:)) else {
                return DirectClaudeClient.ToolOutput(text: "Unknown action", isError: true)
            }
            let action = PhoneAction(
                id: UUID().uuidString, kind: kind,
                durationSeconds: input["duration_seconds"] as? Int,
                time: input["time"] as? String,
                date: input["date"] as? String,
                label: input["label"] as? String,
                contact: input["contact"] as? String,
                number: input["number"] as? String,
                text: input["text"] as? String,
                destination: input["destination"] as? String
            )
            let result = await phoneActions.handle(action)
            transcript.append(TranscriptMessage(role: .system, text: (result.ok ? "📱 " : "⚠️ ") + result.message))
            return DirectClaudeClient.ToolOutput(text: result.message, isError: !result.ok)
        case "remember":
            guard config.memoryEnabled, let saved = memory.add(input["fact"] as? String ?? "") else {
                return DirectClaudeClient.ToolOutput(text: "Nothing saved (empty or memory off)", isError: true)
            }
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Remembered: \(saved)"))
            return DirectClaudeClient.ToolOutput(text: "Remembered – \(memory.items.count) entries in memory.")
        case "forget":
            let removed = memory.forget(matching: input["fact"] as? String ?? "")
            guard !removed.isEmpty else { return DirectClaudeClient.ToolOutput(text: "Nothing is saved about that.") }
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Forgotten: \(removed.joined(separator: ", "))"))
            return DirectClaudeClient.ToolOutput(text: "Deleted: \(removed.joined(separator: " | "))")
        default:
            return DirectClaudeClient.ToolOutput(text: "Unknown tool \(name)", isError: true)
        }
    }

    private func sendViaGateway(text: String, image: Data?) async {
        let mode = modeManager.activeMode
        // Only send the mode context when it changes (the conversation remembers it)
        var prefix = lastGatewayMode == mode.id ? "" : "[Mode \"\(mode.name)\": \(mode.systemPrompt)]\n\n"
        lastGatewayMode = mode.id
        // Memory once per conversation (the gateway remembers the history); remembering only works in the app there
        if config.memoryEnabled, !gatewayMemorySent, !memory.items.isEmpty {
            prefix = MemoryStore.promptBlock(memory.texts) + "\n" + prefix
        }
        gatewayMemorySent = true
        do {
            let response = try await bridge.chatREST(text: prefix + text, images: image.map { [$0] } ?? [])
            transcript.append(TranscriptMessage(role: .assistant, text: response.text, toolCalls: response.tool_calls.map(\.name)))
            finishProcessing()
            speak(response.text, audioPath: nil)
        } catch {
            errorMessage = error.localizedDescription
            finishProcessing()
        }
    }

    private func handleReply(_ reply: ClaudeBridge.Reply) {
        transcript.append(TranscriptMessage(id: reply.id, role: .assistant, text: reply.text, attachments: reply.attachments))
        finishProcessing()
        if reply.audioPath == nil && reply.audioData == nil {
            transcript.append(TranscriptMessage(role: .system, text: "🔈 [build \(Self.buildNumber)] The PC sent no voice audio – using the iPhone voice"))
        }
        speak(reply.text, audioPath: reply.audioPath, audioData: reply.audioData)
    }

    private static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    private func speak(_ text: String, audioPath: String?, audioData: Data? = nil) {
        speechManager.stopListening()
        state = .speaking
        if let audioData {
            speechManager.playAudioData(audioData)
        } else if let audioPath, let request = bridge.fileRequest(audioPath) {
            speechManager.playRemoteAudio(request: request, fallbackText: text)
        } else {
            if let audioPath {
                transcript.append(TranscriptMessage(role: .system, text: "🔈 Could not build the voice audio address (\(audioPath)) – using the iPhone voice"))
            }
            speechManager.speak(text)
        }
    }

    private func finishProcessing() {
        watchdog?.cancel()
        watchdog = nil
        isProcessing = false
        processingRoute = .none
        if state == .thinking || state == .searching { state = restingState }
    }

    /// The app used to get stuck on "Thinking" forever without a reply.
    private func armWatchdog(replyTimeout: Bool) {
        watchdog?.cancel()
        let delay = replyTimeout ? self.replyTimeout : ackTimeout
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, self.isProcessing else { return }
            self.errorMessage = replyTimeout
                ? "No reply from Claude – is Claude Code still running? Check the terminal for approvals."
                : "Message did not arrive – is Claude Code running with the channel?"
            self.finishProcessing()
        }
    }

    // MARK: - Photo on request (tool request_photo)

    private func handleCaptureRequest(id: String, reason: String?) async {
        notice = "📸 Claude is taking a photo" + (reason.map { ": \($0)" } ?? "")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let photo = await takePhoto()
        if photo == nil { notice = "Photo not possible – glasses ready?" }
        do {
            // Reply even without a photo – otherwise Claude waits in vain
            try await bridge.send(.init(id: "photo-\(UUID().uuidString.prefix(8))",
                                        text: photo == nil ? "(Photo not possible – camera not ready)" : "",
                                        source: activeFrameSource, mode: modeManager.activeMode, image: photo, inReplyTo: id))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Phone actions (tool phone_action)

    private func handlePhoneAction(_ action: PhoneAction) async {
        let result = await phoneActions.handle(action)
        transcript.append(TranscriptMessage(role: .system, text: (result.ok ? "📱 " : "⚠️ ") + result.message))
        if phoneActions.confirmation != nil {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        do {
            try await bridge.sendActionResult(id: action.id, result: result)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func confirmAction(_ option: ActionConfirmation.Option) {
        transcript.append(TranscriptMessage(role: .system, text: "✅ \(option.label)"))
        phoneActions.confirm(option)
    }

    func dismissAction() {
        phoneActions.dismissConfirmation()
        transcript.append(TranscriptMessage(role: .system, text: "⛔ Cancelled"))
    }

    // MARK: - Memory

    /// Send the memory list to Claude on the PC (channel only; direct and gateway get it with the question)
    private func syncMemory() {
        gatewayMemorySent = false
        Task {
            do {
                try await bridge.sendMemory(memory.texts, enabled: config.memoryEnabled)
            } catch {
                print("[Memory] Sync with the PC failed: \(error.localizedDescription)")
            }
        }
    }

    /// Claude on the PC remembered or forgot something
    private func applyMemoryFromPC(op: String, items: [String]) {
        guard config.memoryEnabled else { return }
        switch op {
        case "add":
            items.forEach { memory.add($0, notify: false) }
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Remembered: \(items.joined(separator: ", "))"))
        case "remove":
            memory.remove(texts: items, notify: false)
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Forgotten: \(items.joined(separator: ", "))"))
        default:
            break
        }
    }

    // MARK: - Approvals (permission relay)

    private func handlePermissionRequest(_ request: PermissionRequest) {
        pendingPermission = request
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        // Hands-free: read the question aloud, then answer with "yes"/"no"
        let question = "I'd like to run \(request.toolName). \(request.description). Allow?"
        speak(question, audioPath: nil)
    }

    func answerPermission(_ request: PermissionRequest, allow: Bool) async {
        pendingPermission = nil
        do {
            try await bridge.sendPermission(requestId: request.id, allow: allow)
            transcript.append(TranscriptMessage(role: .system, text: allow ? "✅ \(request.toolName) allowed" : "⛔ \(request.toolName) denied"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static let yesWords = ["ja", "jawohl", "jo", "erlauben", "erlaube", "okay", "ok", "klar", "mach", "yes", "gerne", "anrufen", "senden", "los", "yeah", "yep", "sure", "allow", "approve", "go", "call", "send", "please", "sí", "si", "dale", "claro", "listo", "permitir", "permito", "aprobar", "llamar", "enviar", "manda", "mandá", "vale", "adelante", "bueno"]
    private static let noWords = ["nein", "nö", "ne", "nicht", "ablehnen", "lehne", "stopp", "stop", "no", "abbrechen", "nope", "deny", "reject", "cancel", "never", "nop", "nunca", "cancelar", "cancela", "cancelá", "rechazar", "rechaza", "detente", "basta"]

    /// Read "yes"/"no" from a spoken answer (nil = unclear)
    static func interpretYesNo(_ text: String) -> Bool? {
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let saysNo = words.contains { noWords.contains($0) }
        let saysYes = words.contains { yesWords.contains($0) }
        if saysNo { return false } // when in doubt, deny
        return saysYes ? true : nil
    }

    // MARK: - History

    func resetConversation() {
        cancelTurn()
        speechManager.stopSpeaking()
        transcript.removeAll()
        bridge.resetConversation()
        directClient.reset()
        sessionQuestions = 0
        sessionCost = 0
        lastGatewayMode = nil
        gatewayMemorySent = false
        errorMessage = nil
    }
}

/// Small values kept on the iPhone between starts
enum Stored {
    static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    static func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }
}
