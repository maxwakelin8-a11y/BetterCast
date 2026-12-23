import AppKit
import DictationCore
import Testing

@testable import Tinycast

/// A coordinator with a fake microphone, speech model, panel and clock.
@MainActor
final class DictationRecording {
    private let prefs: ScratchDefaults
    private let files: ScratchDirectory
    let settings: AppSettings
    let capture = Microphone()
    let panel = Panel()
    let output = Output()
    let sketcher = Sketcher()
    let clock = ControlledWaits()
    let queue = DeliveryQueue()
    let library = DictationLibraryStore()
    let history: DictationHistoryStore
    let hotKeys: HotKeyManager
    let coordinator: DictationCoordinator
    private let transcripts = AsyncStream<Transcript>.makeStream()
    private var replies: AsyncStream<Transcript>.Iterator
    private let transcriber: Transcriber

    init(preset: DictationProfile.Preset = .message) throws {
        prefs = try ScratchDefaults("dictation-field")
        files = try ScratchDirectory("dictation-field")
        history = DictationHistoryStore(directory: files.url.appending(path: "history"))
        let settings = AppSettings(defaults: prefs.defaults, domain: prefs.name)
        settings.dictationEnabled = true
        settings.dictationMode = .toggle
        settings.dictationModel = .cohere
        settings.dictationDestination = .copy
        settings.dictationAdaptsCapitalization = true
        settings.dictationPlaysSounds = true
        settings.dictationLiveInsertion = false
        self.settings = settings

        library.update { $0.profiles[0].preset = preset }
        hotKeys = HotKeyManager(defaults: prefs.defaults, center: FakeHotKeyCenter())

        let model = DictationModel.cohere
        let installation = files.url.appending(path: model.folderName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: installation, withIntermediateDirectories: true)
        for file in model.requiredFiles { try Data().write(to: installation.appending(path: file)) }
        let models = DictationModelStore(idleRelease: .oneMinute, root: files.url)
        let injector = TextInjector(
            clipboardManager: output, settings: settings, deliveryQueue: queue)
        let output = self.output
        let sounds = DictationCueRunner { url in
            let event: Output.Audio = url.lastPathComponent == "dt-begin.caf" ? .startCue : .stopCue
            return Sound { output.audio.append(event) }
        }
        replies = transcripts.stream.makeAsyncIterator()
        let transcriber = Transcriber(requests: transcripts.continuation)
        self.transcriber = transcriber
        coordinator = DictationCoordinator(
            settings: settings,
            hotKeys: hotKeys,
            models: models,
            injector: injector, audioDucker: output, capture: capture, cues: sounds, panel: panel,
            library: library, history: history,
            sketcher: sketcher,
            transcribe: { _, _, _, _ in await transcriber.request() },
            currentTarget: { nil }, copyText: { output.copies.append($0) },
            copyDrawings: { output.drawings.append($0) }, wait: clock.suspend,
            pace: { _ in try await Task.sleep(for: .seconds(3600)) },
            confirmEnable: { false }, showMessage: { message, _ in output.messages.append(message) })
    }

    func start(_ editor: ComposerTextView) async throws {
        coordinator.toggle(into: editor)
        let start = try #require(coordinator.startTask)
        await start.value
        try #require(capture.isRecording)
        try #require(coordinator.field?.editor == ObjectIdentifier(editor))
    }

    func nextTranscript() async throws -> Transcript {
        var iterator = replies
        let request = await iterator.next(isolation: #isolation)
        replies = iterator
        return try #require(request)
    }

    func finishTranscript(_ text: String) async throws {
        let finished = try #require(coordinator.transcriptionTask)
        try await nextTranscript().finish(text)
        await finished.value
        await queue.drain()
    }

    func holdDeliveries() -> AsyncStream<Void>.Continuation {
        let gate = AsyncStream<Void>.makeStream()
        queue.enqueue(isAutomatic: false) {
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        return gate.continuation
    }

    func shutdown() {
        coordinator.cancel()
        transcriber.close()
    }

    @MainActor
    final class Microphone: DictationCapturing {
        var onLevels: (([Float]) -> Void)?
        var onLimit: (() -> Void)?
        var isBluetooth = false
        private(set) var isRecording = false
        private(set) var stopCount = 0
        private var liveSamples: [Float] = []

        func start(microphoneID: String?) async throws { isRecording = true }
        func stop() async -> [Float] {
            isRecording = false
            stopCount += 1
            return [Float](repeating: 0, count: 1_600)
        }

        func snapshot() -> [Float] { liveSamples }
        func stageLiveChunk() {
            liveSamples = [Float](repeating: 0.5, count: 32_000) + [Float](repeating: 0, count: 16_000)
        }
    }

    @MainActor
    final class Panel: DictationPanelPresenting {
        let state = DictationDisplayState()
        var onAccept: (() -> Void)?
        var onCancel: (() -> Void)?
        private(set) var isVisible = false

        func show() { isVisible = true }
        func close() { isVisible = false }
    }

    @MainActor
    final class Sketcher: DictationSketching {
        var isDrawing = false
        /// Handed over only once the recording has ended, like a slow screenshot.
        var late: DictationDrawing?
        private(set) var isWatching = false
        private(set) var draw: ((DictationDrawing) -> Void)?

        func begin(
            time: @escaping @MainActor () -> Double,
            onDrawing: @escaping @MainActor (DictationDrawing) -> Void
        ) {
            isWatching = true
            draw = onDrawing
        }

        func finish() { isWatching = false }
        func settle() async { late.map { draw?($0) } }
        func cancel() { isWatching = false }
    }

    @MainActor
    final class Output: DictationAudioDucking, PasteboardCaptureControlling {
        enum Audio { case startCue, duck, restore, stopCue, fadeUp }

        var audio: [Audio] = []
        var copies: [String] = []
        var drawings: [[DictationPiece]] = []
        var messages: [String] = []

        func begin() { audio.append(.duck) }
        func end() { audio.append(.fadeUp) }
        func restoreImmediately() { audio.append(.restore) }
        func pauseCapture() {}
        func resumeCapture() {}
        func prepareForTinycastPasteboardMutation() {}
        func synchronizeAfterTinycastPasteboardMutation(changeCount: Int) {}
    }

    struct Sound: DictationCueRunner.Sound {
        let onPlay: () -> Void
        func play() -> Bool { onPlay(); return true }
        func stop() -> Bool { true }
    }

    @MainActor
    final class Transcriber {
        let requests: AsyncStream<Transcript>.Continuation
        private var pending: Transcript?
        private var closed = false

        init(requests: AsyncStream<Transcript>.Continuation) { self.requests = requests }

        func request() async -> DictationTranscript {
            guard !closed else { return DictationTranscript("") }
            return await withCheckedContinuation { response in
                let request = Transcript(response)
                pending = request
                requests.yield(request)
            }
        }

        func close() {
            closed = true
            requests.finish()
            pending?.finish("")
        }
    }

    @MainActor
    final class Transcript {
        private var response: CheckedContinuation<DictationTranscript, Never>?

        init(_ response: CheckedContinuation<DictationTranscript, Never>) { self.response = response }

        func finish(_ text: String, segments: [DictationTranscript.Segment] = []) {
            let response = self.response
            self.response = nil
            response?.resume(returning: DictationTranscript(text, segments: segments))
        }
    }
}
