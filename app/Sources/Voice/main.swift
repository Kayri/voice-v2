import Cocoa

let args = CommandLine.arguments

// Claude Code hook: forward the event JSON on stdin to the running app, then exit.
// A non-zero exit shows as a hook error in Claude Code: if Voice is not running, you are told.
if args.count >= 2, args[1] == "--hook" {
    let payload = FileHandle.standardInput.readDataToEndOfFile()
    if SocketServer.send(payload, to: Paths.socket.path) { exit(0) }
    FileHandle.standardError.write("Voice is not running. Open ~/Applications/Voice.app\n".data(using: .utf8)!)
    exit(1)
}

// Test mode, no menu bar and no mic:  Voice --transcribe file.wav
if args.count >= 3, args[1] == "--transcribe" {
    let dictation = Dictation()
    Task {
        do {
            try await dictation.prepare()
            for path in args.dropFirst(2) {
                let t0 = Date()
                let text = try await dictation.transcribe(file: URL(fileURLWithPath: path))
                print(String(format: "%.2fs  %@", Date().timeIntervalSince(t0), text))
            }
            exit(0)
        } catch {
            FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
    dispatchMain()
}

// One instance only: two icons in the menu bar, and no way to tell which is which.
let me = ProcessInfo.processInfo.processIdentifier
if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.voice.app")
    .contains(where: { $0.processIdentifier != me }) {
    exit(0)
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
