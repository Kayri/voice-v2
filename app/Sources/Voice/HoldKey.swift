import Cocoa

/// Watches one modifier held on its own (right Option) anywhere on the Mac.
///
/// A lone modifier collides least: apps bind Option+key, not Option alone. If any other key
/// or modifier is pressed while it is held, the hold was a chord (Option+e for an accent,
/// Option+Shift...), so the dictation is cancelled rather than finished.
///
/// Listen-only event tap: it observes, never blocks or changes events. Needs Input Monitoring.
final class HoldKey {
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    var onCancel: () -> Void = {}

    private static let rightOptionKeyCode: Int64 = 61
    private static let rightOptionFlag: UInt64 = 0x40     // NX_DEVICERALTKEYMASK

    private var tap: CFMachPort?
    private var held = false
    private var chorded = false

    var isRunning: Bool { tap != nil }

    /// False when Input Monitoring is not granted yet.
    func start() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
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
        case .keyDown:
            chord()
        case .flagsChanged:
            if event.getIntegerValueField(.keyboardEventKeycode) == Self.rightOptionKeyCode {
                let down = event.flags.rawValue & Self.rightOptionFlag != 0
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
