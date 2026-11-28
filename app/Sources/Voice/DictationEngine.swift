import AVFoundation
import Foundation

/// What the app needs from a speech-to-text engine. Apple's (in-process) and the MLX worker's
/// (Parakeet, Whisper) both provide it; the menu switches between them.
protocol DictationEngine: AnyObject {
    var name: String { get }
    /// Live text, on the main thread: (confirmed so far, still-changing tail).
    var onUpdate: ((String, String) -> Void)? { get set }
    func prepare() async throws
    func begin() throws
    func finish() async throws -> String
    func cancel() async
    func shutdown()
}

enum EngineChoice: String, CaseIterable {
    case apple, parakeet, whisper

    var title: String {
        switch self {
        case .apple: "Apple (built in, fastest)"
        case .parakeet: "Parakeet (NVIDIA, local)"
        case .whisper: "Whisper large-v3 turbo (OpenAI, local)"
        }
    }

    func make() -> DictationEngine {
        switch self {
        case .apple: Dictation()
        case .parakeet, .whisper: WorkerDictation(engine: rawValue)
        }
    }
}

/// Mic -> 16 kHz mono Float32, the format Parakeet and Whisper take.
final class MicCapture {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                      channels: 1, interleaved: false)!
    private let engine = AVAudioEngine()

    func start(_ deliver: @escaping ([Float]) -> Void) throws {
        let node = engine.inputNode
        let micFormat = node.outputFormat(forBus: 0)
        guard micFormat.sampleRate > 0,
              let converter = AVAudioConverter(from: micFormat, to: Self.format)
        else { throw Dictation.Failure(description: "no microphone input") }
        node.installTap(onBus: 0, bufferSize: 2048, format: micFormat) { buffer, _ in
            let ratio = Self.format.sampleRate / micFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, out.frameLength > 0, let ch = out.floatChannelData?[0] else { return }
            deliver(Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength))))
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
