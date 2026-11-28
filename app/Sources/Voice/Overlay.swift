import Cocoa

/// The live preview: a small floating panel near the bottom of the screen showing the words as
/// they are recognised, so a mistake is caught while speaking instead of by rereading.
///
/// Confirmed words are in full colour, the still-changing tail is dimmed. The panel never takes
/// focus or clicks, so the app you are typing into stays in front and receives the paste.
final class Overlay {
    private static let width: CGFloat = 620
    private static let inset: CGFloat = 16
    private static let maxShown = 420          // characters; older text scrolls off the front
    private static let maxHeight: CGFloat = 220

    private let panel: NSPanel
    private let background = NSVisualEffectView()
    private let label = NSTextField(wrappingLabelWithString: "")

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 60),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true
        panel.contentView = background

        label.isSelectable = false
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = Self.width - 2 * Self.inset
        background.addSubview(label)
    }

    func show(confirmed: String, pending: String) {
        let font = NSFont.systemFont(ofSize: 16)
        let text = NSMutableAttributedString()
        var all = confirmed + pending
        if all.trimmingCharacters(in: .whitespaces).isEmpty {
            text.append(NSAttributedString(string: "Listening...",
                                           attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]))
        } else {
            // Keep the newest words visible: trim from the front, never the end.
            var head = confirmed
            if all.count > Self.maxShown {
                let drop = all.count - Self.maxShown
                if drop < head.count {
                    head = "..." + head.dropFirst(drop)
                } else {
                    head = "..."
                }
                all = head + pending
            }
            text.append(NSAttributedString(string: head, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
            text.append(NSAttributedString(string: pending, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        label.attributedStringValue = text

        let textWidth = Self.width - 2 * Self.inset
        let fit = label.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude))
        let textHeight = min(ceil(fit.height), Self.maxHeight)
        let height = textHeight + 2 * Self.inset
        label.frame = NSRect(x: Self.inset, y: Self.inset, width: textWidth, height: textHeight)

        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        panel.setFrame(NSRect(x: area.midX - Self.width / 2, y: area.minY + 90,
                              width: Self.width, height: height), display: true)
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}
