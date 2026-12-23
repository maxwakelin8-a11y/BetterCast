import Foundation

struct DictationVocabularyEntry: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// What is said; empty when the entry is only a word to recognise.
    var spoken = ""
    var written = ""

    init(id: UUID = UUID(), spoken: String = "", written: String) {
        self.id = id
        self.spoken = spoken
        self.written = written
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.tolerant(.id, UUID())
        spoken = values.tolerant(.spoken, "")
        written = try values.decode(String.self, forKey: .written)
    }

    var isReplacement: Bool { !spoken.isBlank }
}

/// Corrects a transcript afterwards, since the speech model takes no word list.
struct DictationVocabulary: Sendable {
    private struct Term: Sendable {
        let text: String
        let letters: [Character]
        let sound: String
        let isName: Bool
        let isCompound: Bool
    }

    private let replacements: [DictationVocabularyEntry]
    private let terms: [Term]
    private let known: Set<String>

    init(_ entries: [DictationVocabularyEntry]) {
        // Longest first, so "new york city" wins over "new york".
        replacements = entries.filter { $0.isReplacement }
            .sorted { $0.spoken.count > $1.spoken.count }
        let words = entries.filter { !$0.isReplacement && !$0.written.isBlank }
            .map { $0.written.trimmingCharacters(in: .whitespacesAndNewlines) }
        known = Set(words.map { String(Self.letters($0)) })
        terms = words.map { word in
            let letters = Self.letters(word)
            let tail = word.dropFirst()
            return Term(
                text: word, letters: letters, sound: Self.sound(letters),
                isName: word.allSatisfy(\.isLetter) && word.first?.isUppercase == true
                    && tail.contains(where: \.isLowercase) && letters.count >= 3,
                isCompound: word.contains(where: \.isWhitespace)
                    || tail.contains(where: \.isUppercase) || letters.count >= 6)
        }
    }

    func apply(to text: String) -> String {
        var result = text
        for entry in replacements { result = Self.replace(entry, in: result) }
        return terms.isEmpty ? result : correct(result)
    }

    private static func replace(_ entry: DictationVocabularyEntry, in text: String) -> String {
        let words = entry.spoken.split(whereSeparator: \.isWhitespace)
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
        let pattern = "(?<![\\p{L}\\p{N}])" + words.joined(separator: "[\\s-]+") + "(?![\\p{L}\\p{N}])"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        else { return text }
        return expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text),
            withTemplate: NSRegularExpression.escapedTemplate(for: entry.written))
    }

    private struct Word {
        let range: Range<String.Index>
        let stem: String
        let letters: [Character]
    }

    private func correct(_ text: String) -> String {
        let words = Self.words(in: text)
        var output = ""
        var copied = text.startIndex
        var index = 0
        while index < words.count {
            guard let (term, span) = match(words, at: index, in: text) else {
                index += 1
                continue
            }
            let last = words[index + span - 1]
            output += text[copied..<words[index].range.lowerBound] + term.text
            copied = text.index(last.range.lowerBound, offsetBy: last.stem.count)
            index += span
        }
        return output + text[copied...]
    }

    private func match(_ words: [Word], at index: Int, in text: String) -> (Term, Int)? {
        for span in stride(from: min(3, words.count - index), through: 1, by: -1) {
            let group = words[index..<index + span]
            guard Self.isJoined(group, in: text) else { continue }
            let heard = group.flatMap(\.letters)
            if span > 1, group.contains(where: { known.contains(String($0.letters)) }) { continue }
            if let term = best(heard, word: span == 1 ? group.first : nil) { return (term, span) }
        }
        return nil
    }

    private func best(_ heard: [Character], word: Word?) -> Term? {
        guard heard.count >= 2 else { return nil }
        if let exact = terms.first(where: { $0.letters == heard }) { return exact }
        guard !known.contains(String(heard)), heard.count >= 3 else { return nil }
        let sound = Self.sound(heard)
        var winner: (term: Term, edits: Int)?
        var tied = false
        for term in terms {
            let allowed: Int
            if let word {
                // A lone word must already read as a name before a name may replace it.
                guard term.isName, word.stem.first?.isUppercase == true, term.sound == sound else { continue }
                allowed = sound.count >= 4 ? 4 : 2
            } else {
                guard term.isCompound, term.letters.count >= 6 else { continue }
                // A short compound with a consonant astray is likelier to be other words: "stands up".
                allowed =
                    term.sound == sound ? 2 + term.letters.count / 6 : term.letters.count >= 9 ? 1 : 0
            }
            guard let edits = Self.edits(heard, term.letters, limit: allowed) else { continue }
            if let current = winner, edits >= current.edits {
                tied = tied || edits == current.edits
            } else {
                winner = (term, edits)
                tied = false
            }
        }
        return tied ? nil : winner?.term
    }

    private static func isJoined(_ group: ArraySlice<Word>, in text: String) -> Bool {
        zip(group, group.dropFirst()).allSatisfy {
            [" ", "-"].contains(text[$0.range.upperBound..<$1.range.lowerBound])
        }
    }

    /// Addresses, paths and mixed tokens stay as heard: a "correction" inside one only breaks it.
    private static func words(in text: String) -> [Word] {
        var result: [Word] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index].isLetter || text[index].isNumber else {
                index = text.index(after: index)
                continue
            }
            let end =
                text[index...].firstIndex { !$0.isLetter && !$0.isNumber && !"'’".contains($0) }
                ?? text.endIndex
            let before = index > text.startIndex ? text[text.index(before: index)] : " "
            let after = end < text.endIndex ? text[end] : " "
            let next = end < text.endIndex ? text.index(after: end) : end
            let continues = ".@/_:".contains(after) && next < text.endIndex && !text[next].isWhitespace
            if !"@/._#\\".contains(before), !continues {
                var stem = String(text[index..<end])
                for ending in ["'s", "’s"] where stem.count > 3 && stem.lowercased().hasSuffix(ending) {
                    stem.removeLast(2)
                }
                result.append(Word(range: index..<end, stem: stem, letters: letters(stem)))
            }
            index = end
        }
        return result
    }

    static func letters(_ text: String) -> [Character] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
            .filter { $0.isLetter || $0.isNumber }.map { $0 }
    }

    /// The consonants a listener hears, so "Jon" meets "John" and "Kathryn" meets "Catherine".
    static func sound(_ letters: [Character]) -> String {
        var text = String(letters)
        for (from, to) in [
            ("ph", "f"), ("ght", "t"), ("ck", "k"), ("sch", "sk"), ("ch", "c"), ("sh", "s"), ("th", "t"),
            ("wh", "w"), ("qu", "kw"), ("x", "ks")
        ] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        for (from, to) in [("kn", "n"), ("gn", "n"), ("wr", "r"), ("ps", "s")] where text.hasPrefix(from) {
            text = to + text.dropFirst(2)
        }
        var result = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            let heard: Character
            switch character {
            case "a", "e", "i", "o", "u", "y", "h", "w": continue
            case "c", "q": heard = character == "c" && "eiy".contains(next) ? "s" : "k"
            case "z": heard = "s"
            default: heard = character
            }
            if result.last != heard { result.append(heard) }
        }
        return result
    }

    static func edits(_ left: [Character], _ right: [Character], limit: Int) -> Int? {
        guard abs(left.count - right.count) <= limit else { return nil }
        var row = Array(0...right.count)
        for (i, a) in left.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, b) in right.enumerated() {
                let above = row[j + 1]
                row[j + 1] = a == b ? diagonal : min(diagonal, above, row[j]) + 1
                diagonal = above
            }
        }
        return row[right.count] <= limit ? row[right.count] : nil
    }
}

extension DictationVocabulary {
    /// One entry per line: a word, or what is said and what to write.
    static func entries(csv: String) -> [DictationVocabularyEntry] {
        rows(csv).compactMap { row in
            let cells = row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let first = cells.first, !first.isEmpty else { return nil }
            guard cells.count > 1, !cells[1].isEmpty else {
                return DictationVocabularyEntry(written: first)
            }
            return DictationVocabularyEntry(spoken: first, written: cells[1])
        }
    }

    static func csv(_ entries: [DictationVocabularyEntry]) -> String {
        let quote = { (cell: String) in
            cell.contains { ",\"\n\r".contains($0) }
                ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
        }
        return entries.map {
            $0.isReplacement ? quote($0.spoken) + "," + quote($0.written) : quote($0.written)
        }
        .joined(separator: "\n") + "\n"
    }

    /// New entries only: the same thing said twice would make one of them dead.
    static func merging(
        _ new: [DictationVocabularyEntry], into old: [DictationVocabularyEntry]
    ) -> [DictationVocabularyEntry] {
        let key = { (entry: DictationVocabularyEntry) in
            (entry.isReplacement ? "s:" + entry.spoken : "w:" + entry.written).lowercased()
        }
        var seen = Set(old.map(key))
        return old + new.filter { seen.insert(key($0)).inserted }
    }

    private static func rows(_ csv: String) -> [[String]] {
        var rows: [[String]] = [[""]]
        var quoted = false
        var characters = Array(csv.replacingOccurrences(of: "\r\n", with: "\n"))[...]
        while let character = characters.popFirst() {
            let cell = rows[rows.count - 1].count - 1
            switch character {
            case "\"" where quoted && characters.first == "\"":
                characters.removeFirst()
                rows[rows.count - 1][cell].append("\"")
            case "\"": quoted.toggle()
            case "," where !quoted: rows[rows.count - 1].append("")
            case "\n" where !quoted, "\r" where !quoted: rows.append([""])
            default: rows[rows.count - 1][cell].append(character)
            }
        }
        return rows
    }
}
