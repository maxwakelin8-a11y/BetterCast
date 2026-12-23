import DictationCore
import Foundation

/// One dictation as History keeps it.
struct DictationRecord: Codable, Equatable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        case microphone, file
    }

    var id = UUID()
    var date = Date.now
    var duration = 0.0
    var source = Source.microphone
    var fileName: String?
    var profileID: UUID?
    var profileName = ""
    var applicationName: String?
    var bundleID: String?
    var voiceModel = ""
    var languageModel: String?
    /// What the speech model heard, before any rule or rewrite touched it.
    var transcript = ""
    var text = ""
    var segments: [DictationTranscript.Segment] = []
    var prompt: String?
    var transcriptionTime = 0.0
    var rewriteTime: Double?
    /// Why a rewrite was thrown away and the plain transcript used instead.
    var fallback: String?
    var hasAudio = false
    var drawings: [String] = []

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        date = try values.decode(Date.self, forKey: .date)
        duration = values.tolerant(.duration, 0)
        source = values.tolerant(.source, .microphone)
        fileName = values.tolerant(.fileName, nil)
        profileID = values.tolerant(.profileID, nil)
        profileName = values.tolerant(.profileName, "")
        applicationName = values.tolerant(.applicationName, nil)
        bundleID = values.tolerant(.bundleID, nil)
        voiceModel = values.tolerant(.voiceModel, "")
        languageModel = values.tolerant(.languageModel, nil)
        transcript = values.tolerant(.transcript, "")
        text = values.tolerant(.text, "")
        segments = values.tolerantList(.segments)
        prompt = values.tolerant(.prompt, nil)
        transcriptionTime = values.tolerant(.transcriptionTime, 0)
        rewriteTime = values.tolerant(.rewriteTime, nil)
        fallback = values.tolerant(.fallback, nil)
        hasAudio = values.tolerant(.hasAudio, false)
        drawings = values.tolerantList(.drawings)
    }

    var wordCount: Int { text.split(whereSeparator: \.isWhitespace).count }

    func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        return words.allSatisfy { word in
            [text, transcript, profileName, applicationName ?? "", fileName ?? ""]
                .contains { $0.localizedStandardContains(word) }
        }
    }
}

struct DictationStatistics: Codable, Equatable, Sendable {
    /// What a practised typist manages; the saving shown is against this.
    private static let typingWordsPerMinute = 40.0

    let dictations: Int
    let words: Int
    let wordsPerMinute: Int
    let minutesSaved: Int

    init(_ records: [DictationRecord]) {
        // A file's length is someone else's talking, so it says nothing about the person's own speed.
        let spoken = records.filter { $0.source == .microphone }
        dictations = spoken.count
        words = spoken.reduce(0) { $0 + $1.wordCount }
        let minutes = spoken.reduce(0) { $0 + $1.duration } / 60
        wordsPerMinute = minutes > 0 ? Int((Double(words) / minutes).rounded()) : 0
        minutesSaved = max(0, Int((Double(words) / Self.typingWordsPerMinute - minutes).rounded()))
    }
}

struct DictationDay: Identifiable, Equatable, Sendable {
    let day: Date
    let records: [DictationRecord]

    var id: Date { day }

    static func grouping(_ records: [DictationRecord], calendar: Calendar = .current) -> [DictationDay] {
        Dictionary(grouping: records) { calendar.startOfDay(for: $0.date) }
            .map { DictationDay(day: $0.key, records: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.day > $1.day }
    }
}
