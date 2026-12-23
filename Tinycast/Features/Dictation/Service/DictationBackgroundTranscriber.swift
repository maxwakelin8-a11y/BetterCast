import DictationCore
import Foundation

/// Transcribes a recording while it runs, so finishing only has the last few seconds left to do.
@MainActor
final class DictationBackgroundTranscriber {
    /// Finished sentences are set aside once this much is waiting, and never heard again.
    private static let settledAfter = DictationWire.sampleRate * 15
    private static let quietPassAfter = DictationWire.sampleRate * 20
    private static let longestWait = DictationWire.sampleRate * 60
    private static let shortestPass = DictationWire.sampleRate / 2

    private struct Pass {
        let start: Int
        let end: Int
        let transcript: DictationTranscript
    }

    private let snapshot: @MainActor (Int) -> [Float]
    private let transcribe: @MainActor ([Float]) async throws -> DictationTranscript
    private let pace: @MainActor (Duration) async throws -> Void
    private let onText: (@MainActor (String) -> Void)?
    private var settled: [DictationTranscript.Segment] = []
    private var settledText: [String] = []
    private var offset = 0
    private var last: Pass?
    private var loop: Task<Void, Never>?

    init(
        snapshot: @escaping @MainActor (Int) -> [Float],
        transcribe: @escaping @MainActor ([Float]) async throws -> DictationTranscript,
        pace: @escaping @MainActor (Duration) async throws -> Void,
        onText: (@MainActor (String) -> Void)? = nil
    ) {
        self.snapshot = snapshot
        self.transcribe = transcribe
        self.pace = pace
        self.onText = onText
    }

    func start(warmUp: @escaping @MainActor () async -> Void) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            await warmUp()
            var delay = Duration.milliseconds(600)
            while !Task.isCancelled {
                guard let self, (try? await pace(delay)) != nil, !Task.isCancelled else { return }
                let started = ContinuousClock.now
                await pass()
                let took = started.duration(to: .now)
                delay = onText == nil ? .seconds(3) : max(.milliseconds(600), took * 1.5)
            }
        }
    }

    /// Ends the waiting; a pass already with the model runs to its end.
    func cancel() { loop?.cancel() }

    func waitUntilStopped() async { await loop?.value }

    func finish(_ samples: [Float]) async throws -> DictationTranscript {
        cancel()
        await loop?.value
        let start = min(offset, samples.count)
        if let last, last.start == start, last.end <= samples.count, last.end - start > Self.shortestPass,
            Self.nothingWasSaid(after: last.end, in: samples)
        {
            return joined(with: last.transcript, at: start)
        }
        let rest = Array(samples[start...])
        // Whatever is left after a settled sentence may be only the click of the key.
        if start > 0, rest.count < 1_600 { return joined(with: nil, at: start) }
        return joined(with: try await transcribe(rest), at: start)
    }

    private func pass() async {
        let fresh = snapshot(offset)
        guard fresh.count >= (onText == nil ? Self.quietPassAfter : Self.shortestPass) else { return }
        if let last, last.start == offset, offset + fresh.count - last.end < 3_200 { return }
        let start = offset
        guard let transcript = try? await transcribe(fresh) else { return }
        last = Pass(start: start, end: start + fresh.count, transcript: transcript)
        onText?(joined(with: transcript, at: start).text)
        settle(transcript, audio: fresh)
    }

    /// Keeps every sentence but the last, which the next words may still change.
    private func settle(_ transcript: DictationTranscript, audio: [Float]) {
        guard audio.count >= Self.settledAfter else { return }
        let rate = Double(DictationWire.sampleRate)
        if transcript.segments.count > 1, let open = transcript.segments.last {
            let done = transcript.segments.dropLast()
            let end = done.last?.end ?? open.start
            let cut = Int((end + max(open.start, end)) / 2 * rate)
            guard cut > 0, cut < audio.count else { return }
            keep(DictationTranscript(done.map(\.text).joined(separator: " "), segments: Array(done)))
            offset += cut
        } else if audio.count >= Self.longestWait, !transcript.text.isBlank {
            keep(transcript)
            offset += audio.count
        } else if transcript.text.isBlank {
            offset += audio.count - DictationWire.sampleRate / 2
        }
    }

    private func keep(_ transcript: DictationTranscript) {
        settled += shifted(transcript.segments, by: offset)
        settledText.append(transcript.text)
    }

    private func joined(with transcript: DictationTranscript?, at start: Int) -> DictationTranscript {
        let texts = settledText + [transcript?.text ?? ""]
        return DictationTranscript(
            texts.filter { !$0.isBlank }.joined(separator: " "),
            segments: settled + shifted(transcript?.segments ?? [], by: start))
    }

    private func shifted(
        _ segments: [DictationTranscript.Segment], by samples: Int
    ) -> [DictationTranscript.Segment] {
        let seconds = Double(samples) / Double(DictationWire.sampleRate)
        return segments.map { .init(start: $0.start + seconds, end: $0.end + seconds, text: $0.text) }
    }

    /// The last pass is only the final word if its own ending was already quiet too.
    private static func nothingWasSaid(after end: Int, in samples: [Float]) -> Bool {
        let recent = max(0, samples.count - DictationWire.sampleRate * 20)
        let audio = Array(samples[recent...])
        return DictationAudioConditioner.isQuiet(audio, in: max(0, end - recent - 4_800)..<audio.count)
    }
}
