import DictationCore
import Foundation

/// Transcribes a recording while it is being made, so letting go only waits for the last sentence.
/// Finished sentences are set aside; the open one is heard again with what follows it, because the
/// model ends every piece as if the speaker had finished.
@MainActor
final class DictationPieceTranscriber {
    private static let interval = Duration.milliseconds(100)
    /// A sentence still open after this long is cut at a pause.
    private static let longestSentence = DictationWire.sampleRate * 30

    private let snapshot: @MainActor (Int) -> [Float]
    private let transcribe: @MainActor ([Float]) async throws -> DictationTranscript
    private let pace: @MainActor (Duration) async throws -> Void
    private let terms: [String]
    /// Told everything heard so far each time more of it is known.
    var onText: (@MainActor (String) -> Void)?

    private var listener = DictationPauseListener()
    /// Where the open sentence starts; everything before it is in `settled`.
    private var offset = 0
    private var settled: [DictationTranscript] = []
    private var isCut = false
    private var open: (transcript: DictationTranscript, end: Int)?
    private var listening: Task<Void, Never>?

    init(
        terms: [String] = [], snapshot: @escaping @MainActor (Int) -> [Float],
        transcribe: @escaping @MainActor ([Float]) async throws -> DictationTranscript,
        pace: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onText: (@MainActor (String) -> Void)? = nil
    ) {
        self.terms = terms
        self.snapshot = snapshot
        self.transcribe = transcribe
        self.pace = pace
        self.onText = onText
    }

    var text: String { joined.text }

    func start(warmUp: @escaping @MainActor () async -> Void = {}) {
        listening = Task { [weak self] in
            await warmUp()
            while !Task.isCancelled {
                guard let pace = self?.pace, (try? await pace(Self.interval)) != nil else { return }
                guard await self?.catchUp() == true else { return }
            }
        }
    }

    /// Stops listening. What is already with the model still counts once it is done.
    func cancel() { listening?.cancel() }

    func waitUntilStopped() async { await listening?.value }

    /// The words of the whole recording, hearing only what isn't settled yet.
    func finish(_ samples: [Float]) async throws -> DictationTranscript {
        await waitUntilStopped()
        // Only the model can judge a whole recording; after other sentences a silence is just that.
        let heard = open?.end ?? offset
        if heard == 0 || DictationPauseListener.hasSpeech(in: samples, from: heard) {
            let start = min(offset, samples.count)
            let transcript = try await transcribe(Array(samples[start...]))
            open = (shifted(transcript), samples.count)
        }
        return joined
    }

    /// False once hearing failed: finishing hears it again and reports what went wrong.
    private func catchUp() async -> Bool {
        listener.listen(to: snapshot(listener.received))
        guard listener.isReady else { return true }
        let isPaused = listener.isPaused
        let audio = snapshot(offset)
        listener.startStretch()
        guard let transcript = try? await transcribe(audio) else { return false }
        settle(shifted(transcript), audio: audio, isPaused: isPaused)
        onText?(text)
        return true
    }

    private func settle(_ transcript: DictationTranscript, audio: [Float], isPaused: Bool) {
        let end = offset + audio.count
        let sentences = transcript.segments
        if let last = sentences.indices.dropFirst().last(where: {
            !DictationSeams.endsInAbbreviation(sentences[$0 - 1].text)
        }) {
            let cut = Self.quietest(
                in: audio, from: seconds(sentences[last - 1].end) - offset,
                to: seconds(sentences[last].start) - offset)
            keep(Self.transcript(sentences[..<last]))
            offset += cut
            open = (Self.transcript(sentences[last...]), end)
        } else if isPaused, audio.count >= Self.longestSentence {
            keep(transcript)
            isCut = true
            offset = end
            open = nil
        } else {
            open = (transcript, end)
        }
    }

    private func keep(_ transcript: DictationTranscript) {
        settled = adding(transcript)
        isCut = false
    }

    /// What was heard as one piece reads as it is; only a cut sentence needs its seam mended.
    private func adding(_ transcript: DictationTranscript) -> [DictationTranscript] {
        guard !transcript.text.isBlank else { return settled }
        guard !isCut, var last = settled.last else { return settled + [transcript] }
        last.text += " " + transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        last.segments += transcript.segments
        return settled.dropLast() + [last]
    }

    private var joined: DictationTranscript {
        DictationSeams.join(open.map { adding($0.transcript) } ?? settled, terms: terms)
    }

    private static func transcript(
        _ sentences: ArraySlice<DictationTranscript.Segment>
    ) -> DictationTranscript {
        DictationTranscript(sentences.map(\.text).joined(separator: " "), segments: Array(sentences))
    }

    private func seconds(_ time: Double) -> Int { Int(time * Double(DictationWire.sampleRate)) }

    /// Word timings are rough, so the cut goes to the quietest moment around the gap they give.
    private static func quietest(in samples: [Float], from start: Int, to end: Int) -> Int {
        let slack = DictationWire.sampleRate / 10
        let window = DictationSpeechLevel.frame * 3
        let first = max(start - slack, 0)
        let last = min(max(start, end) + slack, samples.count) - window
        guard first < last else { return min(max(start, 0), samples.count) }
        let quietest = stride(from: first, through: last, by: DictationSpeechLevel.frame / 2).min {
            energy(samples[$0..<($0 + window)]) < energy(samples[$1..<($1 + window)])
        }
        return (quietest ?? first) + window / 2
    }

    private static func energy(_ samples: ArraySlice<Float>) -> Float {
        samples.reduce(0) { $0 + $1 * $1 }
    }

    private func shifted(_ transcript: DictationTranscript) -> DictationTranscript {
        let start = Double(offset) / Double(DictationWire.sampleRate)
        return DictationTranscript(
            transcript.text,
            segments: transcript.segments.map {
                .init(start: $0.start + start, end: $0.end + start, text: $0.text)
            })
    }
}
