import Foundation

/// Owns the Kokoro worker and the queue of replies.
///
/// Replies are read in arrival order, one at a time, never over each other. The worker is
/// started on the first reply and kept running (model loaded once); it is stopped after three
/// idle minutes (3). If it cannot start or crashes, the reply is spoken with macOS `say` instead:
/// the wrong voice is the alarm, never silence.
final class Speaker {
    struct Item { let id: Int; let text: String; let voice: String; let project: String }

    var onChange: () -> Void = {}
    private(set) var isSpeaking = false

    private var queue: [Item] = []
    private var current: Item?
    private var nextID = 1
    private var process: Process?
    private var stdin: FileHandle?
    private var ready = false
    private var lineBuffer = Data()
    private var idleTimer: Timer?
    private var fallback: Process?
    private static let idleLimit: TimeInterval = 180

    var pending: Int { queue.count + (current == nil ? 0 : 1) }

    func enqueue(text: String, voice: String, project: String) {
        queue.append(Item(id: nextID, text: text, voice: voice, project: project))
        nextID += 1
        pump()
    }

    /// Stop speaking and drop everything waiting.
    func hush() {
        queue.removeAll()
        if current != nil { send(["cmd": "stop"]) }
        fallback?.terminate()
    }

    // MARK: worker

    private func pump() {
        guard current == nil, let item = queue.first else { return }
        if process == nil { launch() }
        guard ready else { return }               // resumes on the "ready" event
        queue.removeFirst()
        current = item
        idleTimer?.invalidate()
        send(["cmd": "speak", "id": item.id, "text": item.text, "voice": item.voice])
    }

    private func launch() {
        let p = Process()
        p.executableURL = Paths.python
        p.arguments = [Paths.worker.path]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async { self?.received(data) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.workerExited(status: proc.terminationStatus) }
        }
        do {
            try p.run()
            process = p
            stdin = input.fileHandleForWriting
            ready = false
            Log.write("tts worker started")
        } catch {
            Log.write("tts worker failed to start: \(error)")
            sayFallback()
        }
    }

    private func received(_ data: Data) {
        lineBuffer.append(data)
        while let nl = lineBuffer.firstIndex(of: 0x0A) {
            let line = lineBuffer[lineBuffer.startIndex..<nl]
            lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let event = obj["event"] as? String else { continue }
            switch event {
            case "ready":
                ready = true
                Log.write("tts worker ready")
                pump()
            case "started":
                isSpeaking = true
                Log.write("speaking id=\(obj["id"] ?? "?") first_sound=\(obj["first_sound"] ?? "?")s")
                onChange()
            case "done":
                Log.write("spoken id=\(obj["id"] ?? "?") stopped=\(obj["stopped"] ?? false)")
                finishCurrent()
            case "error":
                Log.write("tts error id=\(obj["id"] ?? "?"): \(obj["message"] ?? "")")
                let failed = current
                finishCurrent()
                if let failed { say(failed.text) }
            default:
                break
            }
        }
    }

    private func finishCurrent() {
        current = nil
        isSpeaking = false
        onChange()
        if queue.isEmpty { armIdleTimer() } else { pump() }
    }

    private func workerExited(status: Int32) {
        Log.write("tts worker exited status=\(status)")
        process = nil
        stdin = nil
        ready = false
        if let item = current {            // it died mid-reply: say it rather than lose it
            current = nil
            isSpeaking = false
            say(item.text)
        }
        onChange()
        if !queue.isEmpty && status == 0 { pump() } else if !queue.isEmpty { sayFallback() }
    }

    private func armIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.idleLimit, repeats: false) { [weak self] _ in
            guard let self, self.current == nil, self.queue.isEmpty else { return }
            try? self.stdin?.close()       // worker exits on end of input
        }
    }

    private func send(_ obj: [String: Any]) {
        guard let stdin, let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        try? stdin.write(contentsOf: data + Data([0x0A]))
    }

    // MARK: fallback

    private func sayFallback() {
        let items = queue
        queue.removeAll()
        for item in items { say(item.text) }
    }

    private func say(_ text: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = [String(text.prefix(4000))]
        try? p.run()
        fallback = p
        Log.write("spoke with say (fallback)")
    }
}
