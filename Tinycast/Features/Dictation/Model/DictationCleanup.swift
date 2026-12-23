import Foundation

/// The tidying rules need no model, so they are instant and never invent a word.
enum DictationCleanup {
    static func clean(_ text: String, options: DictationOptions) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if options.removesFillers { result = removingFillers(result) }
        if options.removesRepeats { result = removingRepeats(result) }
        if options.spokenFormatting { result = applyingSpokenFormatting(result) }
        return result
    }

    // MARK: Fillers

    private static let filler = #"(?:[Uu]m+|[Uu]h+m?|[Ee]rm+|[Ee]r|[Hh]mm+|[Mm]mm+)(?![\p{L}\p{N}'’-])"#
    private static let fillers = expression(
        #"(,?[ \t]*)(?<![\p{L}\p{N}'’-])((?:"# + filler + #"(?:[ \t]*(?:,|…|\.\.\.))?[ \t]*)+)"#)

    static func removingFillers(_ text: String) -> String {
        replace(fillers, in: text) { match, text, range in
            let before = text[..<range.lowerBound].last { !" \t".contains($0) }
            var end = range.upperBound
            let starts = before.map { ".!?\n".contains($0) } ?? true
            if starts {
                while end < text.endIndex, ".!?, ".contains(text[end]) { end = text.index(after: end) }
                let capital = match[2].first?.isUppercase == true
                let gap = before == nil || before == "\n" || end == text.endIndex ? "" : " "
                guard capital, end < text.endIndex else { return (gap, end) }
                return (gap + text[end].uppercased(), text.index(after: end))
            }
            if let before, "([{“‘".contains(before) { return ("", end) }
            guard end < text.endIndex, !".,;:!?)]}”’…\n".contains(text[end]) else { return ("", end) }
            return (match[1].hasPrefix(",") ? ", " : " ", end)
        }
    }

    // MARK: Stutters

    /// Words nobody doubles on purpose, unlike "had had", "that that", "very very" or "no no".
    private static let stutterable: Set<String> = [
        "a", "an", "the", "and", "but", "or", "of", "to", "with", "for", "from", "in", "on", "at", "by",
        "i", "i'm", "i'll", "i've", "i'd", "we", "we're", "we'll", "they", "they're", "he", "she", "you",
        "you're", "it", "it's", "its", "my", "your", "our", "their", "this", "is", "are", "was", "were",
        "if", "so", "can", "could", "would", "should", "will", "because", "when", "what", "how", "then"
    ]

    private static let word = expression(#"[\p{L}\p{N}]+(?:['’-][\p{L}\p{N}]+)*"#)
    private static let stutterGap = expression(#"^(?:[ \t]+|[ \t]*(?:,|…|\.\.\.|-|—)[ \t]+)$"#)

    static func removingRepeats(_ text: String) -> String {
        let words = word.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
        let plain = words.map {
            text[$0].lowercased().replacingOccurrences(of: "’", with: "'")
        }
        var output = ""
        var copied = text.startIndex
        var index = 0
        while index < words.count {
            let length = (1...4).reversed().first { repeats(plain, words, at: index, length: $0, in: text) }
            guard let length else {
                index += 1
                continue
            }
            var next = index + length
            while repeats(plain, words, at: next - length, length: length, in: text) { next += length }
            output += text[copied..<words[index + length - 1].upperBound]
            copied = words[next - 1].upperBound
            index = next
        }
        return output + text[copied...]
    }

    private static func repeats(
        _ plain: [String], _ words: [Range<String.Index>], at index: Int, length: Int, in text: String
    ) -> Bool {
        guard index + length * 2 <= words.count else { return false }
        let first = plain[index..<index + length]
        guard first.elementsEqual(plain[index + length..<index + length * 2]) else { return false }
        if length == 1 {
            guard let word = first.first, stutterable.contains(word) else { return false }
        } else if length == 2, first.contains("and") {
            // "again and again and again" is emphasis.
            return false
        }
        // A number said twice may well be meant: "555 555".
        guard !first.contains(where: { $0.contains(where: \.isNumber) }) else { return false }
        return (index + 1..<index + length * 2).allSatisfy { position in
            let gap = String(text[words[position - 1].upperBound..<words[position].lowerBound])
            guard position == index + length else { return !gap.contains(where: { ".!?\n".contains($0) }) }
            return stutterGap.firstMatch(in: gap, range: NSRange(gap.startIndex..., in: gap)) != nil
        }
    }

    // MARK: Spoken formatting

    private static let article =
        #"(?<!\b(?:a|an|the|this|that|each|every|another|one|per|first|last|next|my|our|your|whole)[ -])"#
    private static let breaks = expression(
        article
            + #"[ \t]*,?[ \t]*\b(new[ -]?paragraph|new[ -]?line|bullet[ -]?point)\b"#
            + #"(?! (?:of|for|between|that)\b)[ \t]*[,.:;]*[ \t]*"#,
        .caseInsensitive)
    private static let quotation = expression(
        #"\b(?:open )?quote\b[ ,:]*(.+?)[ ,]*\b(?:end quote|end of quote|close quote|unquote)\b"#,
        [.caseInsensitive, .dotMatchesLineSeparators])

    private struct Symbol: Sendable {
        let expression: NSRegularExpression
        let template: String

        /// `left` and `right` say which neighbours the symbol closes up against.
        init(_ spoken: String, _ symbol: String, left: Bool = false, right: Bool = false) {
            let pattern =
                (left ? #"[ \t]*"# : "") + #"\b(?:"# + spoken + #")\b"# + (right ? #"[ \t]*"# : "")
            expression = DictationCleanup.expression(pattern, .caseInsensitive)
            template = NSRegularExpression.escapedTemplate(for: symbol)
        }
    }

    private static let symbols = [
        Symbol("at sign", "@", left: true, right: true),
        Symbol("hash sign|hashtag", "#", right: true),
        Symbol("ampersand", "&"), Symbol("asterisk", "*"),
        Symbol("dollar sign", "$", right: true), Symbol("percent sign", "%", left: true),
        Symbol("equals sign", "="), Symbol("plus sign", "+"),
        Symbol("underscore", "_", left: true, right: true),
        Symbol("forward slash", "/", left: true, right: true),
        Symbol("back ?slash", "\\", left: true, right: true),
        Symbol("open (?:parenthesis|paren|bracket)", "(", right: true),
        Symbol("close (?:parenthesis|paren|bracket)", ")", left: true),
        Symbol("em dash", "—", left: true, right: true)
    ]

    static func applyingSpokenFormatting(_ text: String) -> String {
        var result = replace(quotation, in: text) { match, _, range in
            (#"""# + match[1] + #"""#, range.upperBound)
        }
        result = replace(breaks, in: result) { match, text, range in
            let command = match[1].lowercased()
            let atStart = text[..<range.lowerBound].allSatisfy(\.isWhitespace)
            let mark =
                command.hasPrefix("bullet")
                ? (atStart ? "- " : "\n- ")
                : atStart ? "" : command.contains("line") ? "\n" : "\n\n"
            guard range.upperBound < text.endIndex else {
                return (command.hasPrefix("bullet") ? match[0] : mark, range.upperBound)
            }
            return (
                mark + text[range.upperBound].uppercased(), text.index(after: range.upperBound)
            )
        }
        for symbol in symbols {
            result = symbol.expression.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result), withTemplate: symbol.template)
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// A one-line text to a friend doesn't end in a full stop.
    static func casualEnding(_ text: String) -> String {
        guard text.hasSuffix("."), !text.hasSuffix(".."), !text.contains("\n"),
            !text.dropLast().contains(where: { ".!?".contains($0) })
        else { return text }
        return String(text.dropLast())
    }

    // MARK: Matching

    private static func expression(
        _ pattern: String, _ options: NSRegularExpression.Options = []
    ) -> NSRegularExpression {
        // The patterns are literals above, covered by tests, so none can fail to compile.
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    /// `body` returns the replacement and where copying resumes, so it may take in what follows.
    private static func replace(
        _ expression: NSRegularExpression, in text: String,
        with body: ([String], String, Range<String.Index>) -> (String, String.Index)
    ) -> String {
        var output = ""
        var copied = text.startIndex
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), range.lowerBound >= copied else { continue }
            let groups = (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
            let (replacement, end) = body(groups, text, range)
            output += text[copied..<range.lowerBound] + replacement
            copied = end
        }
        return output + text[copied...]
    }
}
