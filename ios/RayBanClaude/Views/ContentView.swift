import SwiftUI

/// Main screen: the orb, what is being said, and three controls. Everything else is one step away.
struct ContentView: View {
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var showCamera = false
    @State private var showKeyboard = false
    @State private var textInput = ""
    @State private var hasRequestedPermissions = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        screenWithSheets
            .alert("Pair with PC?", isPresented: pairingBinding) {
                Button("Pair") { viewModel.confirmPairing() }
                Button("Cancel", role: .cancel) { viewModel.pendingPairing = nil }
            } message: {
                Text(pairingMessage)
            }
            .onChange(of: viewModel.notice) { _, notice in hideNoticeLater(notice) }
            .onChange(of: viewModel.config.keepScreenOn) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
            .onChange(of: scenePhase) { _, phase in viewModel.scenePhaseChanged(phase) }
            .onAppear {
                UIApplication.shared.isIdleTimerDisabled = viewModel.config.keepScreenOn
                if DemoMode.showSettings { showSettings = true }
                if DemoMode.showHistory { showHistory = true }
            }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
            .task { await requestPermissionsAndConnect() }
    }

    private var screenWithSheets: some View {
        screen
            .sheet(item: messageDraftBinding) { draft in
                MessageComposeView(draft: draft) { viewModel.phoneActions.messageDraft = nil }.ignoresSafeArea()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(viewModel: viewModel, rayBanManager: viewModel.rayBanManager, modeManager: viewModel.modeManager)
            }
            .sheet(isPresented: $showHistory) { HistoryView(viewModel: viewModel) }
            .fullScreenCover(isPresented: $showCamera) { PhoneCameraView(viewModel: viewModel) }
    }

    private var screen: some View {
        ZStack {
            HUDBackdrop().ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                extras
                stage
                prompts
                if showKeyboard { inputBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
                controls
                historyHandle
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 40).onEnded { drag in
            if drag.translation.height < -60, abs(drag.translation.width) < 80 { showHistory = true }
        })
        .animation(.smooth(duration: 0.3), value: viewModel.state)
        .animation(.smooth(duration: 0.3), value: showKeyboard)
        .animation(.smooth(duration: 0.25), value: viewModel.errorMessage)
        .animation(.smooth(duration: 0.25), value: viewModel.notice)
    }

    // MARK: - Top

    private var topBar: some View {
        ZStack {
            Text("J.A.R.V.I.S.")
                .font(.headline.weight(.medium))
                .tracking(2)
                .foregroundStyle(Color.hudInk)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityLabel("Jarvis")
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 64)
            HStack {
                sourceMenu
                Spacer()
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Settings")
            }
            .foregroundStyle(Color.hudInk.opacity(0.75))
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    /// Camera source, expert mode and sample questions
    private var sourceMenu: some View {
        Menu {
            Picker("Camera", selection: $viewModel.activeFrameSource) {
                ForEach(FrameSourceType.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
            }
            Menu("Mode: \(viewModel.modeManager.activeMode.name)") {
                ForEach(viewModel.modeManager.visibleModes) { mode in
                    Button {
                        viewModel.modeManager.setActiveMode(mode)
                    } label: {
                        Label(mode.name, systemImage: mode.id == viewModel.modeManager.activeMode.id ? "checkmark" : mode.icon)
                    }
                }
            }
            Menu("Try asking") {
                ForEach(viewModel.modeManager.activeMode.quickActions, id: \.self) { action in
                    Button(action) { Task { await viewModel.sendText(action) } }
                }
            }
            Section(viewModel.frameSourceStatus.label) { EmptyView() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: viewModel.activeFrameSource.icon).font(.title3)
                if viewModel.activeFrameSource == .rayBan { BatteryBadge(rayBanManager: viewModel.rayBanManager) }
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Camera and modes. \(viewModel.activeFrameSource.rawValue), \(viewModel.frameSourceStatus.label)")
    }

    @ViewBuilder
    private var extras: some View {
        if !viewModel.phoneActions.timers.isEmpty {
            TimersBar(timers: viewModel.phoneActions.timers) { viewModel.phoneActions.cancel($0) }.padding(.top, 6)
        }
        if !viewModel.canTalk && !viewModel.config.isConfigured && !viewModel.config.hasDirectKey {
            Button { showSettings = true } label: {
                Label("Add your Claude key in Settings to begin", systemImage: "key")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.hudInk)
                    .padding(14)
                    .frame(maxWidth: .infinity)
                    .hudPanel()
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
        }
    }

    // MARK: - Orb and text

    private var stage: some View {
        GeometryReader { space in
            let textHeight = min(space.size.height * (typeSize.isAccessibilitySize ? 0.5 : 0.36), 240)
            let side = max(120, min(space.size.width * 0.94, space.size.height - textHeight))
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Button(action: tapOrb) {
                    OrbView(mood: mood, completed: viewModel.completedAnswers)
                        .frame(width: side, height: side)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(micLabel)
                .accessibilityValue(viewModel.state.rawValue)
                spokenText.frame(height: textHeight, alignment: .top)
                Spacer(minLength: 0)
            }
            .frame(width: space.size.width)
        }
    }

    private var spokenText: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 8) {
                    if showsStateLine {
                        Text(stateLine).font(.subheadline.weight(.medium)).foregroundStyle(Color.hudMuted)
                    }
                    if !viewModel.currentTranscription.isEmpty {
                        Text(viewModel.currentTranscription).font(.title3).foregroundStyle(Color.hudInk)
                    } else if let answer = currentAnswer {
                        Text(answer).font(.title3).foregroundStyle(Color.hudInk).id("answer")
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28)
            }
            .onChange(of: currentAnswer) { _, _ in proxy.scrollTo("answer", anchor: .bottom) }
            // Long answers fade out instead of being cut through the middle of a line
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        }
    }

    /// The answer stays readable until the next question
    private var currentAnswer: String? {
        guard viewModel.state != .listening, let last = viewModel.transcript.last(where: { $0.role != .system }),
              last.role == .assistant else { return nil }
        return last.text
    }

    private var showsStateLine: Bool {
        viewModel.state != .speaking && !(viewModel.state == .listening && !viewModel.currentTranscription.isEmpty)
    }

    private var stateLine: String {
        switch viewModel.state {
        case .disconnected: return "Offline – tap to connect"
        case .idle: return "Tap to talk"
        case .standby: return "Say “Hey Jarvis”"
        case .listening: return "I'm listening"
        case .thinking: return "Thinking"
        case .searching: return "Searching the web"
        case .speaking: return ""
        }
    }

    private var mood: OrbMood {
        switch viewModel.state {
        case .disconnected: return .offline
        case .idle, .standby: return .idle
        case .listening: return .listening
        case .thinking: return .thinking
        case .searching: return .searching
        case .speaking: return .speaking
        }
    }

    // MARK: - Follow-up questions and messages

    private var prompts: some View {
        VStack(spacing: 10) {
            if let confirmation = viewModel.phoneActions.confirmation {
                ActionConfirmationCard(confirmation: confirmation, onSelect: { viewModel.confirmAction($0) }, onCancel: { viewModel.dismissAction() })
            }
            if let request = viewModel.pendingPermission {
                PermissionCard(request: request) { allow in Task { await viewModel.answerPermission(request, allow: allow) } }
            }
            if let code = viewModel.codeToast {
                HStack(spacing: 12) {
                    Text(code.value).font(.subheadline).lineLimit(2).foregroundStyle(Color.hudInk)
                    Spacer()
                    Button { viewModel.copyCodeToClipboard(code) } label: { Image(systemName: "doc.on.doc").frame(width: 44, height: 44) }
                        .accessibilityLabel("Copy code")
                    Button { viewModel.sendCodeToChat(code) } label: { Image(systemName: "arrow.up").frame(width: 44, height: 44) }
                        .accessibilityLabel("Ask about this code")
                }
                .padding(.leading, 16)
                .hudPanel()
            }
            if let error = viewModel.errorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Color.hudBad)
                    Text(error).font(.subheadline).foregroundStyle(Color.hudInk)
                    Spacer(minLength: 0)
                    Button { viewModel.errorMessage = nil } label: { Image(systemName: "xmark").font(.footnote).frame(width: 44, height: 44) }
                        .foregroundStyle(Color.hudMuted)
                        .accessibilityLabel("Dismiss message")
                }
                .padding(.leading, 16)
                .hudPanel()
            } else if let notice = viewModel.notice {
                Text(notice)
                    .font(.subheadline)
                    .foregroundStyle(Color.hudInk)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .hudPanel()
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    // MARK: - Controls

    private var controls: some View {
        HStack(spacing: 34) {
            controlButton("camera", label: "Ask about what you see") {
                if viewModel.activeFrameSource == .iPhone {
                    showCamera = true
                } else {
                    Task { await viewModel.sendText(SessionViewModel.gesturePhotoQuestion) }
                }
            }
            Button(action: tapOrb) {
                Image(systemName: micIcon)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 72, height: 72)
                    .background(LinearGradient(colors: [Color(rgb: 0x3FA4FF), Color(rgb: 0x1673E0)], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: Circle())
                    .shadow(color: Color.brandBlue.opacity(0.28), radius: 14, y: 6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(micLabel)
            controlButton("keyboard", label: showKeyboard ? "Hide keyboard" : "Type a message") {
                showKeyboard.toggle()
                inputFocused = showKeyboard
            }
        }
        .padding(.top, 6)
    }

    private func controlButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Color.hudInk.opacity(0.8))
                .frame(width: 54, height: 54)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var historyHandle: some View {
        Button { showHistory = true } label: {
            Image(systemName: "chevron.compact.up")
                .font(.title2)
                .foregroundStyle(Color.hudMuted.opacity(0.7))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Conversation history")
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField("Message", text: $textInput, axis: .vertical)
                .lineLimit(1...4)
                .focused($inputFocused)
                .foregroundStyle(Color.hudInk)
                .onSubmit(sendTextInput)
            if !textInput.isEmpty {
                Button(action: sendTextInput) {
                    Image(systemName: "arrow.up.circle.fill").font(.title).foregroundStyle(Color.hudCyan)
                }
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .hudPanel()
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private func sendTextInput() {
        let text = textInput
        textInput = ""
        inputFocused = false
        showKeyboard = false
        Task { await viewModel.sendText(text) }
    }

    /// Orb and microphone button do the same: talk, interrupt or connect
    private func tapOrb() {
        if viewModel.config.hapticsEnabled { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        if viewModel.state == .speaking {
            viewModel.interruptSpeaking()
        } else if viewModel.canTalk {
            viewModel.toggleListening()
        } else {
            Task { await viewModel.connect() }
        }
    }

    private var micIcon: String {
        switch viewModel.state {
        case .listening: return "stop.fill"
        case .speaking: return "hand.raised.fill"
        case .disconnected: return "arrow.clockwise"
        default: return "mic.fill"
        }
    }

    private var micLabel: String {
        switch viewModel.state {
        case .listening: return "Stop listening"
        case .speaking: return "Interrupt"
        case .disconnected: return "Connect"
        default: return "Talk to Jarvis"
        }
    }

    // MARK: - Bindings and flows

    private var messageDraftBinding: Binding<MessageDraft?> {
        Binding(get: { viewModel.phoneActions.messageDraft }, set: { viewModel.phoneActions.messageDraft = $0 })
    }

    private var pairingBinding: Binding<Bool> {
        Binding(get: { viewModel.pendingPairing != nil }, set: { if !$0 { viewModel.pendingPairing = nil } })
    }

    private var pairingMessage: String {
        let host = viewModel.pendingPairing?.host ?? ""
        let port = viewModel.pendingPairing.map { String($0.port) } ?? ""
        return "J.A.R.V.I.S. will connect to \(host):\(port). Only confirm if you just scanned the QR code in your own dashboard."
    }

    private func hideNoticeLater(_ notice: String?) {
        guard notice != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if viewModel.notice == notice { viewModel.notice = nil }
        }
    }

    private func requestPermissionsAndConnect() async {
        guard !hasRequestedPermissions, !DemoMode.isActive else { return }
        hasRequestedPermissions = true
        if await viewModel.speechManager.requestAuthorization() {
            await viewModel.connect()
            if viewModel.config.voiceEngine == .natural { NaturalVoice.shared.downloadOnWiFi(voice: viewModel.config.naturalVoice) }
        } else {
            viewModel.errorMessage = "I'm not allowed to use the microphone. Turn on Microphone and Speech Recognition for J.A.R.V.I.S. in iPhone Settings. You can still type."
            await viewModel.connect()
        }
    }
}

/// Everything said so far
struct HistoryView: View {
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.transcript.isEmpty {
                    ContentUnavailableView("Nothing here yet", systemImage: "text.bubble", description: Text("Your conversation will show up here."))
                } else {
                    TranscriptView(messages: viewModel.transcript, fileRequest: viewModel.bridge.fileRequest)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HUDBackdrop().ignoresSafeArea())
            .navigationTitle("Conversation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("New") { viewModel.resetConversation() }.disabled(viewModel.transcript.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) }
            }
        }
    }
}

/// Viewfinder of the iPhone camera with one button: "What do you see?"
struct PhoneCameraView: View {
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            CameraPreviewView(session: viewModel.cameraManager.captureSession).ignoresSafeArea()
            HStack(spacing: 40) {
                Button("Close") { dismiss() }.foregroundStyle(.white).frame(minWidth: 70, minHeight: 44)
                Button {
                    Task { await viewModel.sendText(SessionViewModel.gesturePhotoQuestion) }
                    dismiss()
                } label: {
                    Circle().fill(.white).frame(width: 68, height: 68).overlay(Circle().strokeBorder(Color.brandBlue, lineWidth: 3).padding(5))
                }
                .accessibilityLabel("Ask what this is")
                Color.clear.frame(width: 70, height: 44)
            }
            .padding(.bottom, 28)
        }
    }
}
