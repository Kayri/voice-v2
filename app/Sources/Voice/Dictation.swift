import AVFoundation
import Speech

/// Speech to text with Apple's on-device SpeechAnalyzer.
///
/// The mic starts the instant the key goes down and audio is queued while the analyzer is
/// being set up, so the first word is never lost. Recognition runs while you speak; on key
/// release only the tail is left to finalise, which keeps release-to-text short.
///
/// The engine is one class with begin / finish / cancel. Swapping in another engine means
/// replacing this file, nothing else.
final class Dictation {

    struct Failure: Error, CustomStringConvertible { let description: String }

    private let locale = Locale(identifier: "en-US")
    private var mic: AVAudioEngine?
    private var micChoice: Microphone.Choice?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var setup: Task<Void, Error>?
    private var collector: Task<String, Error>?

    /// Live text while you speak, on the main thread: (confirmed so far, still-changing tail).
    var onUpdate: ((String, String) -> Void)?

    /// SpeechTranscriber, not DictationTranscriber: measured 2026-11-28, it punctuates the
    /// end of a sentence ("Ship it." and the closing "?") where the dictation one did not,
    /// and the dictation short-form presets returned nothing at all on this Mac.
    ///
    /// Volatile results give the live preview. Measured on the same clips: the final text is
    /// identical with them on or off.
    private func makeTranscriber() -> SpeechTranscriber {
        let p = SpeechTranscriber.Preset.transcription
        return SpeechTranscriber(locale: locale, transcriptionOptions: p.transcriptionOptions,
                                 reportingOptions: p.reportingOptions.union([.volatileResults, .fastResults]),
                                 attributeOptions: p.attributeOptions)
    }

    /// Downloads the on-device model if needed and loads it once, so the first real
    /// dictation is not the slow one.
    func prepare() async throws {
        guard await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil else {
            throw Failure(description: "English (US) dictation is not available on this Mac")
        }
        let probe = makeTranscriber()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe]),
              let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate / 2))
        else { return }
        silence.frameLength = silence.frameCapacity
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        cont.yield(AnalyzerInput(buffer: silence))
        cont.finish()
        let analyzer = SpeechAnalyzer(modules: [probe])
        let drain = Task { for try await _ in probe.results {} }
        try await analyzer.start(inputSequence: stream)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        _ = try? await drain.value
    }

    /// The engine for this dictation, on the microphone `Microphone.choice()` names. A new
    /// engine when the choice changed, so nothing read from the previous device stays cached.
    private func engine() -> AVAudioEngine {
        let want = Microphone.choice()
        if let mic, want == nil || want == micChoice { return mic }
        let fresh = AVAudioEngine()
        var said = "mic system default"
        if let want {
            let name = Microphone.name(want.device)
            if let unit = fresh.inputNode.audioUnit, Microphone.select(want.device, on: unit) {
                said = "mic \(name)" + (want.sparesHeadset ? ", sparing the Bluetooth headset" : "")
            } else {
                said = "mic system default, \(name) could not be selected"
            }
        }
        micChoice = want
        mic = fresh
        Log.write(said)
        return fresh
    }

    /// Key down. Starts the mic synchronously, then sets up recognition in the background.
    func begin() throws {
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        input = cont
        let mic = engine()
        let node = mic.inputNode
        let micFormat = node.outputFormat(forBus: 0)
        guard micFormat.sampleRate > 0 else { throw Failure(description: "no microphone input") }

        let transcriber = makeTranscriber()
        let update = onUpdate
        collector = Task {
            var confirmed = ""
            for try await r in transcriber.results {
                let text = String(r.text.characters)
                var tail = ""
                if r.isFinal { confirmed += text } else { tail = text }
                let shown = confirmed
                DispatchQueue.main.async { update?(shown, tail) }
            }
            return confirmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Converter is created lazily once the analyzer's preferred format is known; until
        // then raw mic buffers are held here (a fraction of a second at most).
        let lock = NSLock()
        var converter: AVAudioConverter?
        var target: AVAudioFormat?
        var pending: [AVAudioPCMBuffer] = []

        func deliver(_ buffer: AVAudioPCMBuffer) {
            guard let target else { pending.append(buffer); return }
            if let converted = Self.convert(buffer, to: target, with: &converter) {
                cont.yield(AnalyzerInput(buffer: converted))
            }
        }

        node.installTap(onBus: 0, bufferSize: 2048, format: micFormat) { buffer, _ in
            lock.withLock { deliver(buffer) }
        }
        mic.prepare()
        try mic.start()

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        setup = Task {
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber],
                                                                       considering: micFormat) ?? micFormat
            try await analyzer.prepareToAnalyze(in: format)
            lock.withLock {
                target = format
                let queued = pending
                pending = []
                for b in queued { deliver(b) }
            }
            try await analyzer.start(inputSequence: stream)
        }
    }

    /// Key up. Returns the text.
    func finish() async throws -> String {
        stopMic()
        input?.finish()
        defer { reset() }
        try await setup?.value
        try await analyzer?.finalizeAndFinishThroughEndOfInput()
        return try await collector?.value ?? ""
    }

    /// Chord or too-short tap: throw the audio away.
    func cancel() async {
        stopMic()
        input?.finish()
        setup?.cancel()
        collector?.cancel()
        await analyzer?.cancelAndFinishNow()
        reset()
    }

    /// For testing without a mic: transcribe an audio file with the same engine settings.
    func transcribe(file url: URL) async throws -> String {
        let file = try AVAudioFile(forReading: url)
        let transcriber = makeTranscriber()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collect = Task {
            var parts: [String] = []
            for try await r in transcriber.results where r.isFinal { parts.append(String(r.text.characters)) }
            return parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collect.value
    }

    private func stopMic() {
        mic?.inputNode.removeTap(onBus: 0)
        mic?.stop()
    }

    private func reset() {
        analyzer = nil
        input = nil
        setup = nil
        collector = nil
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat,
                                with converter: inout AVAudioConverter?) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if converter == nil { converter = AVAudioConverter(from: buffer.format, to: format) }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}
