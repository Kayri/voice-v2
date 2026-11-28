// apple-stt: transcribe audio files with Apple's on-device SpeechAnalyzer (macOS 26+).
//
//   apple-stt --engine speech|dictation [--vocab "a,b,c"] file.wav ...
//
// Prints one JSON line per file: {"file", "text", "seconds"}. The first file is run once
// untimed so the model is loaded and the timings that follow are warm, matching the Python
// engines. On error prints {"error": "..."} and exits 1.

import AVFoundation
import Foundation
import Speech

struct Fail: Error, CustomStringConvertible { let description: String }

func emit(_ obj: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}

func collect<S: AsyncSequence>(_ results: S) async throws -> String
where S.Element: SpeechModuleResult {
    var parts: [String] = []
    for try await r in results where r.isFinal {
        if let t = (r as? SpeechTranscriber.Result)?.text ?? (r as? DictationTranscriber.Result)?.text {
            parts.append(String(t.characters))
        }
    }
    return parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
}

func transcribe(_ url: URL, engine: String, locale: Locale, vocab: [String]) async throws -> String {
    let file = try AVAudioFile(forReading: url)
    let module: any SpeechModule
    let collector: Task<String, Error>
    if engine == "dictation" {
        let t = DictationTranscriber(locale: locale, preset: .longDictation)
        module = t
        collector = Task { try await collect(t.results) }
    } else {
        let t = SpeechTranscriber(locale: locale, preset: .transcription)
        module = t
        collector = Task { try await collect(t.results) }
    }
    let analyzer = SpeechAnalyzer(modules: [module])
    if !vocab.isEmpty {
        let ctx = AnalysisContext()
        ctx.contextualStrings[.general] = vocab
        try await analyzer.setContext(ctx)
    }
    if let last = try await analyzer.analyzeSequence(from: file) {
        try await analyzer.finalizeAndFinish(through: last)
    } else {
        await analyzer.cancelAndFinishNow()
    }
    return try await collector.value
}

func ensureAssets(engine: String, locale: Locale) async throws -> Locale {
    let supported: Locale?
    let probe: any SpeechModule
    if engine == "dictation" {
        supported = await DictationTranscriber.supportedLocale(equivalentTo: locale)
    } else {
        supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
    }
    guard let loc = supported else { throw Fail(description: "locale \(locale.identifier) not supported") }
    probe = engine == "dictation"
        ? DictationTranscriber(locale: loc, preset: .longDictation)
        : SpeechTranscriber(locale: loc, preset: .transcription)
    if let req = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
        FileHandle.standardError.write("apple-stt: downloading on-device model for \(loc.identifier)...\n".data(using: .utf8)!)
        try await req.downloadAndInstall()
    }
    return loc
}

@main
struct AppleSTT {
    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        var engine = "speech"
        var vocab: [String] = []
        var locale = Locale(identifier: "en-US")
        var files: [URL] = []
        while !args.isEmpty {
            let a = args.removeFirst()
            switch a {
            case "--engine": engine = args.isEmpty ? engine : args.removeFirst()
            case "--vocab": vocab = (args.isEmpty ? "" : args.removeFirst())
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "--locale": locale = Locale(identifier: args.isEmpty ? "en-US" : args.removeFirst())
            default: files.append(URL(fileURLWithPath: a))
            }
        }
        guard ["speech", "dictation"].contains(engine), !files.isEmpty else {
            emit(["error": "usage: apple-stt --engine speech|dictation [--vocab a,b] file..."])
            exit(1)
        }
        do {
            let loc = try await ensureAssets(engine: engine, locale: locale)
            _ = try await transcribe(files[0], engine: engine, locale: loc, vocab: vocab)  // warm-up
            for f in files {
                let t0 = Date()
                let text = try await transcribe(f, engine: engine, locale: loc, vocab: vocab)
                emit(["file": f.path, "text": text, "seconds": Date().timeIntervalSince(t0)])
            }
        } catch {
            emit(["error": String(describing: error)])
            exit(1)
        }
    }
}
