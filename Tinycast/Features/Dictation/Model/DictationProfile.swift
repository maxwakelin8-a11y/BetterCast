import DictationCore
import Foundation

/// How a dictation becomes text. Shown to people as a "mode".
struct DictationProfile: Codable, Equatable, Identifiable, Sendable {
    enum Preset: String, CaseIterable, Codable, Identifiable, Sendable {
        case message, voiceToText, mail, note, assistant, custom

        var id: Self { self }
    }

    enum Tone: String, CaseIterable, Codable, Identifiable, Sendable {
        case casual, balanced, formal

        var id: Self { self }
    }

    enum Polish: String, CaseIterable, Codable, Identifiable, Sendable {
        case light, standard, heavy

        var id: Self { self }
    }

    enum Paste: String, CaseIterable, Codable, Identifiable, Sendable {
        case inherit, on, off

        var id: Self { self }
    }

    struct Example: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var input = ""
        var output = ""

        var isComplete: Bool { !input.isBlank && !output.isBlank }
    }

    var id = UUID()
    var name = ""
    var symbol = "text.bubble"
    var preset = Preset.message
    var tone = Tone.balanced
    var polish = Polish.standard
    var instructions = ""
    var examples: [Example] = []
    var usesApplication = false
    var usesSelection = false
    var usesClipboard = false
    /// Nil follows the voice model chosen for all of dictation.
    var voiceModel: DictationModel?
    /// Nil is the model built into macOS.
    var languageModel: AIModelSelection?
    var showsLiveText = true
    var applications: [String] = []
    var categories: [DictationAppCategory] = []
    var sites: [String] = []
    /// Nil follows the general setting.
    var backgroundAudio: DictationBackgroundAudio?
    /// Nil lets the tone decide.
    var capitalizesInsert: Bool?
    var paste = Paste.inherit

    init(name: String, preset: Preset) {
        self.name = name
        self.preset = preset
        symbol = preset.symbol
        if preset == .assistant {
            usesApplication = true
            usesSelection = true
            usesClipboard = true
        }
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = values.tolerant(.name, "")
        preset = values.tolerant(.preset, .message)
        symbol = values.tolerant(.symbol, preset.symbol)
        tone = values.tolerant(.tone, .balanced)
        polish = values.tolerant(.polish, .standard)
        instructions = values.tolerant(.instructions, "")
        examples = values.tolerantList(.examples)
        usesApplication = values.tolerant(.usesApplication, false)
        usesSelection = values.tolerant(.usesSelection, false)
        usesClipboard = values.tolerant(.usesClipboard, false)
        voiceModel = values.tolerant(.voiceModel, nil)
        languageModel = values.tolerant(.languageModel, nil)
        showsLiveText = values.tolerant(.showsLiveText, true)
        applications = values.tolerantList(.applications)
        categories = values.tolerantList(.categories)
        sites = values.tolerantList(.sites)
        backgroundAudio = values.tolerant(.backgroundAudio, nil)
        capitalizesInsert = values.tolerant(.capitalizesInsert, nil)
        paste = values.tolerant(.paste, .inherit)
    }

    /// Light polish is all rules, so it stays instant and can never change a word.
    /// Its text comes out sentence for sentence, however tidied, rather than written anew.
    var keepsWording: Bool {
        switch preset {
        case .voiceToText, .message, .assistant: true
        case .mail, .note, .custom: false
        }
    }

    var rewrites: Bool {
        switch preset {
        case .voiceToText: false
        case .message: polish != .light
        case .mail, .note, .assistant, .custom: true
        }
    }

    var usesOnDeviceModel: Bool {
        guard let languageModel else { return true }
        if case .appleIntelligence = languageModel { return true }
        return false
    }

    var title: String { name.isBlank ? preset.title : name }

    func adaptsCapitalization(default fallback: Bool) -> Bool {
        capitalizesInsert ?? (preset == .message && tone == .casual ? false : fallback)
    }

    /// The icon follows the kind unless one was picked by hand.
    mutating func change(to newPreset: Preset) {
        if symbol == preset.symbol { symbol = newPreset.symbol }
        if newPreset == .assistant {
            usesApplication = true
            usesSelection = true
            usesClipboard = true
        }
        preset = newPreset
    }

    func duplicate() -> DictationProfile {
        var copy = self
        copy.id = UUID()
        copy.name = String(localized: "\(title) copy")
        copy.applications = []
        copy.categories = []
        copy.sites = []
        return copy
    }
}

extension DictationProfile.Preset {
    var title: String {
        switch self {
        case .message: String(localized: "Message")
        case .voiceToText: String(localized: "Voice to text")
        case .mail: String(localized: "Mail")
        case .note: String(localized: "Note")
        case .assistant: String(localized: "Super")
        case .custom: String(localized: "Custom")
        }
    }

    var symbol: String {
        switch self {
        case .message: "text.bubble"
        case .voiceToText: "waveform"
        case .mail: "envelope"
        case .note: "note.text"
        case .assistant: "sparkles"
        case .custom: "slider.horizontal.3"
        }
    }

    var summary: String {
        switch self {
        case .message: String(localized: "Your words, tidied and ready to send.")
        case .voiceToText: String(localized: "Exactly what you said, with no rewriting.")
        case .mail: String(localized: "Turns what you say into an email.")
        case .note: String(localized: "Turns what you say into an organised note.")
        case .assistant:
            String(localized: "Uses the app, selected text and clipboard, and can edit what's selected.")
        case .custom: String(localized: "Follows instructions you write.")
        }
    }
}

extension DictationProfile.Tone {
    var title: String {
        switch self {
        case .casual: String(localized: "Casual")
        case .balanced: String(localized: "Balanced")
        case .formal: String(localized: "Formal")
        }
    }
}

extension DictationProfile.Polish {
    var title: String {
        switch self {
        case .light: String(localized: "Light")
        case .standard: String(localized: "Standard")
        case .heavy: String(localized: "Heavy")
        }
    }

    var summary: String {
        switch self {
        case .light: String(localized: "Keeps your words. Fixes punctuation, numbers and filler. Instant.")
        case .standard: String(localized: "Also drops what you took back and fixes misheard words.")
        case .heavy: String(localized: "Also fixes grammar and smooths the phrasing.")
        }
    }
}

extension DictationProfile.Paste {
    var title: String {
        switch self {
        case .inherit: String(localized: "Default")
        case .on: String(localized: "On")
        case .off: String(localized: "Off")
        }
    }
}

extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
