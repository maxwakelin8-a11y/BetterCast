import DictationCore
import Foundation

/// Audio with its long silences cut, and the way back from its clock to the recording's.
struct DictationConditionedAudio: Equatable, Sendable {
    /// A stretch kept from the recording: where it starts here and where it started there.
    struct Span: Equatable, Sendable {
        let start: Int
        let source: Int
        let count: Int
    }

    let samples: [Float]
    let spans: [Span]

    func recordingTime(_ time: Double) -> Double {
        let sample = Int(time * Double(DictationWire.sampleRate))
        guard let span = spans.last(where: { $0.start <= sample }) else { return time }
        let offset = min(sample - span.start, span.count)
        return Double(span.source + offset) / Double(DictationWire.sampleRate)
    }

    func restoringTimes(in transcript: DictationTranscript) -> DictationTranscript {
        guard spans.count > 1 || spans.first?.source ?? 0 > 0 else { return transcript }
        let segments = transcript.segments.map {
            DictationTranscript.Segment(
                start: recordingTime($0.start), end: recordingTime($0.end), text: $0.text)
        }
        return DictationTranscript(transcript.text, segments: segments)
    }
}

enum DictationAudioConditioner {
    private static let frame = 320
    private static let longestSilence = 50
    private static let keptEachSide = 10
    private static let shortest = DictationWire.sampleRate
    private static let loudestGain: Float = 10

    /// Nil when nobody spoke. Under a second always goes to the model, which judges it better.
    static func condition(
        _ samples: [Float], removesSilence: Bool, normalizes: Bool
    ) -> DictationConditionedAudio? {
        let whole = DictationConditionedAudio(
            samples: samples, spans: [.init(start: 0, source: 0, count: samples.count)])
        guard samples.count >= shortest else { return whole }
        let levels = frameLevels(samples)
        guard let loudest = levels.max(), loudest > 0.0008 else { return nil }
        var result = removesSilence ? cuttingSilence(samples, levels: levels) : whole
        if normalizes { result = normalized(result) }
        return result
    }

    /// Whether nothing was said in `range`, measured against how loud the rest is.
    static func isQuiet(_ samples: [Float], in range: Range<Int>) -> Bool {
        let range = range.clamped(to: samples.indices)
        guard !range.isEmpty else { return true }
        let speech = percentile(frameLevels(samples), 0.95)
        let limit = max(speech * 0.05, 0.0008)
        return frameLevels(Array(samples[range])).allSatisfy { $0 < limit }
    }

    private static func cuttingSilence(_ samples: [Float], levels: [Float]) -> DictationConditionedAudio {
        let floor = percentile(levels, 0.1)
        let speech = percentile(levels, 0.95)
        let threshold = min(speech * 0.08, max(floor * 2, 0.0006))
        var spans: [DictationConditionedAudio.Span] = []
        var output: [Float] = []
        output.reserveCapacity(samples.count)
        func keep(_ range: Range<Int>) {
            guard !range.isEmpty else { return }
            spans.append(.init(start: output.count, source: range.lowerBound, count: range.count))
            output.append(contentsOf: samples[range])
        }
        var kept = 0
        var index = 0
        while index < levels.count {
            guard levels[index] < threshold else { index += 1; continue }
            var end = index
            while end < levels.count, levels[end] < threshold { end += 1 }
            if end - index > longestSilence {
                keep(kept..<(index + keptEachSide) * frame)
                kept = (end - keptEachSide) * frame
            }
            index = end
        }
        keep(kept..<samples.count)
        return DictationConditionedAudio(samples: output, spans: spans)
    }

    private static func normalized(_ audio: DictationConditionedAudio) -> DictationConditionedAudio {
        let peak = audio.samples.reduce(Float.zero) { max($0, abs($1)) }
        guard peak > 0 else { return audio }
        let gain = min(0.708 / peak, loudestGain)
        guard abs(gain - 1) > 0.05 else { return audio }
        return DictationConditionedAudio(samples: audio.samples.map { $0 * gain }, spans: audio.spans)
    }

    private static func frameLevels(_ samples: [Float]) -> [Float] {
        samples.withUnsafeBufferPointer { buffer in
            stride(from: 0, to: buffer.count, by: frame).map { start in
                let end = min(start + frame, buffer.count)
                var energy: Float = 0
                for index in start..<end { energy += buffer[index] * buffer[index] }
                return (energy / Float(end - start)).squareRoot()
            }
        }
    }

    private static func percentile(_ levels: [Float], _ share: Double) -> Float {
        guard !levels.isEmpty else { return 0 }
        return levels.sorted()[Int(Double(levels.count - 1) * share)]
    }
}
