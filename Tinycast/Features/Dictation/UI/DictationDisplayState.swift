import DictationCore
import Foundation

@MainActor
@Observable
final class DictationDisplayState {
    enum Phase { case idle, listening, transcribing }

    struct Mode: Identifiable, Equatable {
        let id: UUID
        let name: String
        let symbol: String

        init(_ profile: DictationProfile) {
            id = profile.id
            name = profile.title
            symbol = profile.symbol
        }
    }

    /// What the window holds, and so how large it is.
    enum Layout: Equatable {
        /// A resting pill, which opens into its controls under the pointer.
        case pill, resting
        case mini, classic, classicText, question
    }

    struct Actions {
        var start: () -> Void = {}
        var finish: () -> Void = {}
        var send: () -> Void = {}
        var cancel: () -> Void = {}
        /// Answers the discard question with no.
        var keep: () -> Void = {}
        var selectMode: (UUID) -> Void = { _ in }
        var cycleMode: (Int) -> Void = { _ in }
        var togglePen: () -> Void = {}
        var draw: () -> Void = {}
        var toggleStyle: () -> Void = {}
        var openSettings: () -> Void = {}
        var openHistory: () -> Void = {}
    }

    var phase: Phase = .idle
    var levels = DictationDisplayState.silence
    var text = ""
    var mode: Mode?
    var modes: [Mode] = []
    var style: DictationPanelStyle = .classic
    /// Keeps a small pill on screen between dictations.
    var staysVisible = false
    /// Cancelling a long recording asks once before it is thrown away.
    var asksToDiscard = false
    var drawings = 0
    var canDraw = false
    var isPenOn = false
    /// The mode will see the app, selection or clipboard, which someone may want to know.
    var usesContext = false
    var isHovering = false
    @ObservationIgnored var actions = Actions()

    /// Nil when nothing belongs on screen.
    var layout: Layout? {
        if asksToDiscard { return .question }
        switch style {
        case .hidden: return nil
        case .mini where phase != .idle: return .mini
        case .classic where phase != .idle: return text.isEmpty ? .classic : .classicText
        case .mini, .classic:
            guard staysVisible else { return nil }
            return isHovering ? .resting : .pill
        }
    }

    static let silence = [Float](repeating: 0, count: DictationSpectrum.barCount)
}
