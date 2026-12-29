import SwiftUI

/// Demo mode for screenshots (simulator without camera, PC and glasses).
/// Start with the arguments `-demo`, optionally `-demoConfirm`, `-demoSettings`, `-demoHistory` or `-demoState <state>`.
enum DemoMode {
    private static let arguments = ProcessInfo.processInfo.arguments

    static var isActive: Bool { arguments.contains("-demo") }
    static var showSettings: Bool { isActive && arguments.contains("-demoSettings") }
    static var showConfirmation: Bool { isActive && arguments.contains("-demoConfirm") }
    static var showHistory: Bool { isActive && arguments.contains("-demoHistory") }

    static var state: SessionState {
        guard let index = arguments.firstIndex(of: "-demoState"), index + 1 < arguments.count else { return .standby }
        switch arguments[index + 1] {
        case "listening": return .listening
        case "thinking": return .thinking
        case "searching": return .searching
        case "speaking": return .speaking
        case "offline": return .disconnected
        default: return .standby
        }
    }
}
