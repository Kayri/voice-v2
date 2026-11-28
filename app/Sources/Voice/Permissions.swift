import AVFoundation
import Cocoa

/// The three grants dictation needs. Each one missing is shown in the menu with a button to
/// fix it: a permission that silently fails looks exactly like a broken app.
enum Permission: CaseIterable {
    case microphone, inputMonitoring, accessibility

    var name: String {
        switch self {
        case .microphone: "Microphone"
        case .inputMonitoring: "Input Monitoring"
        case .accessibility: "Accessibility"
        }
    }

    var why: String {
        switch self {
        case .microphone: "to hear you"
        case .inputMonitoring: "to see the dictation key"
        case .accessibility: "to type the text"
        }
    }

    var granted: Bool {
        switch self {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .inputMonitoring: CGPreflightListenEventAccess()
        case .accessibility: AXIsProcessTrusted()
        }
    }

    /// Shows the system prompt where one exists, and opens the right Settings pane.
    func request() {
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
            open("Privacy_Microphone")
        case .inputMonitoring:
            if !CGRequestListenEventAccess() { open("Privacy_ListenEvent") }
        case .accessibility:
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(opts) { open("Privacy_Accessibility") }
        }
    }

    private func open(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    static var missing: [Permission] { allCases.filter { !$0.granted } }
}
