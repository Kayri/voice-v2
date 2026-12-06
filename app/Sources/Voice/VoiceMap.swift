import Foundation

/// One voice per project, so you can tell projects apart by ear. The choice is saved, so a
/// project keeps its voice. A new project gets the voice fewest recent projects use, so sessions
/// open side by side sound different. A project set to `silent` never speaks.
/// Edit ~/Library/Application Support/Voice/voices.json to change one by hand.
final class VoiceMap {
    static let voices = ["af_heart", "bf_isabella", "bf_emma"]
    static let silent = "silent"

    /// A project is recent for this long after it was last heard from: the Voices list shows it,
    /// and its voice counts as taken. About 94% of gaps between two replies of one project are
    /// shorter, so a working session stays listed and a closed one leaves.
    static let window: TimeInterval = 30 * 60

    static func label(_ voice: String) -> String {
        switch voice {
        case "af_heart": "Voice 1 (Heart, American)"
        case "bf_isabella": "Voice 2 (Isabella, British)"
        case "bf_emma": "Voice 3 (Emma, British)"
        case silent: "Silent"
        default: voice
        }
    }

    private var map: [String: String]
    /// When each project was last heard from. Kept in memory only: after a relaunch the list
    /// fills again as projects are heard.
    private var lastHeard: [String: Date] = [:]

    init() {
        let data = try? Data(contentsOf: Paths.voices)
        map = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String]) ?? [:]
    }

    /// Projects heard from within the window, alphabetically, with their voice.
    var recent: [(project: String, voice: String)] {
        recentMap.sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .map { ($0.key, $0.value) }
    }

    /// Notes that a project was just heard from, and returns its voice.
    func heard(_ project: String) -> String {
        let voice = map[project] ?? assign(project)
        lastHeard[project] = Date()
        return voice
    }

    func set(_ voice: String, for project: String) {
        map[project] = voice
        save()
    }

    private var recentMap: [String: String] {
        let since = Date().addingTimeInterval(-Self.window)
        return map.filter { (lastHeard[$0.key] ?? .distantPast) >= since }
    }

    /// The voice fewest recent projects use; among those, the one fewest saved projects have.
    private func assign(_ project: String) -> String {
        let recent = Dictionary(grouping: recentMap.values, by: { $0 }).mapValues(\.count)
        let all = Dictionary(grouping: map.values, by: { $0 }).mapValues(\.count)
        let pick = Self.voices.min {
            (recent[$0, default: 0], all[$0, default: 0]) < (recent[$1, default: 0], all[$1, default: 0])
        } ?? Self.voices[0]
        map[project] = pick
        save()
        return pick
    }

    private func save() {
        if let data = try? JSONSerialization.data(withJSONObject: map, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Paths.voices)
        }
    }
}
