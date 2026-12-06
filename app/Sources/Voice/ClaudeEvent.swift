import Foundation

/// Turns a Claude Code hook payload into something to say, or a reason to stay silent.
///
/// What speaks, and only this:
///   Stop                         the final reply, in full (never the notes written between tools)
///   PreToolUse AskUserQuestion   the question and its options
///   Notification permission      the permission request, after it has waited ~6 s unanswered
///   StopFailure                  that the turn ended on an error, and which one
/// A scripted run (`claude -p`) never speaks: nobody is sitting in it.
struct ClaudeEvent {
    let event: String
    let project: String
    let text: String?          // nil = silent
    let reason: String         // why it speaks or not, for the log
    /// A scripted run (`claude -p`, the Agent SDK) rather than a session someone works in.
    let scripted: Bool

    init(json data: Data) {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        event = obj["hook_event_name"] as? String ?? "?"
        let start = ClaudeEvent.sessionStart(transcript: obj["transcript_path"] as? String)
        project = ClaudeEvent.projectName(cwd: start?.cwd ?? obj["cwd"] as? String)
        scripted = start?.entrypoint?.hasPrefix("sdk-") ?? false

        switch event {
        case "Stop":
            let reply = (obj["last_assistant_message"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if obj["stop_hook_active"] as? Bool == true {
                text = nil; reason = "stop hook re-entry"
            } else if reply.isEmpty {
                text = nil; reason = "empty reply"
            } else {
                text = reply; reason = "reply"
            }

        case "PreToolUse" where obj["tool_name"] as? String == "AskUserQuestion":
            let input = obj["tool_input"] as? [String: Any] ?? [:]
            let questions = input["questions"] as? [[String: Any]] ?? []
            let spoken = questions.map { q -> String in
                let question = q["question"] as? String ?? ""
                let labels = (q["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
                return labels.isEmpty ? question : "\(question) Options: \(labels.joined(separator: ", "))."
            }.joined(separator: " ")
            text = spoken.isEmpty ? nil : spoken
            reason = "question"

        case "Notification":
            let type = obj["notification_type"] as? String ?? ""
            if type == "permission_prompt" {
                text = (obj["message"] as? String).map { $0.isEmpty ? "Claude needs your permission." : $0 }
                    ?? "Claude needs your permission."
                reason = "permission"
            } else {
                text = nil; reason = "notification \(type)"
            }

        case "StopFailure":
            let error = (obj["error"] as? String ?? "unknown").replacingOccurrences(of: "_", with: " ")
            text = "The turn stopped on an error: \(error)."
            reason = "failure"

        default:
            text = nil; reason = "not spoken"
        }
    }

    /// The first transcript line that names a folder: the folder the session started in, and how
    /// it was started (`cli` for a terminal session, `sdk-cli` for `claude -p`). The hook's own
    /// `cwd` is wherever Claude is when the turn ends, which moves when Claude changes directory.
    static func sessionStart(transcript path: String?) -> (cwd: String, entrypoint: String?)? {
        guard let path, let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 256 * 1024) else { return nil }
        for line in head.split(separator: UInt8(ascii: "\n")) {
            if let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
               let cwd = obj["cwd"] as? String, !cwd.isEmpty {
                return (cwd, obj["entrypoint"] as? String)
            }
        }
        return nil
    }

    /// The git repository's folder name if there is one, else the folder itself. Subfolders
    /// of a project count as that project, so it keeps one voice wherever Claude runs in it.
    static func projectName(cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return "unknown" }
        var url = URL(fileURLWithPath: cwd).standardizedFileURL
        let start = url
        let fm = FileManager.default
        while url.path != "/" {
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.lastPathComponent }
            url.deleteLastPathComponent()
        }
        return start.lastPathComponent
    }
}
