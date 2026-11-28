import Foundation

enum Paths {
    static let support: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    static var socket: URL { support.appendingPathComponent("voice.sock") }
    static var python: URL { support.appendingPathComponent("tts/venv/bin/python") }
    static var worker: URL { support.appendingPathComponent("tts/worker.py") }
    static var sttPython: URL { support.appendingPathComponent("stt/venv/bin/python") }
    static var sttWorker: URL { support.appendingPathComponent("stt/worker.py") }
    static var voices: URL { support.appendingPathComponent("voices.json") }
}
