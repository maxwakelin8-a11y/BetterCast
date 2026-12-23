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

    struct Actions {
        var start: () -> Void = {}
        var finish: () -> Void = {}
        var send: () -> Void = {}
        var cancel: () -> Void = {}
        var selectMode: (UUID) -> Void = { _ in }
        var cycleMode: (Int) -> Void = { _ in }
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
    @ObservationIgnored var actions = Actions()

    static let silence = [Float](repeating: 0, count: DictationSpectrum.barCount)
}
