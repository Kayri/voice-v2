import Foundation

/// Parakeet or Whisper, running in the MLX worker (`stt/worker.py`, its own venv in
/// Application Support). The model stays loaded while this engine is selected.
///
/// Audio streams to the worker as you speak; it sends back live re-transcriptions and, on
/// release, the final text. Models load from the local cache only (HF_HUB_OFFLINE): nothing
/// is fetched and no audio leaves the Mac.
final class WorkerDictation: DictationEngine {
    let engine: String
    var name: String { engine == "parakeet" ? "Parakeet" : "Whisper" }
    var onUpdate: ((String, String) -> Void)?

    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var ready: CheckedContinuation<Void, Error>?
    private var final: CheckedContinuation<String, Error>?
    private var session = 0
    private let mic = MicCapture()
    private let writer = DispatchQueue(label: "voice.stt.write")

    init(engine: String) { self.engine = engine }

    func prepare() async throws {
        if process != nil { return }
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
            DispatchQueue.main.async { self?.exited(proc.terminationStatus) }
        }
        try p.run()
        process = p
        stdin = input.fileHandleForWriting
        Log.write("stt worker started engine=\(engine)")
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in ready = c }
    }

    func begin() throws {
        guard process != nil else { throw Dictation.Failure(description: "\(name) is not loaded") }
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
    }

    func shutdown() {
        mic.stop()
        try? stdin?.close()
        process?.terminate()
        process = nil
    }

    private func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        writer.async { [weak self] in try? self?.stdin?.write(contentsOf: data + Data([0x0A])) }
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
                ready?.resume(); ready = nil
            case "partial" where id == session:
                onUpdate?("", obj["text"] as? String ?? "")
            case "final" where id == session:
                Log.write("stt final engine=\(engine) compute=\(obj["seconds"] ?? "?")s")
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

    private func exited(_ status: Int32) {
        Log.write("stt worker exited engine=\(engine) status=\(status)")
        process = nil
        stdin = nil
        let failure = Dictation.Failure(description: "\(name) stopped (status \(status))")
        ready?.resume(throwing: failure); ready = nil
        final?.resume(throwing: failure); final = nil
    }
}
