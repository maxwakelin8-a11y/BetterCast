import DictationCore
import Foundation

/// Joins the pieces of one recording where a sentence had to be cut. The model ends each piece as if
/// the speaker had finished, which leaves a period and a capital in the middle of that sentence.
/// Follows Hex; see NOTICE.md.
enum DictationSeams {
    static func join(_ pieces: [DictationTranscript], terms: [String] = []) -> DictationTranscript {
        var joined = DictationTranscript("")
        for piece in pieces where !piece.text.isBlank {
            var next = piece
            next.text = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.text.isEmpty else {
                joined = next
                continue
            }
            (joined.text, next.text) = meet(joined.text, next.text, terms: terms)
            if let last = joined.segments.last, let first = next.segments.first {
                let (end, start) = meet(last.text, first.text, terms: terms)
                joined.segments[joined.segments.count - 1].text = end
                next.segments[0].text = start
            }
            joined.text += " " + next.text
            joined.segments += next.segments
        }
        return joined
    }

    /// A period that belongs to the word, so the sentence goes on after it.
    static func endsInAbbreviation(_ text: String) -> Bool {
        guard text.hasSuffix("."), let word = text.dropLast().split(separator: " ").last else { return false }
        let plain = word.lowercased()
        return plain.contains(".") || plain.count == 1 && plain != "i" || abbreviations.contains(plain)
    }

    static func meet(_ previous: String, _ next: String, terms: [String]) -> (String, String) {
        let previous = droppingFalsePeriod(previous, before: next)
        guard let first = next.first, first.isASCII, first.isUppercase, !endsSentence(previous),
            !keepsCapital(next, terms: terms)
        else { return (previous, next) }
        return (previous, first.lowercased() + next.dropFirst())
    }

    private static let closers = CharacterSet(charactersIn: "'\"”’)]}）】」』》—").union(.whitespaces)

    private static func droppingFalsePeriod(_ previous: String, before next: String) -> String {
        let text = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasSuffix("."), !text.hasSuffix("..") else { return previous }
        let sentence = text.dropLast()
        let last = sentence.reversed().prefix { $0.isLetter }.reversed()
        guard danglingWords.contains(String(last).lowercased()),
            !sentenceOpeners.contains(leadingWord(next).lowercased())
        else { return previous }
        return String(sentence).trimmingCharacters(in: .whitespaces)
    }

    private static func endsSentence(_ text: String) -> Bool {
        if text.last?.isNewline == true { return true }
        return text.trimmingCharacters(in: closers).last.map { ".?!。？！…:;：；".contains($0) } ?? true
    }

    private static func keepsCapital(_ text: String, terms: [String]) -> Bool {
        let word = leadingWord(text)
        if word == "I" || word.hasPrefix("I'") || word.filter(\.isUppercase).count > 1 { return true }
        let plain = word.lowercased()
        return properNouns.contains(plain)
            || terms.contains { term in
                term.lowercased().split { !$0.isLetter && !$0.isNumber }.first.map(String.init) == plain
            }
    }

    private static func leadingWord(_ text: String) -> String {
        String(text.prefix { $0.isLetter || $0 == "'" || $0 == "’" })
            .replacingOccurrences(of: "’", with: "'")
    }

    /// A sentence rarely ends on one of these, so a period after one came from the pause.
    private static let danglingWords: Set<String> = [
        "a", "about", "actually", "against", "almost", "although", "among", "an", "and", "any", "anyway",
        "are", "at", "automatically", "basically", "be", "because", "been", "being", "between", "but", "by",
        "can", "certainly", "cleanly", "clearly", "completely", "could", "definitely", "did", "directly",
        "do", "does", "during", "easily", "especially", "every", "exactly", "for", "from", "fully",
        "generally", "get", "got", "had", "has", "have", "her", "his", "however", "if", "in", "into", "is",
        "its", "keep", "let", "literally", "make", "may", "might", "mostly", "must", "my", "nearly", "need",
        "nor", "obviously", "of", "on", "onto", "or", "our", "particularly", "partly", "probably",
        "properly", "put", "quickly", "rarely", "really", "shall", "should", "simply", "since", "some",
        "store", "surely", "than", "the", "their", "though", "through", "to", "toward", "towards", "truly",
        "try", "unless", "until", "use", "usually", "want", "was", "were", "whether", "which", "while",
        "will", "with", "without", "would"
    ]

    private static let abbreviations: Set<String> = [
        "approx", "dr", "etc", "fig", "jr", "mr", "mrs", "ms", "prof", "sr", "st", "vs"
    ]

    /// A new sentence does start with these, even after a dangling word.
    private static let sentenceOpeners: Set<String> = [
        "actually", "again", "alright", "also", "and", "anyway", "but", "finally", "first", "he", "here",
        "hey", "hi", "how", "however", "i", "if", "in", "it", "just", "lastly", "let's", "maybe",
        "meanwhile", "next", "no", "now", "oh", "ok", "okay", "or", "otherwise", "so", "somehow", "still",
        "suddenly", "then", "there", "therefore", "these", "they", "this", "those", "thus", "today",
        "tomorrow", "wait", "we", "well", "what", "when", "where", "whether", "which", "why", "yeah", "yes",
        "yesterday", "yet", "you"
    ]

    /// Words that keep their capital in the middle of a sentence.
    private static let properNouns: Set<String> = [
        "amazon", "android", "anthropic", "apple", "april", "arabic", "august", "british", "chinese",
        "cloudflare", "css", "december", "dutch", "elixir", "english", "february", "figma", "french",
        "friday", "german", "github", "gitlab", "greek", "haskell", "hebrew", "hex", "hindi", "html",
        "india", "iphone", "italian", "italy", "january", "japanese", "java", "javascript", "july", "june",
        "korean", "kotlin", "latin", "linux", "london", "macos", "march", "may", "microsoft", "monday",
        "november", "october", "openai", "paris", "php", "polish", "portuguese", "python", "ruby",
        "russian", "rust", "saturday", "scala", "september", "slack", "spanish", "sql", "sunday", "swedish",
        "swift", "thai", "thursday", "tokyo", "tuesday", "turkish", "typescript", "vercel", "vietnamese",
        "vue", "wednesday"
    ]
}
