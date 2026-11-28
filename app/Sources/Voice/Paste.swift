import Cocoa

/// Puts text at the cursor in whatever app is in front: pasteboard, Cmd-V, then the previous
/// clipboard is put back. The pasted text is marked transient so clipboard managers skip it.
enum Paste {
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// False when Accessibility is not granted: the text is then left on the clipboard,
    /// so it is never lost.
    @discardableResult
    static func insert(_ text: String) -> Bool {
        let board = NSPasteboard.general
        let saved = snapshot(board)

        board.clearContents()
        board.setString(text, forType: .string)
        board.setData(Data(), forType: transient)
        guard AXIsProcessTrusted() else { return false }
        let ours = board.changeCount

        let source = CGEventSource(stateID: .hidSystemState)
        let vKey: CGKeyCode = 9
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }

        // Give the target app time to read the pasteboard, then restore, unless something
        // else has written to it meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard board.changeCount == ours else { return }
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
        }
        return true
    }

    private static func snapshot(_ board: NSPasteboard) -> [NSPasteboardItem] {
        (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }
}
