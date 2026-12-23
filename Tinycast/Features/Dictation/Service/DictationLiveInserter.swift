import DictationCore
import Foundation

/// Pastes finished phrases while the person is still talking.
@MainActor
final class DictationLiveInserter {
    struct Output {
        /// Reads the caret, or nil where the app won't say.
        let context: @MainActor () -> DictationTextFormatter.Context?
        let tidy: @MainActor (String) -> String
        let adaptsCapitalization: @MainActor () -> Bool
        let deliver: @MainActor (_ text: String, _ onFailed: @escaping @MainActor () -> Void) -> Void
    }

    private(set) var offset = 0
    private(set) var text = ""
    private(set) var deliveryFailed = false
    private let snapshot: @MainActor () -> [Float]
    private let transcribe: @MainActor ([Float]) async throws -> DictationTranscript
    private let output: Output
    private let wait: @MainActor (Duration) async throws -> Void
    private var loop: Task<Void, Never>?

    init(
        snapshot: @escaping @MainActor () -> [Float],
        transcribe: @escaping @MainActor ([Float]) async throws -> DictationTranscript,
        output: Output, wait: @escaping @MainActor (Duration) async throws -> Void
    ) {
        self.snapshot = snapshot
        self.transcribe = transcribe
        self.output = output
        self.wait = wait
    }

    func start(while isEnabled: @escaping @MainActor () -> Bool) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await wait(.seconds(2))
                guard !Task.isCancelled, isEnabled() else { return }
                await insertPhrase()
            }
        }
    }

    func cancel() { loop?.cancel() }

    /// A phrase with the model finishes first; what it covers must not be heard twice.
    func finish() async {
        cancel()
        await loop?.value
    }

    /// The caret, else what was pasted so far, so phrases never run together without a space.
    func context() -> DictationTextFormatter.Context? {
        if let context = output.context() { return context }
        guard !text.isEmpty else { return nil }
        return DictationTextFormatter.Context(before: text.suffix(512), after: Substring())
    }

    private func insertPhrase() async {
        let samples = snapshot()
        let fresh = samples.count - offset
        guard fresh >= DictationAudioChunks.minimumLiveSamples else { return }
        guard
            fresh >= DictationAudioChunks.maximumLiveSamples
                || DictationAudioChunks.endsInPause(in: samples, from: offset, to: samples.count)
        else { return }
        let end = DictationAudioChunks.liveCut(in: samples, from: offset, to: samples.count)
        guard end > offset else { return }
        let start = DictationAudioChunks.liveOverlapStart(in: samples, before: offset)
        // After a failure the final pass still starts at `offset`, so nothing is lost.
        guard let heard = try? await transcribe(Array(samples[start..<end])).text else { return }
        offset = end
        let formatted = DictationTextFormatter.format(
            output.tidy(heard), context: context(),
            adaptCapitalization: output.adaptsCapitalization())
        let phrase = DictationTextFormatter.stripEcho(formatted, after: text)
        guard !phrase.isEmpty else { return }
        text += phrase
        output.deliver(phrase) { [weak self] in self?.deliveryFailed = true }
    }
}
