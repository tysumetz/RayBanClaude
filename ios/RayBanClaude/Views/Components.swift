import SwiftUI
import AVFoundation

// MARK: - Approval card (permission relay)

struct PermissionCard: View {
    let request: PermissionRequest
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("J.A.R.V.I.S. wants to run \(request.toolName)", systemImage: "lock.shield.fill")
                .font(.hudDisplay(13))
                .foregroundStyle(Color.hudGold)
                .hudGlow(.hudGold, radius: 4)
            if !request.description.isEmpty {
                Text(request.description).font(.caption).foregroundStyle(Color.hudInk)
            }
            if !request.inputPreview.isEmpty {
                Text(request.inputPreview)
                    .font(.hudMono(11, weight: .regular))
                    .foregroundStyle(Color.hudInk)
                    .lineLimit(4)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.hudBackground.opacity(0.7), in: RoundedRectangle(cornerRadius: HUDMetrics.radius))
                    .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius).strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
            }
            HStack {
                Button(role: .destructive) { answer(false) } label: {
                    Label("Deny", systemImage: "xmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(HUDButtonStyle(color: .hudBad))
                Button { answer(true) } label: {
                    Label("Allow", systemImage: "checkmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(HUDButtonStyle(color: .hudOK, filled: true))
            }
            Text("Or just say \"Yes\" or \"No\".").font(.hudMono(10)).foregroundStyle(Color.hudMuted)
        }
        .padding(14)
        .hudPanel(border: Color.hudGold.opacity(0.7), glow: Color.hudGold.opacity(0.3), accent: .hudGold, tint: .hudGold)
    }
}

// MARK: - iPhone camera preview

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {}

    final class PreviewContainerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer {
            // layerClass is set to AVCaptureVideoPreviewLayer above
            layer as! AVCaptureVideoPreviewLayer // swiftlint:disable:this force_cast
        }
    }
}

// MARK: - Glasses

struct BatteryBadge: View {
    @ObservedObject var rayBanManager: RayBanManager

    var body: some View {
        if let battery = rayBanManager.batteryLevel {
            Text("\(battery)%")
                .font(.hudMono(11, weight: .medium))
                .foregroundStyle(battery < 15 ? Color.hudBad : Color.hudMuted)
                .accessibilityLabel("Glasses battery \(battery) percent")
        }
    }
}

struct RayBanVideoView: UIViewRepresentable {
    @ObservedObject var rayBanManager: RayBanManager

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.backgroundColor = UIColor(Color.hudBackground)
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        return view
    }

    /// Called on every new frame (this used to run on a display link,
    /// which created a task per screen frame).
    func updateUIView(_ uiView: UIImageView, context: Context) {
        uiView.image = rayBanManager.latestImage
    }
}


// MARK: - Running timers

struct TimersBar: View {
    let timers: [RunningTimer]
    let onCancel: (RunningTimer) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(timers) { timer in
                    Button { onCancel(timer) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: timer.isAlarm ? "alarm.fill" : "timer")
                            Text(timer.label).lineLimit(1)
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                Text(Self.remaining(until: timer.fireDate, now: context.date, isAlarm: timer.isAlarm))
                                    .monospacedDigit()
                            }
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).opacity(0.6)
                        }
                        .font(.hudMono(12, weight: .semibold))
                                .foregroundStyle(Color.hudGold)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .hudPanel(border: Color.hudGold.opacity(0.7), glow: Color.hudGold.opacity(0.25), tint: .hudGold)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(timer.isAlarm ? "Alarm" : "Timer") \(timer.label), tap to delete")
                }
            }
            .padding(.horizontal, 16)
        }
    }

    static func remaining(until date: Date, now: Date, isAlarm: Bool) -> String {
        if isAlarm {
            return date.formatted(date: .omitted, time: .shortened)
        }
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

// MARK: - Confirmation before call, message, navigation

struct ActionConfirmationCard: View {
    let confirmation: ActionConfirmation
    let onSelect: (ActionConfirmation.Option) -> Void
    let onCancel: () -> Void

    private var icon: String {
        switch confirmation.kind {
        case .call: return "phone.fill"
        case .message: return "message.fill"
        case .navigate: return "map.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(confirmation.title, systemImage: icon)
                .font(.hudDisplay(14))
                .foregroundStyle(Color.hudOK)
                .hudGlow(.hudOK, radius: 4)
            if case .message(let text) = confirmation.kind {
                Text("“\(text)”").font(.caption).foregroundStyle(Color.hudInk).lineLimit(3)
            }
            ForEach(confirmation.options) { option in
                Button { onSelect(option) } label: {
                    Label(option.label, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(HUDButtonStyle(color: .hudOK, filled: true))
            }
            Button(role: .cancel, action: onCancel) {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(HUDButtonStyle(color: .hudMuted))
            if confirmation.options.count == 1 {
                Text("Or just say \"Yes\" or \"No\".").font(.hudMono(10)).foregroundStyle(Color.hudMuted)
            }
        }
        .padding(14)
        .hudPanel(border: Color.hudOK.opacity(0.7), glow: Color.hudOK.opacity(0.25), accent: .hudOK, tint: .hudOK)
    }
}
