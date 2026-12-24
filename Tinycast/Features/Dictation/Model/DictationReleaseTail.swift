import DictationCore
import Foundation

/// How long to keep listening once the key is up: people let go while still saying the last word.
/// Follows Hex; see NOTICE.md.
struct DictationReleaseTail {
    /// Audio before the release that tells the room's noise from the voice.
    static let lead = DictationWire.sampleRate * 5
    /// Past this the words belong to whatever came next.
    static let longest = Duration.milliseconds(600)

    private static let usual = 10
    private static let least = 2
    private static let most = 30
    private static let speechRun = 5
    private static let speechGap = 2
    private static let quietEnd = 8
    /// Fewer quiet frames before the release than this are only a gap between words.
    private static let shortestQuiet = 3

    /// Whether the tail is over, given everything heard and the frame the key came up in.
    static func isOver(_ sounds: [DictationSpeechLevel.Sound], release: Int) -> Bool {
        let release = min(release, sounds.count)
        let tail = sounds[release...]
        guard tail.count < most else { return true }
        let quietBefore = sounds[..<release].reversed().prefix(usual).prefix { $0 == .quiet }.count
        if quietBefore >= shortestQuiet {
            let enough = max(usual - quietBefore, least)
            if tail.count >= enough, tail.prefix(enough).allSatisfy({ $0 == .quiet }) { return true }
        }
        guard tail.count >= usual else { return false }
        guard isTalking(sounds[..<(release + usual)]) else { return true }
        // The voice carried on past the usual end, so wait for it to stop.
        var run = 0
        for sound in tail.dropFirst(usual) {
            run = sound == .speech ? 0 : run + 1
            if run >= quietEnd { return true }
        }
        return false
    }

    private static func isTalking(_ sounds: ArraySlice<DictationSpeechLevel.Sound>) -> Bool {
        var speech = 0
        var gap = 0
        for sound in sounds.reversed() {
            if sound == .speech {
                speech += 1
                gap = 0
                if speech >= speechRun { return true }
            } else {
                gap += 1
                if gap > speechGap { return false }
            }
        }
        return false
    }
}
