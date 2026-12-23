import Foundation

public nonisolated struct DictationTranscript: Codable, Equatable, Sendable {
    public struct Segment: Codable, Equatable, Sendable {
        /// Seconds from the start of the recording.
        public var start: Double
        public var end: Double
        public var text: String

        public init(start: Double, end: Double, text: String) {
            self.start = start
            self.end = end
            self.text = text
        }
    }

    public var text: String
    public var segments: [Segment]

    public init(_ text: String, segments: [Segment] = []) {
        self.text = text
        self.segments = segments
    }

    /// Groups timed words into sentences, so a long recording reads as lines.
    public static func sentences(from words: [Segment]) -> [Segment] {
        var sentences = [Segment]()
        var current: Segment?
        for word in words {
            let text = word.text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if let open = current {
                current = Segment(start: open.start, end: word.end, text: open.text + " " + text)
            } else {
                current = Segment(start: word.start, end: word.end, text: text)
            }
            if let last = text.last, ".?!".contains(last), let finished = current {
                sentences.append(finished)
                current = nil
            }
        }
        if let current { sentences.append(current) }
        return sentences
    }
}
