import Cocoa
import ServiceManagement

/// The menu bar item and the dictation state machine.
///
///   idle --key down--> recording --key up--> transcribing --final text--> idle
///                          |  words typed live as recognised, corrected on release
///                          +--chord or tap under 0.25 s--> idle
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
    private static let engineKey = "dictationEngine"
    private var engineChoice: EngineChoice {
        get { EngineChoice(rawValue: UserDefaults.standard.string(forKey: Self.engineKey) ?? "") ?? .apple }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.engineKey) }
    }
    private lazy var dictation: DictationEngine = makeEngine(engineChoice)

    private func makeEngine(_ choice: EngineChoice) -> DictationEngine {
        let engine = choice.make()
        engine.onUpdate = { [weak self] confirmed, pending in self?.showLive(confirmed, pending) }
        return engine
    }
    private var phase: Phase = .starting { didSet { refresh() } }
    private var pressedAt = Date()
    private var lastResult = "Nothing dictated yet"
    private var permissionTimer: Timer?
    private let typer = Typer()
    private let speaker = Speaker()
    private let voiceMap = VoiceMap()
    private var server: SocketServer?

    private static let speakKey = "speakReplies"
    /// The one switch for speech: on, Claude's replies are read aloud; off, nothing is.
    private var speakReplies: Bool {
        get { UserDefaults.standard.object(forKey: Self.speakKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.speakKey) }
    }

    private static let liveKey = "typeLive"
    /// Type words as they are recognised (default), or the whole text once on release.
    private var typeLive: Bool {
        get { UserDefaults.standard.object(forKey: Self.liveKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.liveKey) }
    }

    private static let fillerKey = "removeFillers"
    private var removeFillers: Bool {
        get { UserDefaults.standard.object(forKey: Self.fillerKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.fillerKey) }
    }

    private func clean(_ text: String) -> String {
        removeFillers ? Cleanup.fillers(text).trimmingCharacters(in: .whitespacesAndNewlines) : text
    }

    // MARK: launch

    func applicationDidFinishLaunching(_ note: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        item.menu = menu

        key.onPress = { [weak self] in self?.keyDown() }
        key.onRelease = { [weak self] in self?.keyUp() }
        key.onCancel = { [weak self] in self?.cancel(reason: "chord") }

        Log.write("launch")
        speaker.onChange = { [weak self] in self?.refresh() }
        let server = SocketServer(path: Paths.socket.path) { [weak self] data in self?.handle(data) }
        do { try server.start(); self.server = server } catch { Log.write("socket failed: \(error)") }
        if !Permission.microphone.granted { Permission.microphone.request() }
        if !Permission.inputMonitoring.granted { Permission.inputMonitoring.request() }
        if !Permission.accessibility.granted { Permission.accessibility.request() }

        loadEngine()
        // Grants made in System Settings arrive without any callback, so look again.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.checkPermissions()
        }
    }

    private func loadEngine() {
        phase = .starting
        let engine = dictation
        Task { @MainActor in
            do {
                try await engine.prepare()
                Log.write("model ready engine=\(engine.name)")
            } catch {
                Log.write("prepare failed engine=\(engine.name): \(error)")
                phase = .problem("\(engine.name) failed to load: \(error)")
                return
            }
            guard engine === dictation else { return }
            phase = .idle
            checkPermissions()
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
        speaker.hush()          // starting to talk means: stop talking to me
        guard Permission.microphone.granted else {
            Permission.microphone.request()
            return
        }
        do {
            try dictation.begin()
            pressedAt = Date()
            phase = .recording
            typer.reset()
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
                let raw = try await dictation.finish()
                let text = clean(raw)
                let latency = Date().timeIntervalSince(releasedAt)
                if text.isEmpty {
                    if !typer.typed.isEmpty { typer.sync(to: "", allowShrink: true) }
                    lastResult = "Heard nothing"
                    Log.write(String(format: "empty held=%.1fs latency=%.2fs", held, latency))
                } else {
                    let pasted: Bool
                    if typeLive, Permission.accessibility.granted {
                        typer.sync(to: text, allowShrink: true)     // exact final text
                        pasted = true
                    } else {
                        pasted = Paste.insert(text)
                    }
                    lastResult = pasted ? "Typed \(text.count) characters"
                                        : "On the clipboard, press Cmd-V (Accessibility not granted)"
                    if !pasted {
                        // Never fail silently: an audible cue, and the grant prompt again.
                        NSSound(named: "Basso")?.play()
                        Permission.accessibility.request()
                    }
                    Log.write(String(format: "dictated engine=%@ chars=%d held=%.1fs latency=%.2fs pasted=%@",
                                     dictation.name, text.count, held, latency, pasted ? "yes" : "no"))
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

    /// Types the recognised words so far, minus the last one, which is still being decided.
    private func showLive(_ confirmed: String, _ pending: String) {
        guard phase == .recording, typeLive, Permission.accessibility.granted else { return }
        var stable = clean(confirmed + pending)
        if !pending.trimmingCharacters(in: .whitespaces).isEmpty,
           let cut = stable.lastIndex(where: { $0.isWhitespace }) {
            stable = String(stable[..<cut])
        } else if !pending.isEmpty {
            stable = ""
        }
        typer.sync(to: stable, allowShrink: false, maxRewrite: 24)
    }

    // MARK: speech

    private func handle(_ data: Data) {
        let event = ClaudeEvent(json: data)
        guard let text = event.text else {
            Log.write("silent \(event.event) project=\(event.project) (\(event.reason))")
            return
        }
        guard speakReplies else {
            Log.write("silent \(event.event) project=\(event.project) (speech is off)")
            return
        }
        let voice = voiceMap.voice(for: event.project)
        Log.write("queued \(event.event) project=\(event.project) voice=\(voice) chars=\(text.count) (\(event.reason))")
        speaker.enqueue(text: text, voice: voice, project: event.project)
    }

    // MARK: menu

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    private func refresh() {
        let symbol: String
        let status: String
        let missing = Permission.missing
        switch phase {
        case .starting:
            symbol = "mic.badge.ellipsis"; status = "Loading \(engineChoice == .apple ? "the speech model" : dictation.name)..."
        case .problem(let why):
            symbol = "mic.slash"; status = why
        case .recording:
            symbol = "mic.fill"; status = "Listening..."
        case .transcribing:
            symbol = "waveform"; status = "Transcribing..."
        case .idle where !missing.isEmpty || !key.isRunning:
            symbol = "mic.badge.xmark"; status = "Needs permission"
        case .idle where speaker.isSpeaking:
            symbol = "speaker.wave.2.fill"; status = "Speaking"
        case .idle:
            symbol = speakReplies ? "mic" : "speaker.slash"
            status = "Ready. Hold right Option to dictate"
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
        let speak = NSMenuItem(title: "Speak Claude's Replies", action: #selector(toggleSpeak), keyEquivalent: "")
        speak.target = self
        speak.state = speakReplies ? .on : .off
        menu.addItem(speak)
        if speaker.pending > 0 {
            let hush = NSMenuItem(title: "Hush (\(speaker.pending) waiting)", action: #selector(hush), keyEquivalent: "")
            hush.target = self
            menu.addItem(hush)
        }
        menu.addItem(voicesMenu())
        menu.addItem(.separator())
        menu.addItem(engineMenu())
        let live = NSMenuItem(title: "Type as I Speak", action: #selector(toggleLive), keyEquivalent: "")
        live.target = self
        live.state = typeLive ? .on : .off
        menu.addItem(live)
        let fillers = NSMenuItem(title: "Remove um and uh", action: #selector(toggleFillers), keyEquivalent: "")
        fillers.target = self
        fillers.state = removeFillers ? .on : .off
        menu.addItem(fillers)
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

    private func voicesMenu() -> NSMenuItem {
        let root = NSMenuItem(title: "Voices", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let assignments = voiceMap.assignments
        if assignments.isEmpty {
            sub.addItem(disabled("No project has spoken yet"))
        }
        for (project, voice) in assignments {
            let entry = NSMenuItem(title: "\(project): \(VoiceMap.label(voice))", action: nil, keyEquivalent: "")
            let choices = NSMenu()
            for v in VoiceMap.voices {
                let pick = NSMenuItem(title: VoiceMap.label(v), action: #selector(pickVoice(_:)), keyEquivalent: "")
                pick.target = self
                pick.representedObject = [project, v]
                pick.state = v == voice ? .on : .off
                choices.addItem(pick)
            }
            entry.submenu = choices
            sub.addItem(entry)
        }
        root.submenu = sub
        return root
    }

    private func engineMenu() -> NSMenuItem {
        let root = NSMenuItem(title: "Dictation Engine: \(dictation.name)", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for choice in EngineChoice.allCases {
            let pick = NSMenuItem(title: choice.title, action: #selector(pickEngine(_:)), keyEquivalent: "")
            pick.target = self
            pick.representedObject = choice.rawValue
            pick.state = choice == engineChoice ? .on : .off
            sub.addItem(pick)
        }
        root.submenu = sub
        return root
    }

    @objc private func pickVoice(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        let (project, voice) = (pair[0], pair[1])
        voiceMap.set(voice, for: project)
        Log.write("voice project=\(project) voice=\(voice)")
        speaker.enqueue(text: "This is \(VoiceMap.label(voice).components(separatedBy: " (").first ?? "the new voice"), for \(project).",
                        voice: voice, project: project)
        refresh()
    }

    @objc private func pickEngine(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = EngineChoice(rawValue: raw),
              choice != engineChoice, phase == .idle || phase == .starting || { if case .problem = phase { return true }; return false }()
        else { return }
        dictation.shutdown()
        engineChoice = choice
        dictation = makeEngine(choice)
        Log.write("engine \(choice.rawValue)")
        loadEngine()
    }

    @objc private func toggleSpeak() {
        speakReplies.toggle()
        if !speakReplies { speaker.hush() }
        Log.write("speech \(speakReplies ? "on" : "off")")
        refresh()
    }

    @objc private func hush() { speaker.hush() }

    @objc private func toggleLive() {
        typeLive.toggle()
        refresh()
    }

    @objc private func toggleFillers() {
        removeFillers.toggle()
        refresh()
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
