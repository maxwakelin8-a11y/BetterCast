import AVFoundation

/// Plays one kept recording and draws its shape.
@MainActor
@Observable
final class DictationPlayer {
    private nonisolated static let barCount = 120

    private(set) var bars: [Float] = []
    private(set) var isPlaying = false
    private(set) var time = 0.0
    private(set) var duration = 0.0
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    func load(_ url: URL?) async {
        stop()
        player = nil
        bars = []
        duration = 0
        guard let url, let player = try? AVAudioPlayer(contentsOf: url) else { return }
        self.player = player
        duration = player.duration
        let shape = await Self.shape(of: url)
        guard self.player === player else { return }
        bars = shape
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to time: Double, playing: Bool = false) {
        guard let player else { return }
        player.currentTime = min(max(0, time), duration)
        self.time = player.currentTime
        if playing { play() }
    }

    func stop() {
        pause()
        time = 0
    }

    private func play() {
        guard let player, player.play() else { return }
        isPlaying = true
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                time = player.currentTime
                guard player.isPlaying else {
                    isPlaying = false
                    time = 0
                    return
                }
            }
        }
    }

    private func pause() {
        player?.pause()
        ticker?.cancel()
        isPlaying = false
    }

    @concurrent
    private static func shape(of url: URL) async -> [Float] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return [] }
        let perBar = AVAudioFrameCount(max(1, file.length / Int64(barCount)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: perBar)
        else { return [] }
        var peaks: [Float] = []
        while peaks.count < barCount, (try? file.read(into: buffer, frameCount: perBar)) != nil,
            buffer.frameLength > 0, let samples = buffer.floatChannelData?[0]
        {
            let values = UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength))
            peaks.append(values.reduce(0) { max($0, abs($1)) })
        }
        let loudest = max(peaks.max() ?? 0, 0.01)
        return peaks.map { $0 / loudest }
    }
}
