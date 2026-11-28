import Cocoa

/// Types text into the app in front by posting keyboard events, and keeps it in step with a
/// recognition that revises itself: `sync(to:)` backspaces to the first character that differs
/// and types the rest. Clipboard untouched.
///
/// The dictation key (right Option) is still physically held while this types, so every event
/// is posted from a private event source with its modifier flags cleared; otherwise Option
/// would turn letters into symbols and Delete into delete-word.
///
/// Every event carries `marker`, so HoldKey can tell our own keystrokes from the user's and
/// does not mistake them for a chord.
final class Typer {
    static let marker: Int64 = 0x564F_4943      // "VOIC"
    private static let backspaceKey: CGKeyCode = 51
    private static let chunk = 16                // UTF-16 units per event; apps accept up to 20

    private let source = CGEventSource(stateID: .privateState)
    private(set) var typed = ""

    func reset() { typed = "" }

    /// Make the typed text equal `target`. With `allowShrink` false (while speaking), text that
    /// is only shorter, not different, is left alone: the next result usually brings it back.
    /// `maxRewrite` (while speaking) skips a revision that would erase more than that many
    /// characters, such as a comma flipping near the start; the release corrects it once.
    func sync(to target: String, allowShrink: Bool, maxRewrite: Int = .max) {
        let common = typed.commonPrefix(with: target).count
        let extra = typed.count - common
        if extra > maxRewrite {
            // A revision far back (a comma flipping in the first sentence): leave it for the
            // release to correct, but keep typing the new words. Words are aligned by count,
            // so what is on screen keeps growing in step with the speech.
            appendBeyond(target)
            return
        }
        if extra > 0 {
            if !allowShrink && target.count == common { return }
            backspace(extra)
        }
        let rest = String(target.dropFirst(common))
        if !rest.isEmpty { type(rest) }
        typed = String(typed.prefix(common)) + rest
    }

    /// Types the words of `target` past the number of words already on screen.
    private func appendBeyond(_ target: String) {
        let have = typed.split(whereSeparator: \.isWhitespace).count
        var count = 0
        var start: String.Index?
        var i = target.startIndex
        while i < target.endIndex {
            if !target[i].isWhitespace && (i == target.startIndex || target[target.index(before: i)].isWhitespace) {
                if count == have { start = i; break }
                count += 1
            }
            i = target.index(after: i)
        }
        guard let start else { return }
        let rest = (typed.last?.isWhitespace ?? true ? "" : " ") + String(target[start...])
        type(rest)
        typed += rest
    }

    private func type(_ text: String) {
        var units: [UniChar] = []
        func flush() {
            guard !units.isEmpty else { return }
            post(virtualKey: 0, unicode: units)
            units.removeAll()
        }
        for ch in text {           // never split a character across two events
            let u = Array(String(ch).utf16)
            if units.count + u.count > Self.chunk { flush() }
            units += u
        }
        flush()
    }

    private func backspace(_ count: Int) {
        for _ in 0..<count { post(virtualKey: Self.backspaceKey, unicode: nil) }
    }

    private func post(virtualKey: CGKeyCode, unicode: [UniChar]?) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: down)
            else { continue }
            event.flags = []
            if let unicode { event.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode) }
            event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            event.post(tap: .cghidEventTap)
        }
    }
}
