import Foundation

/// Removes hesitation sounds (um, uh, erm, hmm) and tidies the punctuation they leave behind.
///
/// Deliberately narrow: only sounds that are never words. "Like", "you know", "so" stay, since
/// they can carry meaning, and nothing is reworded. Apple's SpeechTranscriber has no option
/// for this (its only text option is etiquette replacements), so it is done here.
enum Cleanup {
    private static let filler = try! NSRegularExpression(
        pattern: #"\s*,?\s*(?<!-)\b(?:u+m+|u+h+|e+r+m+|h+m+)\b(?!-),?"#, options: [.caseInsensitive])
    private static let tidy: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: #"\s+([,.!?;:])"#), "$1"),     // "word ." -> "word."
        (try! NSRegularExpression(pattern: #",([.!?])"#), "$1"),          // ",." -> "."
        (try! NSRegularExpression(pattern: #"^[\s,]+"#), ""),             // leading ", "
        (try! NSRegularExpression(pattern: #"\s{2,}"#), " "),
    ]

    /// `startsSentence` is false for a fragment that continues earlier text (the live tail),
    /// so its first word is not capitalised. A leading space is kept for the same reason.
    static func fillers(_ text: String, startsSentence: Bool = true) -> String {
        var out = replace(filler, in: text, with: " ")
        for (regex, template) in tidy { out = replace(regex, in: out, with: template) }
        out = capitalizeSentenceStarts(out, atStart: startsSentence)
        if !startsSentence, text.first?.isWhitespace == true, !out.isEmpty { out = " " + out }
        return out
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                       withTemplate: template)
    }

    /// "Um, so I think" became "so I think": restore the capital Apple had put on the filler.
    private static func capitalizeSentenceStarts(_ text: String, atStart start: Bool) -> String {
        var chars = Array(text)
        var atStart = start
        for i in chars.indices {
            if atStart, chars[i].isLetter {
                chars[i] = Character(chars[i].uppercased())
                atStart = false
            } else if ".!?".contains(chars[i]), i + 1 < chars.count, chars[i + 1] == " " {
                atStart = true
            } else if !chars[i].isWhitespace {
                atStart = false
            }
        }
        return String(chars)
    }
}
