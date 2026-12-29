import SwiftUI
import UIKit

// Look of J.A.R.V.i.S.: white and ice blue, soft glass, native type. All colors live here.

extension Color {
    /// Color from a 24-bit value like 0x49E2FF
    init(rgb: UInt32, opacity: Double = 1) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0,
            opacity: opacity
        )
    }

    /// Different color in light and dark mode
    init(light: UInt32, dark: UInt32, lightOpacity: Double = 1, darkOpacity: Double = 1) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(Color(rgb: dark, opacity: darkOpacity)) : UIColor(Color(rgb: light, opacity: lightOpacity))
        })
    }

    // Official J.A.R.V.i.S. colors
    static let brandWhite = Color(rgb: 0xFFFFFF)
    static let brandIce = Color(rgb: 0xF3FAFF)
    static let brandLightBlue = Color(rgb: 0xBDE8FF)
    static let brandCyan = Color(rgb: 0x48E5F5)
    static let brandBlue = Color(rgb: 0x258BFF)
    static let brandNavy = Color(rgb: 0x10243E)
    static let brandMidnight = Color(rgb: 0x071426)

    /// Base of all surfaces
    static let hudBackground = Color(light: 0xFFFFFF, dark: 0x071426)
    /// Slightly different base, e.g. for fields
    static let hudSurface = Color(light: 0xF3FAFF, dark: 0x10243E)
    /// Semi-transparent panel
    static let hudPanel = Color(light: 0xFFFFFF, dark: 0x10243E, lightOpacity: 0.72, darkOpacity: 0.66)
    /// Primary color for controls (dark enough to read on white)
    static let hudCyan = Color(light: 0x1673E0, dark: 0x6BB8FF)
    /// Secondary color (timers, follow-up questions)
    static let hudGold = Color(light: 0x10243E, dark: 0xBDE8FF)
    /// Hairlines
    static let hudLine = Color(light: 0xBDE8FF, dark: 0x258BFF, lightOpacity: 0.6, darkOpacity: 0.22)
    static let hudLineStrong = Color(light: 0xBDE8FF, dark: 0x258BFF, lightOpacity: 0.95, darkOpacity: 0.38)
    /// Text
    static let hudInk = Color(light: 0x10243E, dark: 0xF3FAFF)
    static let hudMuted = Color(light: 0x50667F, dark: 0x9DB6D0)
    /// Status colors
    static let hudOK = Color(light: 0x0B7F6B, dark: 0x5FE3C4)
    static let hudWarn = Color(light: 0x9A5B00, dark: 0xFFCB6B)
    static let hudBad = Color(light: 0xC22B45, dark: 0xFF8093)
    static let hudGlow = Color(light: 0x48E5F5, dark: 0x258BFF, lightOpacity: 0.35, darkOpacity: 0.35)
}

extension Font {
    /// Small text for labels and status – native typeface, grows with the text size setting
    static func hudMono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: UIFontMetrics.default.scaledValue(for: max(size, 12)), weight: weight)
    }

    /// Headlines
    static func hudDisplay(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: UIFontMetrics.default.scaledValue(for: size + 2), weight: weight)
    }
}

enum HUDMetrics {
    static let radius: CGFloat = 18
    static let hairline: CGFloat = 0.5
}

// MARK: - Panels

/// Soft glass panel
struct HUDPanelModifier: ViewModifier {
    var border: Color = .hudLine
    var glow: Color?
    var accent: Color?
    var tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(Color.hudPanel)
                }
                .shadow(color: Color.brandNavy.opacity(0.08), radius: 14, y: 6)
            }
            .overlay(shape.strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
    }
}

extension View {
    func hudPanel(border: Color = .hudLine, glow: Color? = nil, accent: Color? = nil, tint: Color? = nil) -> some View {
        modifier(HUDPanelModifier(border: border, glow: glow, accent: accent, tint: tint))
    }

    /// Kept as a hook for the older screens – the new look glows only in the orb
    func hudGlow(_ color: Color = .hudCyan, radius: CGFloat = 6) -> some View { self }

    /// Background and rows for lists in settings, memory and guides
    func hudList() -> some View {
        scrollContentBackground(.hidden)
            .background(HUDBackdrop().ignoresSafeArea())
            .tint(.hudCyan)
    }

    /// Row surface of a list section
    func hudSection() -> some View {
        listRowBackground(Color.hudPanel)
            .listRowSeparatorTint(.hudLine)
    }
}

/// Background of all screens: white to ice blue, or midnight to navy
struct HUDBackdrop: View {
    var body: some View {
        LinearGradient(colors: [Color.hudBackground, Color.hudBackground, Color.hudSurface,
                                Color(light: 0xBDE8FF, dark: 0x10243E, lightOpacity: 0.75)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .background(Color.hudBackground)
            .allowsHitTesting(false)
    }
}

/// Small label in technical type, e.g. section headers
struct HUDLabel: View {
    let text: String
    var color: Color = .hudCyan

    init(_ text: String, color: Color = .hudCyan) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .textCase(nil)
            .foregroundStyle(Color.hudMuted)
    }
}

extension Section where Parent == HUDLabel, Content: View, Footer == EmptyView {
    /// List section with a HUD label as header
    init(hud title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { HUDLabel(title) })
    }
}

/// Number of a guide step as a HUD counter
struct HUDStepBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.hudMono(13, weight: .semibold))
            .foregroundStyle(Color.hudCyan)
            .frame(width: 24, height: 24)
            .background(Color.hudGlow.opacity(0.35), in: Circle())
            .overlay(Circle().strokeBorder(Color.hudCyan, lineWidth: HUDMetrics.hairline))
            .hudGlow(radius: 4)
    }
}

// MARK: - Buttons

/// Rounded button: filled (primary action) or quiet
struct HUDButtonStyle: ButtonStyle {
    var color: Color = .hudCyan
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(filled ? Color.hudBackground : color)
            .padding(.horizontal, 16)
            .frame(minHeight: 46)
            .background(filled ? color : color.opacity(0.10), in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - Navigation bar

@MainActor
enum HUDAppearance {
    /// Navigation bar titles in the text color of the app
    static func apply() {
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.foregroundColor: UIColor(Color.hudInk)]
        bar.titleTextAttributes = [.foregroundColor: UIColor(Color.hudInk)]
    }
}
