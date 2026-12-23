import Foundation

/// Decides whether a rewrite can be trusted. A small model sometimes answers instead of tidying.
struct DictationRewriteGuard: Sendable {
    enum Verdict: Equatable, Sendable {
        case accepted(String)
        case rejected(Reason)
    }

    enum Reason: String, Codable, Sendable {
        case empty, refused, invented, lost, numbers
    }

    /// The most of the result that may be words nobody said; nil trusts the model to write.
    private let maximumNew: Double?
    private let minimumKept: Double
    private let keepsWording: Bool

    init(profile: DictationProfile, edits: Bool) {
        keepsWording = profile.keepsWording && profile.polish != .heavy && profile.tone != .formal
        switch profile.preset {
        case _ where edits: (maximumNew, minimumKept) = (nil, 0)
        case .voiceToText: (maximumNew, minimumKept) = (0.1, 0.8)
        case .message:
            let loose = profile.polish == .heavy || profile.tone == .formal
            (maximumNew, minimumKept) = loose ? (0.45, 0.4) : (0.25, 0.55)
        case .mail: (maximumNew, minimumKept) = (0.45, 0.45)
        case .note: (maximumNew, minimumKept) = (0.45, 0.4)
        case .assistant: (maximumNew, minimumKept) = (0.35, 0.5)
        case .custom: (maximumNew, minimumKept) = (nil, 0)
        }
    }

    func check(_ rewrite: String, against transcript: String) -> Verdict {
        let text = Self.unwrapped(rewrite, transcript: transcript)
        guard !text.isBlank else { return .rejected(.empty) }
        if Self.refuses(text), !Self.refuses(transcript) { return .rejected(.refused) }
        guard let maximumNew else { return .accepted(text) }
        let said = Self.words(transcript)
        let written = Self.words(text)
        if Self.changesNumbers(said: said, written: written) { return .rejected(.numbers) }
        if keepsWording, Self.opensWithNewWords(said: said, written: written) { return .rejected(.invented) }
        let saidContent = said.filter(Self.carriesMeaning)
        let writtenContent = written.filter(Self.carriesMeaning)
        guard !saidContent.isEmpty else { return .accepted(text) }
        let new = writtenContent.filter { word in !saidContent.contains { Self.same($0, word) } }
        // Two new words are normal in a short text: a misheard name, a number written as digits.
        if new.count > 2, Double(new.count) > maximumNew * Double(max(writtenContent.count, 1)) {
            return .rejected(.invented)
        }
        let kept = saidContent.filter { word in writtenContent.contains { Self.same(word, $0) } }
        let needed = Self.correctsItself(transcript) ? minimumKept * 0.6 : minimumKept
        if saidContent.count > 3, Double(kept.count) < needed * Double(saidContent.count) {
            return .rejected(.lost)
        }
        return .accepted(text)
    }

    static func unwrapped(_ rewrite: String, transcript: String) -> String {
        var text = rewrite.trimmingCharacters(in: .whitespacesAndNewlines)
        for tag in ["dictation", "selected"] {
            text = text.replacingOccurrences(of: "<\(tag)>", with: "")
                .replacingOccurrences(of: "</\(tag)>", with: "")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), text.hasSuffix("```"), text.count > 6, !transcript.contains("```") {
            var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count > 2 {
                lines.removeFirst()
                lines.removeLast()
                text = lines.joined(separator: "\n")
            }
        }
        let start = text.prefix { $0 != "\n" }.lowercased()
        let introduces = ["here is", "here's", "here are", "tidied", "sure", "certainly"]
            .contains { start.hasPrefix($0) }
        if introduces, start.hasSuffix(":"), !transcript.lowercased().hasPrefix(start.prefix(6)) {
            text = String(text.dropFirst(start.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let inner = text.dropFirst().dropLast()
        for (open, close) in [("\"", "\""), ("“", "”")]
        where text.count > 2 && text.hasPrefix(open) && text.hasSuffix(close)
            && !inner.contains(open) && !inner.contains(close) && !transcript.contains(open)
        {
            text = String(inner)
        }
        return text
    }

    private static let refusals = [
        "i'm sorry, but i", "i’m sorry, but i", "i am sorry, but i", "sorry, but i can", "as an ai",
        "i can't assist", "i cannot assist", "i can’t assist", "i can't help with", "i cannot help with",
        "i cannot fulfill", "i can't fulfill", "as a language model"
    ]

    private static func refuses(_ text: String) -> Bool {
        let start = text.prefix(160).lowercased()
        return refusals.contains { start.contains($0) }
    }

    private static func correctsItself(_ transcript: String) -> Bool {
        let text = transcript.lowercased()
        return [
            "no wait", "wait no", "scratch that", "actually", "no sorry", "sorry", "i mean", "rather",
            "never mind"
        ]
        .contains { text.contains($0) }
    }

    private static let numerals: Set<String> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty",
        "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million", "half",
        "quarter", "first", "second", "third", "dozen", "couple", "noon", "midnight"
    ]

    /// Digits that were never said, when nothing said could have become them.
    private static func changesNumbers(said: [String], written: [String]) -> Bool {
        guard !said.contains(where: numerals.contains) else { return false }
        let heard = said.flatMap { $0.split(whereSeparator: { !$0.isNumber }) }.joined(separator: " ")
        let digits = Set(written.flatMap { $0.split(whereSeparator: { !$0.isNumber }) }.map(String.init))
        return digits.contains { !heard.contains($0) }
    }

    /// A model playing a part it was only asked to write down puts its own words first.
    private static func opensWithNewWords(said: [String], written: [String]) -> Bool {
        let opening = written.prefix(2)
        return opening.count == 2
            && opening.allSatisfy { word in
                !word.contains(where: \.isNumber) && !said.contains { same($0, word) }
            }
    }

    private static let empty: Set<String> = [
        "a", "an", "the", "and", "or", "but", "so", "to", "of", "in", "on", "at", "for", "with", "by", "is",
        "are", "was", "were", "be", "been", "it", "its", "it's", "i", "i'm", "you", "we", "he", "she", "they",
        "that", "this", "um", "uh", "er", "like", "just", "really", "okay", "ok", "well", "yeah", "basically",
        "actually", "wait", "no", "sorry", "scratch", "mean", "know", "sort", "kind", "do", "does", "have",
        "has", "will", "would", "can", "could", "please", "as", "if", "then", "also", "bullet", "point",
        "new",
        "line", "paragraph", "quote"
    ]

    private static func carriesMeaning(_ word: String) -> Bool {
        !empty.contains(word) && !numerals.contains(word) && !word.allSatisfy(\.isNumber)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }

    /// The same word through a change of ending, a joined compound or a small spelling fix.
    private static func same(_ left: String, _ right: String) -> Bool {
        if left == right { return true }
        let (short, long) = left.count < right.count ? (left, right) : (right, left)
        if short.count >= 4, long.contains(short) { return true }
        guard short.count >= 4 else { return false }
        let shared = zip(left, right).prefix { $0 == $1 }.count
        if shared >= 4, shared * 3 >= long.count * 2 { return true }
        return DictationVocabulary.edits(Array(left), Array(right), limit: short.count >= 6 ? 2 : 1) != nil
    }
}
