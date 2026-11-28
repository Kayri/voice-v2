import Foundation

/// Parakeet or Whisper, running in the MLX worker (`stt/worker.py`, its own venv in
/// Application Support).
///
/// Memory, measured 2026-11-28 for Parakeet: about 1.3 GB while loaded, 0% CPU when idle,
/// about 1.9 GB peak while transcribing. So the worker is not kept around: it starts on the
/// key press, and quits after `idleLimit` without dictation. Starting takes well under a
/// second; the mic records from the first instant and the audio waits until the model is
/// ready, so no words are lost.
///
/// Models load from the local cache only (HF_HUB_OFFLINE): nothing is fetched and no audio
/// leaves the Mac.
final class WorkerDictation: DictationEngine {
    static let idleLimit: TimeInterval = 180

    let engine: String
    var name: String { engine == "parakeet" ? "Parakeet" : "Whisper" }
    var onUpdate: ((String, String) -> Void)?
    var isLoaded: Bool { process != nil }

    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var final: CheckedContinuation<String, Error>?
    private var session = 0
    private let mic = MicCapture()
    private var idleTimer: Timer?

    // Owned by `writer`: messages wait here until the worker says it is ready.
    private let writer = DispatchQueue(label: "voice.stt.write")
    private var workerReady = false
    private var waiting: [Data] = []

    init(engine: String) { self.engine = engine }

    /// Nothing is loaded up front; only check the worker is installed.
    func prepare() async throws {
        guard FileManager.default.isExecutableFile(atPath: Paths.sttPython.path),
              FileManager.default.fileExists(atPath: Paths.sttWorker.path)
        else { throw Dictation.Failure(description: "the dictation worker is not installed (run app/build.sh)") }
    }

    func begin() throws {
        idleTimer?.invalidate()
        if process == nil { try launch() }
        session += 1
        send(["cmd": "begin", "id": session])
        try mic.start { [weak self] samples in
            var pcm = Data(capacity: samples.count * 2)
            for s in samples {
                var v = Int16(max(-1, min(1, s)) * 32767).littleEndian
                withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
            }
            self?.send(["cmd": "audio", "pcm": pcm.base64EncodedString()])
        }
    }

    func finish() async throws -> String {
        mic.stop()
        send(["cmd": "end"])
        defer { armIdleTimer() }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            final = c
            let id = session
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                guard let self, self.session == id, let pending = self.final else { return }
                self.final = nil
                pending.resume(throwing: Dictation.Failure(description: "\(self.name) took too long"))
            }
        }
    }

    func cancel() async {
        mic.stop()
        send(["cmd": "cancel"])
        armIdleTimer()
    }

    func shutdown() {
        idleTimer?.invalidate()
        mic.stop()
        try? stdin?.close()          // the worker exits at the end of its input
        process = nil
        stdin = nil
        writer.async { self.workerReady = false; self.waiting.removeAll() }
    }

    // MARK: worker process

    private func launch() throws {
        let p = Process()
        p.executableURL = Paths.sttPython
        p.arguments = [Paths.sttWorker.path, engine]
        var env = ProcessInfo.processInfo.environment
        env["HF_HUB_OFFLINE"] = "1"
        env["TOKENIZERS_PARALLELISM"] = "false"
        p.environment = env
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            DispatchQueue.main.async { self?.received(data) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.exited(proc, status: proc.terminationStatus) }
        }
        writer.sync { workerReady = false; waiting.removeAll() }
        try p.run()
        process = p
        stdin = input.fileHandleForWriting
        Log.write("stt worker started engine=\(engine)")
    }

    private func armIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.idleLimit, repeats: false) { [weak self] _ in
            guard let self, self.process != nil, self.final == nil else { return }
            Log.write("stt worker unloaded engine=\(self.engine) (idle \(Int(Self.idleLimit))s)")
            self.shutdown()
        }
    }

    private func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let line = data + Data([0x0A])
        writer.async { [weak self] in
            guard let self else { return }
            if self.workerReady { try? self.stdin?.write(contentsOf: line) } else { self.waiting.append(line) }
        }
    }

    private func received(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let event = obj["event"] as? String else { continue }
            let id = obj["id"] as? Int
            switch event {
            case "ready":
                Log.write("stt worker ready engine=\(engine)")
                writer.async { [weak self] in
                    guard let self else { return }
                    for queued in self.waiting { try? self.stdin?.write(contentsOf: queued) }
                    self.waiting.removeAll()
                    self.workerReady = true
                }
            case "partial" where id == session:
                onUpdate?("", obj["text"] as? String ?? "")
            case "final" where id == session:
                Log.write("stt final engine=\(engine) compute=\(obj["seconds"] ?? "?")s " +
                          "active=\(obj["active_mb"] ?? "?")MB peak=\(obj["peak_mb"] ?? "?")MB")
                final?.resume(returning: obj["text"] as? String ?? ""); final = nil
            case "error":
                let message = obj["message"] as? String ?? "error"
                Log.write("stt error engine=\(engine): \(message)")
                final?.resume(throwing: Dictation.Failure(description: message)); final = nil
            default:
                break
            }
        }
    }

    private func exited(_ proc: Process, status: Int32) {
        Log.write("stt worker exited engine=\(engine) status=\(status)")
        guard proc === process || process == nil else { return }   // an old worker, already replaced
        process = nil
        stdin = nil
        writer.async { self.workerReady = false; self.waiting.removeAll() }
        final?.resume(throwing: Dictation.Failure(description: "\(name) stopped (status \(status))"))
        final = nil
    }
}
