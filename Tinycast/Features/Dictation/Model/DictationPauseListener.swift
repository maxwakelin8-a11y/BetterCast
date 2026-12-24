import DictationCore
import Foundation

/// Notices the moments worth transcribing at while a recording is still being made: a pause, or a long
/// stretch without one. Follows Hex; see NOTICE.md.
struct DictationPauseListener {
    private static let shortestStretch = DictationWire.sampleRate * 3
    private static let longestStretch = DictationWire.sampleRate * 6
    private static let pause = DictationWire.sampleRate * 4 / 10
    /// A tenth of a second in a row; a click or a breath is shorter.
    private static let speechRun = 5
    private static let lead = DictationWire.sampleRate * 10

    /// Everything handed over so far, including what doesn't fill a frame yet.
    private(set) var received = 0
    private var level = DictationSpeechLevel()
    private var pending: [Float] = []
    private var stretch = 0
    private var silence = 0
    private var run = 0
    private var hasSpeech = false

    var isPaused: Bool { silence >= Self.pause }

    /// Something was said since the last time, and now is a good moment to hear it.
    var isReady: Bool {
        hasSpeech
            && (stretch >= Self.longestStretch || stretch >= Self.shortestStretch && isPaused)
    }

    mutating func listen(to samples: [Float]) {
        let frame = DictationSpeechLevel.frame
        received += samples.count
        pending += samples
        var start = 0
        while start + frame <= pending.count {
            let isSpeech = level.hear(pending[start..<(start + frame)]) == .speech
            start += frame
            stretch += frame
            silence = isSpeech ? 0 : silence + frame
            run = isSpeech ? run + 1 : 0
            hasSpeech = hasSpeech || run >= Self.speechRun
        }
        pending.removeFirst(start)
    }

    mutating func startStretch() {
        stretch = 0
        hasSpeech = false
    }

    /// Whether anybody spoke from `start` on, or was in the middle of a word there.
    static func hasSpeech(in samples: [Float], from start: Int) -> Bool {
        // The room before it tells a voice from the noise.
        let lead = max(start - Self.lead, 0)
        let sounds = DictationSpeechLevel.sounds(in: samples[min(lead, samples.count)...])
        let first = max((start - lead) / DictationSpeechLevel.frame - speechRun, 0)
        var run = 0
        for sound in sounds.dropFirst(first) {
            run = sound == .speech ? run + 1 : 0
            if run >= speechRun { return true }
        }
        return false
    }
}
