import Foundation

public nonisolated enum DictationWire {
    public static let sampleRate = 16_000
    public static let maximumSamples = sampleRate * 60 * 60
    public static let maximumMessageBytes = 1_000_000

    public enum Style: String, Codable, Sendable {
        /// Every word as spoken, fillers included.
        case verbatim
        /// The model drops fillers, repeats, and false starts itself.
        case clean
    }

    /// A request with no samples only loads the model; the helper answers `ready` and nothing else.
    public struct Request: Codable, Sendable {
        public let id: UUID
        public let model: DictationModel
        public let directory: URL
        public let sampleCount: Int
        public let style: Style
        /// Asks for sentence times too, which the live preview does without.
        public let timed: Bool

        public init(
            id: UUID, model: DictationModel, directory: URL, sampleCount: Int, style: Style, timed: Bool
        ) {
            self.id = id
            self.model = model
            self.directory = directory
            self.sampleCount = sampleCount
            self.style = style
            self.timed = timed
        }
    }

    public struct Response: Codable, Sendable {
        public enum Status: String, Codable, Sendable { case ready, result, failed }
        public let id: UUID
        public let status: Status
        public let transcript: DictationTranscript?

        public init(id: UUID, status: Status, transcript: DictationTranscript? = nil) {
            self.id = id
            self.status = status
            self.transcript = transcript
        }
    }
}
