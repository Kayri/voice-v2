import Cocoa

/// Watches one modifier held on its own (left Control) anywhere on the Mac.
///
/// A lone modifier collides least: apps bind Control+key, not Control alone. If any other
/// key, modifier or mouse button is pressed while it is held, the hold was a chord (Control+C
/// in a terminal, Control+click for a menu, Control+scroll to zoom), so the dictation is
/// cancelled rather than finished.
///
/// Listen-only event tap: it observes, never blocks or changes events. Needs Input Monitoring.
final class HoldKey {
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    var onCancel: () -> Void = {}

    private static let leftControlKeyCode: Int64 = 59
    private static let leftControlFlag: UInt64 = 0x01     // NX_DEVICELCTLKEYMASK

    private var tap: CFMachPort?
    private var held = false
    private var chorded = false

    var isRunning: Bool { tap != nil }

    /// False when Input Monitoring is not granted yet.
    func start() -> Bool {
        if tap != nil { return true }
        let chords: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let mask = chords.reduce(1 << CGEventType.flagsChanged.rawValue) { $0 | (1 << $1.rawValue) }
        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                Unmanaged<HoldKey>.fromOpaque(refcon!).takeUnretainedValue().handle(type, event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        // Keystrokes Voice itself is typing are not the user pressing a chord.
        if event.getIntegerValueField(.eventSourceUserData) == Typer.marker { return }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            chord()
        case .flagsChanged:
            if event.getIntegerValueField(.keyboardEventKeycode) == Self.leftControlKeyCode {
                let down = event.flags.rawValue & Self.leftControlFlag != 0
                if down && !held {
                    held = true
                    chorded = false
                    onPress()
                } else if !down && held {
                    held = false
                    if !chorded { onRelease() }
                }
            } else {
                chord()
            }
        default:
            break
        }
    }

    private func chord() {
        guard held, !chorded else { return }
        chorded = true
        onCancel()
    }
}
