import Cocoa
import ServiceManagement

/// The menu bar item and the dictation state machine.
///
///   idle --key down--> recording --key up--> transcribing --text--> idle
///                          |                                 (pasted at the cursor)
///                          +--chord or tap under 0.25 s--> idle (audio discarded)
///
/// The icon is the state, so nothing has to be remembered.
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Phase: Equatable {
        case starting, idle, recording, transcribing
        case problem(String)
    }

    private static let minimumHold: TimeInterval = 0.25

    private var item: NSStatusItem!
    private let menu = NSMenu()
    private let key = HoldKey()
    private let dictation = Dictation()
    private var phase: Phase = .starting { didSet { refresh() } }
    private var pressedAt = Date()
    private var lastResult = "Nothing dictated yet"
    private var permissionTimer: Timer?

    // MARK: launch

    func applicationDidFinishLaunching(_ note: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        item.menu = menu

        key.onPress = { [weak self] in self?.keyDown() }
        key.onRelease = { [weak self] in self?.keyUp() }
        key.onCancel = { [weak self] in self?.cancel(reason: "chord") }

        Log.write("launch")
        if !Permission.microphone.granted { Permission.microphone.request() }
        if !Permission.inputMonitoring.granted { Permission.inputMonitoring.request() }
        if !Permission.accessibility.granted { Permission.accessibility.request() }

        Task { @MainActor in
            do {
                try await dictation.prepare()
                Log.write("model ready")
            } catch {
                Log.write("prepare failed: \(error)")
                phase = .problem("Speech model: \(error)")
                return
            }
            phase = .idle
            checkPermissions()
        }
        // Grants made in System Settings arrive without any callback, so look again.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.checkPermissions()
        }
    }

    private func checkPermissions() {
        if !key.isRunning { _ = key.start() }
        if case .problem = phase, Permission.missing.isEmpty, key.isRunning { phase = .idle }
        refresh()
    }

    // MARK: dictation

    private func keyDown() {
        guard phase == .idle else { return }
        guard Permission.microphone.granted else {
            Permission.microphone.request()
            return
        }
        do {
            try dictation.begin()
            pressedAt = Date()
            phase = .recording
        } catch {
            Log.write("begin failed: \(error)")
            lastResult = "Could not start: \(error)"
            refresh()
        }
    }

    private func keyUp() {
        guard phase == .recording else { return }
        let held = Date().timeIntervalSince(pressedAt)
        if held < Self.minimumHold {
            cancel(reason: "tap")
            return
        }
        phase = .transcribing
        let releasedAt = Date()
        Task { @MainActor in
            do {
                let text = try await dictation.finish()
                let latency = Date().timeIntervalSince(releasedAt)
                if text.isEmpty {
                    lastResult = "Heard nothing"
                    Log.write(String(format: "empty held=%.1fs latency=%.2fs", held, latency))
                } else {
                    let pasted = Paste.insert(text)
                    lastResult = pasted ? "Typed \(text.count) characters"
                                        : "On the clipboard, press Cmd-V (Accessibility not granted)"
                    if !pasted {
                        // Never fail silently: an audible cue, and the grant prompt again.
                        NSSound(named: "Basso")?.play()
                        Permission.accessibility.request()
                    }
                    Log.write(String(format: "dictated chars=%d held=%.1fs latency=%.2fs pasted=%@",
                                     text.count, held, latency, pasted ? "yes" : "no"))
                }
            } catch {
                lastResult = "Failed: \(error)"
                Log.write("finish failed: \(error)")
            }
            phase = .idle
        }
    }

    private func cancel(reason: String) {
        guard phase == .recording else { return }
        Log.write("cancelled \(reason)")
        Task { @MainActor in
            await dictation.cancel()
            phase = .idle
        }
    }

    // MARK: menu

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    private func refresh() {
        let symbol: String
        let status: String
        let missing = Permission.missing
        switch phase {
        case .starting:
            symbol = "mic.badge.ellipsis"; status = "Loading the speech model..."
        case .problem(let why):
            symbol = "mic.slash"; status = why
        case .recording:
            symbol = "mic.fill"; status = "Listening..."
        case .transcribing:
            symbol = "waveform"; status = "Transcribing..."
        case .idle where !missing.isEmpty || !key.isRunning:
            symbol = "mic.badge.xmark"; status = "Needs permission"
        case .idle:
            symbol = "mic"; status = "Ready. Hold right Option to dictate"
        }

        if let button = item?.button {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: status)
            button.image?.isTemplate = true
            button.toolTip = "Voice: \(status)"
        }

        menu.removeAllItems()
        menu.addItem(disabled(status))
        menu.addItem(disabled(lastResult))
        if !missing.isEmpty {
            menu.addItem(.separator())
            for p in missing {
                let entry = NSMenuItem(title: "Grant \(p.name) (\(p.why))...",
                                       action: #selector(grant(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = p
                menu.addItem(entry)
            }
        }
        menu.addItem(.separator())
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        let log = NSMenuItem(title: "Show Log", action: #selector(showLog), keyEquivalent: "")
        log.target = self
        menu.addItem(log)
        let quit = NSMenuItem(title: "Quit Voice", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        entry.isEnabled = false
        return entry
    }

    @objc private func grant(_ sender: NSMenuItem) {
        (sender.representedObject as? Permission)?.request()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            Log.write("login item: \(error)")
        }
        refresh()
    }

    @objc private func showLog() {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Voice/voice.log")
        NSWorkspace.shared.open(url)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
