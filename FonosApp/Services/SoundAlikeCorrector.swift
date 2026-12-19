import Foundation

/// Restores the spelling of the user's own names when speech recognition wrote
/// something that sounds the same ("Yosubi" for "yosubee", "Dysolar" for
/// "daisolar").
///
/// A name written as one word only ever replaces one word, so "yo subí" stays
/// as it is; "ventas-libres" replaces two. Names whose sound key is under five
/// letters ("mema", "awh") are skipped: too many ordinary words sound like them.
enum SoundAlikeCorrector {
    private static let minimumKeyLength = 5

    static func correct(_ text: String, names: [String]) -> String {
        let candidates = Dictionary(grouping: names.compactMap(Candidate.init), by: \.wordCount)
        let wordCounts = candidates.keys.sorted(by: >)
        guard !wordCounts.isEmpty else { return text }

        let words = wordRanges(in: text)
        var output = ""
        var copied = text.startIndex
        var index = 0
        while index < words.count {
            var match: Candidate?
            for wordCount in wordCounts {
                guard let spoken = spokenKey(text, words: words, at: index, wordCount: wordCount) else { continue }
                match = candidates[wordCount]?.first { $0.key == spoken }
                if match != nil { break }
            }
            guard let match else {
                index += 1
                continue
            }
            output += text[copied..<words[index].lowerBound]
            output += match.name
            copied = words[index + match.wordCount - 1].upperBound
            index += match.wordCount
        }
        return output + text[copied...]
    }

    /// Letters that sound alike become the same letter; accents, case and
    /// punctuation are dropped.
    static func soundKey(_ text: String) -> String {
        var key = text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        key.removeAll { !isWordCharacter($0) }
        for (rule, template) in soundRules {
            key = rule.stringByReplacingMatches(
                in: key, range: NSRange(key.startIndex..., in: key), withTemplate: template
            )
        }
        return key
    }

    /// The rules assume English-style spellings of the names.
    private static let soundRules: [(NSRegularExpression, String)] = [
        ("ph", "f"),
        ("ee|ea|ie|ey|ay|ai|ei|y", "i"),
        ("oo|ou", "u"),
        ("ck|qu|q|c(?![ei])", "k"),
        ("c", "s"),
        ("z", "s"),
        ("(.)\\1+", "$1"),
    ].map { pattern, template in
        (try! NSRegularExpression(pattern: pattern), template)
    }

    private struct Candidate {
        let name: String
        let key: String
        let wordCount: Int

        init?(name: String) {
            let key = SoundAlikeCorrector.soundKey(name)
            guard key.count >= SoundAlikeCorrector.minimumKeyLength else { return nil }
            self.name = name
            self.key = key
            wordCount = SoundAlikeCorrector.wordRanges(in: name).count
        }
    }

    /// The sound key of `wordCount` words from `index`, or nil when there are
    /// not that many or punctuation separates them.
    private static func spokenKey(
        _ text: String,
        words: [Range<String.Index>],
        at index: Int,
        wordCount: Int
    ) -> String? {
        guard index + wordCount <= words.count else { return nil }
        let window = words[index..<(index + wordCount)]
        for (left, right) in zip(window, window.dropFirst()) {
            let gap = text[left.upperBound..<right.lowerBound]
            guard gap.allSatisfy({ $0 == " " || $0 == "-" || $0 == "_" }) else { return nil }
        }
        return soundKey(String(text[words[index].lowerBound..<words[index + wordCount - 1].upperBound]))
    }

    private static func wordRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        for index in text.indices {
            if isWordCharacter(text[index]) {
                if start == nil { start = index }
            } else if let begin = start {
                ranges.append(begin..<index)
                start = nil
            }
        }
        if let begin = start { ranges.append(begin..<text.endIndex) }
        return ranges
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}
