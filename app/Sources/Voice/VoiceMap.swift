import Foundation

/// One voice per project, so you can tell projects apart by ear. A new project gets the voice
/// fewest projects have; the choice is saved, so a project keeps its voice. A project set to
/// `silent` never speaks.
/// Edit ~/Library/Application Support/Voice/voices.json to change one by hand.
final class VoiceMap {
    static let voices = ["af_heart", "bf_isabella", "bf_emma"]
    static let silent = "silent"

    static func label(_ voice: String) -> String {
        switch voice {
        case "af_heart": "Voice 1 (Heart, American)"
        case "bf_isabella": "Voice 2 (Isabella, British)"
        case "bf_emma": "Voice 3 (Emma, British)"
        case silent: "Silent"
        default: voice
        }
    }

    /// Projects that have spoken, alphabetically, with their voice.
    var assignments: [(project: String, voice: String)] {
        map.sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .map { ($0.key, $0.value) }
    }

    func set(_ voice: String, for project: String) {
        map[project] = voice
        save()
    }
    private var map: [String: String]

    init() {
        let data = try? Data(contentsOf: Paths.voices)
        map = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String]) ?? [:]
    }

    func voice(for project: String) -> String {
        if let v = map[project] { return v }
        let used = Dictionary(grouping: map.values, by: { $0 }).mapValues(\.count)
        let pick = Self.voices.min { used[$0, default: 0] < used[$1, default: 0] } ?? Self.voices[0]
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
