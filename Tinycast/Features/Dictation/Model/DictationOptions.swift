import Foundation

/// What other sound does while recording.
enum DictationBackgroundAudio: String, CaseIterable, Codable, Identifiable, Sendable {
    case keep, lower, mute, pause

    var id: Self { self }

    var title: String {
        switch self {
        case .keep: String(localized: "Keep playing")
        case .lower: String(localized: "Lower the volume")
        case .mute: String(localized: "Mute")
        case .pause: String(localized: "Pause")
        }
    }
}

enum DictationSoundSet: String, CaseIterable, Codable, Identifiable, Sendable {
    case system, simple, classic, mechanical

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "macOS"
        case .simple: String(localized: "Simple")
        case .classic: String(localized: "Classic")
        case .mechanical: String(localized: "Mechanical")
        }
    }
}

enum DictationPanelStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case classic, mini, hidden

    var id: Self { self }

    var title: String {
        switch self {
        case .classic: String(localized: "Classic")
        case .mini: String(localized: "Mini")
        case .hidden: String(localized: "None")
        }
    }
}

enum DictationRetention: String, CaseIterable, Codable, Identifiable, Sendable {
    case none, day, week, twoWeeks, month, sixMonths, year, forever

    var id: Self { self }

    var title: String {
        switch self {
        case .none: String(localized: "Don't keep")
        case .day: String(localized: "1 day")
        case .week: String(localized: "1 week")
        case .twoWeeks: String(localized: "2 weeks")
        case .month: String(localized: "1 month")
        case .sixMonths: String(localized: "6 months")
        case .year: String(localized: "1 year")
        case .forever: String(localized: "Forever")
        }
    }

    /// Nil keeps everything.
    var days: Int? {
        switch self {
        case .none: 0
        case .day: 1
        case .week: 7
        case .twoWeeks: 14
        case .month: 30
        case .sixMonths: 183
        case .year: 365
        case .forever: nil
        }
    }

    func keeps(_ date: Date, now: Date = .now) -> Bool {
        guard let days else { return true }
        return days > 0 && now.timeIntervalSince(date) < Double(days) * 86_400
    }
}

struct DictationOptions: Codable, Equatable, Sendable {
    var panelStyle = DictationPanelStyle.classic
    var staysVisible = false
    var confirmsCancel = true
    var switchesModeByApp = true
    var keepsOutOfClipboardHistory = true
    var typesText = false
    var shiftSends = false
    var showsCopiedNotice = true
    var removesFillers = true
    var removesRepeats = true
    var spokenFormatting = true
    var removesSilence = true
    var normalizesVolume = false
    var raisesMicrophoneVolume = false
    var backgroundAudio = DictationBackgroundAudio.lower
    var soundSet = DictationSoundSet.system
    var soundVolume = 1.0
    var textRetention = DictationRetention.forever
    var audioRetention = DictationRetention.month
    /// The mouse button that records, counted as macOS counts them; nil turns it off.
    var mouseButton: Int?
    var drawsOnScreen = true
    var showsInMenuBar = true
    /// Off until asked for: whatever runs as this user could then record and read the history.
    var allowsCommandLine = false
    /// The coding agents whose hooks are answered.
    var agents: [DictationAgent] = []

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = DictationOptions()
        panelStyle = values.tolerant(.panelStyle, fallback.panelStyle)
        staysVisible = values.tolerant(.staysVisible, fallback.staysVisible)
        confirmsCancel = values.tolerant(.confirmsCancel, fallback.confirmsCancel)
        switchesModeByApp = values.tolerant(.switchesModeByApp, fallback.switchesModeByApp)
        keepsOutOfClipboardHistory = values.tolerant(
            .keepsOutOfClipboardHistory, fallback.keepsOutOfClipboardHistory)
        typesText = values.tolerant(.typesText, fallback.typesText)
        shiftSends = values.tolerant(.shiftSends, fallback.shiftSends)
        showsCopiedNotice = values.tolerant(.showsCopiedNotice, fallback.showsCopiedNotice)
        removesFillers = values.tolerant(.removesFillers, fallback.removesFillers)
        removesRepeats = values.tolerant(.removesRepeats, fallback.removesRepeats)
        spokenFormatting = values.tolerant(.spokenFormatting, fallback.spokenFormatting)
        removesSilence = values.tolerant(.removesSilence, fallback.removesSilence)
        normalizesVolume = values.tolerant(.normalizesVolume, fallback.normalizesVolume)
        raisesMicrophoneVolume = values.tolerant(
            .raisesMicrophoneVolume, fallback.raisesMicrophoneVolume)
        backgroundAudio = values.tolerant(.backgroundAudio, fallback.backgroundAudio)
        soundSet = values.tolerant(.soundSet, fallback.soundSet)
        soundVolume = min(max(values.tolerant(.soundVolume, fallback.soundVolume), 0), 1)
        textRetention = values.tolerant(.textRetention, fallback.textRetention)
        audioRetention = values.tolerant(.audioRetention, fallback.audioRetention)
        mouseButton = values.tolerant(.mouseButton, nil)
        drawsOnScreen = values.tolerant(.drawsOnScreen, fallback.drawsOnScreen)
        showsInMenuBar = values.tolerant(.showsInMenuBar, fallback.showsInMenuBar)
        allowsCommandLine = values.tolerant(.allowsCommandLine, fallback.allowsCommandLine)
        agents = values.tolerantList(.agents)
    }
}
