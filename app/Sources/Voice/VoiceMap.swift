import Foundation

/// One voice per project, so you can tell projects apart by ear. A new project gets the voice
/// fewest projects have; the choice is saved, so a project keeps its voice.
/// Edit ~/Library/Application Support/Voice/voices.json to change one by hand.
final class VoiceMap {
    static let voices = ["af_heart", "bf_isabella", "bf_emma"]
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
