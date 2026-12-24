import Foundation

/// Tells speech from the room's own noise, one 20 ms frame at a time. Follows Hex; see NOTICE.md.
struct DictationSpeechLevel {
    enum Sound: Equatable { case speech, unclear, quiet }

    static let frame = 320

    private var floor: Float?

    mutating func hear(_ frame: some RandomAccessCollection<Float>) -> Sound {
        let level = Self.decibels(of: frame)
        // The floor drops at once and climbs slowly, so talking barely raises it.
        let floor =
            if let floor, level >= floor { floor + 0.06 } else { max(level, -90) }
        self.floor = floor
        if level > max(floor + 12, -55) { return .speech }
        return level <= max(floor + 4, -70) ? .quiet : .unclear
    }

    static func sounds(in samples: some RandomAccessCollection<Float>) -> [Sound] {
        var level = DictationSpeechLevel()
        var sounds: [Sound] = []
        sounds.reserveCapacity(samples.count / frame)
        var rest = samples[...]
        while rest.count >= frame {
            sounds.append(level.hear(rest.prefix(frame)))
            rest = rest.dropFirst(frame)
        }
        return sounds
    }

    private static func decibels(of frame: some RandomAccessCollection<Float>) -> Float {
        guard !frame.isEmpty else { return -90 }
        let count = Float(frame.count)
        let mean = frame.reduce(0, +) / count
        let energy = frame.reduce(Float.zero) { $0 + ($1 - mean) * ($1 - mean) } / count
        guard energy.isFinite else { return 0 }
        return 10 * log10(max(energy, 1e-18))
    }
}
