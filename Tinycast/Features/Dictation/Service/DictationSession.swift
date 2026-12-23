import DictationCore
import Foundation

/// One recording, from the key going down to its text landing.
@MainActor
final class DictationSession {
    let target: InjectionTarget?
    let startedAt = Date.now
    let keyDownAt = ContinuousClock.now
    var profile: DictationProfile
    /// Someone picked this mode by hand, so the app or site in front no longer decides.
    var choseProfile: Bool
    /// Recording silently until the key turns out to be held rather than tapped.
    var isArmed: Bool
    var isHandsFree: Bool
    var finishWhenStarted = false
    var awaitsStartCue = false
    var submits = false
    /// The words go to whoever asked for them instead of into an app.
    let isRequested: Bool
    var receiver: ((String?) -> Void)?
    var context = DictationContext()
    var contextTask: Task<Void, Never>?
    var inserter: DictationLiveInserter?
    var background: DictationBackgroundTranscriber?
    var draws = false
    var drawings: [DictationDrawing] = []

    init(
        target: InjectionTarget?, profile: DictationProfile, choseProfile: Bool, isArmed: Bool,
        isHandsFree: Bool, isRequested: Bool = false
    ) {
        self.target = target
        self.profile = profile
        self.choseProfile = choseProfile
        self.isArmed = isArmed
        self.isHandsFree = isHandsFree
        self.isRequested = isRequested
    }

    var editsSelection: Bool {
        profile.preset == .assistant && context.selection?.isBlank == false
    }

    func stopListening() {
        inserter?.cancel()
        background?.cancel()
    }
}
