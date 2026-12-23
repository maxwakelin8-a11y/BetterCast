import AVFoundation
import AppKit
import DictationCore

@MainActor
@Observable
final class DictationCoordinator {
    typealias Transcribe = DictationProcessor.Transcribe

    enum Status: Sendable { case idle, loading, recording, processing, done }

    private enum Phase { case idle, starting, listening, transcribing }

    private let settings: AppSettings
    private let hotKeys: HotKeyManager
    let models: DictationModelStore
    let library: DictationLibraryStore
    let processor: DictationProcessor
    private let history: DictationHistoryStore?
    private let rewriter: DictationRewriter?
    private let sketcher: (any DictationSketching)?
    private let capture: any DictationCapturing
    private let audioDucker: any DictationAudioDucking
    private let cues: DictationCueRunner
    private let panel: any DictationPanelPresenting
    private let injector: TextInjector
    private let currentTarget: @MainActor () -> InjectionTarget?
    private let copyText: @MainActor (String) -> Void
    private let copyDrawings: @MainActor ([DictationPiece]) -> Void
    private let clipboardContext: @MainActor (Date) -> String?
    private let wait: @MainActor (Duration) async throws -> Void
    private let pace: @MainActor (Duration) async throws -> Void
    private let showMessage: (String, DialogTone) -> Void
    private let confirmEnable: () async -> Bool
    @ObservationIgnored private var phase: Phase = .idle { didSet { phaseChanged(from: oldValue) } }
    @ObservationIgnored private var session: DictationSession?
    @ObservationIgnored private var enableTask: Task<Void, Never>?
    @ObservationIgnored private(set) var startTask: Task<Void, Never>?
    @ObservationIgnored private(set) var transcriptionTask: Task<Void, Never>?
    @ObservationIgnored private(set) var stopTask: Task<Void, Never>?
    @ObservationIgnored private(set) var cueTask: Task<Void, Never>?
    @ObservationIgnored private var discardTask: Task<Void, Never>?
    @ObservationIgnored private var doneTask: Task<Void, Never>?
    @ObservationIgnored private var mouseDownAt: ContinuousClock.Instant?
    @ObservationIgnored private var hasExplainedRewriteFailure = false
    /// The field a mic button is dictating into; nil for a shortcut's session.
    private(set) var field: DictationField?
    private(set) var status = Status.idle

    /// A Bluetooth headset's output resumes up to a quarter second after the first samples.
    private static let bluetoothSettle = Duration.milliseconds(500)
    private static let shortestSpeech = 1_600
    /// A key combination let go this soon was a tap, which records until the next one.
    private static let longestTap = Duration.milliseconds(300)
    private static let confirmsCancelAfter: TimeInterval = 30

    init(
        settings: AppSettings, hotKeys: HotKeyManager, models: DictationModelStore,
        injector: TextInjector, audioDucker: any DictationAudioDucking,
        capture: any DictationCapturing = DictationCapture(),
        cues: DictationCueRunner = DictationCueRunner(),
        panel: any DictationPanelPresenting = DictationPanelController(),
        library: DictationLibraryStore = DictationLibraryStore(),
        history: DictationHistoryStore? = nil,
        rewriter: DictationRewriter? = nil,
        sketcher: (any DictationSketching)? = nil,
        transcribe: Transcribe? = nil,
        currentTarget: @escaping @MainActor () -> InjectionTarget? = InjectionTarget.current,
        copyText: (@MainActor (String) -> Void)? = nil,
        copyDrawings: (@MainActor ([DictationPiece]) -> Void)? = nil,
        clipboardContext: @escaping @MainActor (Date) -> String? = { _ in nil },
        wait: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        pace: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        confirmEnable: @escaping () async -> Bool,
        showMessage: @escaping (String, DialogTone) -> Void
    ) {
        self.settings = settings
        self.hotKeys = hotKeys
        self.models = models
        self.library = library
        self.history = history
        self.rewriter = rewriter
        self.sketcher = sketcher
        self.injector = injector
        self.audioDucker = audioDucker
        self.capture = capture
        self.cues = cues
        self.panel = panel
        if let transcribe {
            processor = DictationProcessor(transcribe: transcribe)
        } else {
            processor = DictationProcessor(
                transcribe: { try await models.transcribe($0, model: $1, style: $2, timed: $3) },
                warmUp: { await models.warmUp($0) }, rewrite: rewriter?.rewrite)
        }
        self.currentTarget = currentTarget
        self.copyText =
            copyText ?? { text in
                if library.library.options.keepsOutOfClipboardHistory {
                    _ = Paster.copyString(text)
                } else {
                    _ = Paster.copyPlainText(text)
                }
            }
        self.copyDrawings =
            copyDrawings ?? { pieces in
                DictationPasteboard.write(
                    pieces, isMarked: library.library.options.keepsOutOfClipboardHistory)
            }
        self.clipboardContext = clipboardContext
        self.wait = wait
        self.pace = pace
        self.confirmEnable = confirmEnable
        self.showMessage = showMessage
        panel.onAccept = { [weak self] in self?.accept() }
        panel.onCancel = { [weak self] in self?.requestCancel() }
        panel.state.actions.start = { [weak self] in self?.startHandsFree() }
        panel.state.actions.finish = { [weak self] in self?.finish() }
        panel.state.actions.send = { [weak self] in self?.accept(submits: true) }
        panel.state.actions.cancel = { [weak self] in self?.requestCancel() }
        panel.state.actions.selectMode = { [weak self] in self?.selectMode($0) }
        panel.state.actions.cycleMode = { [weak self] in self?.cycleMode(by: $0) }
        panel.state.actions.keep = { [weak self] in self?.keepRecording() }
        panel.state.actions.toggleStyle = { [weak self] in self?.togglePanelStyle() }
        capture.onLevels = { [weak self] in
            guard let self else { return }
            panel.state.levels = $0
            if let session, session.awaitsStartCue, !session.isArmed { playStartCue(session) }
        }
        capture.onLimit = { [weak self] in self?.accept() }
    }

    // MARK: Setup

    func setEnabled(_ enabled: Bool) {
        guard enabled != settings.dictationEnabled else { return }
        guard enabled else {
            settings.dictationEnabled = false
            enableTask?.cancel()
            cancel()
            refreshPanel()
            return
        }
        guard enableTask == nil else { return }
        NSApp.activate()
        enableTask = Task { [weak self] in
            guard let self else { return }
            defer { enableTask = nil }
            guard await confirmEnable(), !Task.isCancelled else { return }
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled else { return }
            guard granted else {
                showMessage(
                    String(localized: "Allow BetterCast to use the microphone in System Settings"), .danger)
                return
            }
            bindIfFree(.globe, to: .dictation)
            bindIfFree(.doubleModifier(.leftShift), to: .command(.drawOnScreen))
            settings.dictationEnabled = true
            if settings.dictationDestination.pastes { Permissions.ensureAccessibility() }
            refreshPanel()
        }
    }

    private func bindIfFree(_ binding: HotKeyBinding, to action: HotKeyAction) {
        guard hotKeys.binding(for: action) == nil,
            hotKeys.conflictOwner(of: binding, excluding: action) == nil
        else { return }
        hotKeys.setBinding(binding, for: action)
    }

    func downloadModel(_ model: DictationModel) async {
        do { try await models.download(model) } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch { showMessage(error.localizedDescription, .danger) }
    }

    func removeModel(_ model: DictationModel) async {
        do { try await models.delete(model) } catch { showMessage(error.localizedDescription, .danger) }
    }

    var holdShortcutIssue: String? {
        guard let binding = hotKeys.binding(for: .dictation) else { return nil }
        guard canHold(binding) else {
            return String(localized: "Record a single modifier or a key combination for hold to talk.")
        }
        if let owner = hotKeys.conflictOwner(of: binding, excluding: .dictation) {
            return String(localized: "This shortcut is also used by \(owner). Record another shortcut.")
        }
        return nil
    }

    var isEnabled: Bool { settings.dictationEnabled }
    var hasModel: Bool { installedModel(for: nil) != nil }
    var isRunning: Bool { session.map { !$0.isArmed } ?? false }

    private var options: DictationOptions { library.library.options }

    private func canHold(_ binding: HotKeyBinding?) -> Bool {
        binding?.shortcut != nil || binding?.holdKey != nil
    }

    /// A mode's own model may have been removed, and dictating with another beats not dictating.
    func installedModel(for profile: DictationProfile?) -> DictationModel? {
        ([profile?.voiceModel, settings.dictationModel].compactMap(\.self) + DictationModel.allCases)
            .first(where: models.isInstalled)
    }

    // MARK: The shortcut

    /// The key went down, and may yet be a tap or part of another shortcut.
    func armed() {
        guard settings.dictationEnabled, phase == .idle, settings.dictationMode == .pushToTalk,
            installedModel(for: nil) != nil,
            !capture.isBluetooth(microphoneID: settings.dictationMicrophone)
        else { return }
        begin(target: currentTarget(), isArmed: true)
    }

    /// Answers whether the tap did something here, so it isn't also passed on.
    func tapped(completesDouble: Bool) -> Bool {
        guard settings.dictationEnabled else { return false }
        if let session, !session.isArmed {
            guard session.isHandsFree else { return false }
            finish()
            return true
        }
        guard completesDouble else {
            if session != nil { cancel() }
            return false
        }
        if let session {
            session.isHandsFree = true
            confirm(session)
        } else {
            begin(target: currentTarget(), isHandsFree: true)
        }
        return true
    }

    func pressed() {
        guard settings.dictationEnabled else { return }
        let holds = settings.dictationMode == .pushToTalk
        if holds, !canHold(hotKeys.binding(for: .dictation)) {
            showMessage(
                String(localized: "Hold to talk needs a key combination or a single modifier"), .danger)
            return
        }
        guard let session else {
            begin(target: currentTarget(), isHandsFree: !holds)
            return
        }
        if session.isArmed {
            session.isHandsFree = !holds
            confirm(session)
        } else if session.isHandsFree {
            finish()
        }
    }

    func released() {
        guard settings.dictationMode == .pushToTalk, let session, !session.isHandsFree, !session.isArmed
        else { return }
        if hotKeys.binding(for: .dictation)?.shortcut != nil,
            session.keyDownAt.duration(to: .now) < Self.longestTap
        {
            session.isHandsFree = true
            return
        }
        finish()
    }

    /// The hold turned into something else, such as another shortcut that uses the same key.
    func holdCancelled() {
        guard let session, session.isArmed || !session.isHandsFree, phase != .transcribing else { return }
        cancel()
    }

    // MARK: Other ways in

    /// A field's own mic: click to start and click to finish, whatever the shortcut's mode or focus.
    func toggle(into editor: any InjectableTextView) {
        guard settings.dictationEnabled else { return }
        discardArmed()
        guard phase == .idle else {
            if field?.editor == ObjectIdentifier(editor) { finish() }
            return
        }
        field = DictationField(editor: ObjectIdentifier(editor))
        begin(target: .ownEditor(editor), isHandsFree: true)
    }

    /// Click to start and click again to finish, or hold to talk.
    func mousePressed() {
        guard !isRunning else {
            mouseDownAt = nil
            finish()
            return
        }
        mouseDownAt = .now
        startHandsFree()
    }

    func mouseReleased() {
        guard let mouseDownAt else { return }
        self.mouseDownAt = nil
        if isRunning, mouseDownAt.duration(to: .now) >= Self.longestTap { finish() }
    }

    func toggleHandsFree() {
        if isRunning { finish() } else { startHandsFree() }
    }

    /// Draws in this recording even when drawing is off for the others.
    func toggleDrawing() {
        guard isRunning else {
            startHandsFree()
            if let session { beginDrawing(in: session) }
            return
        }
        // A quick second line looks like a double tap of the same key.
        if sketcher?.isDrawing != true { finish() }
    }

    func startHandsFree() {
        guard settings.dictationEnabled else {
            showMessage(String(localized: "Turn on dictation in Settings first"), .danger)
            return
        }
        discardArmed()
        guard phase == .idle else { return }
        begin(target: currentTarget(), isHandsFree: true)
    }

    /// For a paste that missed, or a second place that needs the same words.
    func pasteLast() {
        guard !isRunning else { return }
        let last = history?.records.first { $0.source == .microphone && !$0.text.isBlank }
        guard let text = last?.text else {
            showMessage(String(localized: "There is no dictation to paste"), .danger)
            return
        }
        guard let target = currentTarget() else {
            copyText(text)
            showMessage(String(localized: "Copied to clipboard"), .success)
            return
        }
        injector.deliver(
            InjectedText(text, isTyped: options.typesText), target: target, expectedKeyword: nil,
            keywordLength: 0, automaticGeneration: nil, isValid: { true }, onDelivered: {},
            onFailed: { [weak self] in
                self?.copyText(text)
                self?.showMessage(
                    String(localized: "Couldn't paste into this app, so your words are on the clipboard"),
                    .danger)
            })
    }

    /// Records for whoever asks rather than the app in front, and answers nil if nothing came of it.
    func words(in profile: DictationProfile? = nil) async -> String? {
        guard settings.dictationEnabled else { return nil }
        discardArmed()
        guard phase == .idle else { return nil }
        begin(target: nil, isHandsFree: true, profile: profile, isRequested: true)
        guard let session else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                session.receiver = { continuation.resume(returning: $0) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.session === session { self?.cancel() }
            }
        }
    }

    /// A mode's own shortcut starts recording in it, switches to it mid-recording, or finishes.
    func toggle(mode id: UUID) {
        guard settings.dictationEnabled, let profile = library.library.profile(id: id) else { return }
        discardArmed()
        guard let session else {
            begin(target: currentTarget(), isHandsFree: true, profile: profile)
            return
        }
        if session.profile.id == id { finish() } else { selectMode(id) }
    }

    func selectMode(_ id: UUID) {
        guard let profile = library.library.profile(id: id) else { return }
        if library.library.activeProfileID != id { library.update { $0.activeProfileID = id } }
        if let session, phase == .starting || phase == .listening {
            session.choseProfile = true
            use(profile, in: session)
        }
        refreshPanel()
    }

    func cycleMode(by offset: Int = 1) {
        let current = session?.profile.id ?? library.library.activeProfileID
        let next = library.library.profile(after: current, offset: offset)
        selectMode(next.id)
        if !isRunning { showMessage(next.title, .neutral) }
    }

    func finish() {
        if phase == .starting {
            session?.finishWhenStarted = true
        } else {
            accept()
        }
    }

    private func beginDrawing(in session: DictationSession) {
        guard !session.draws, !session.isRequested, session.target?.ownEditor == nil else { return }
        session.draws = true
        sketcher?.begin(
            time: { [weak self] in
                Double(self?.capture.snapshot().count ?? 0) / Double(DictationWire.sampleRate)
            },
            onDrawing: { [weak self, weak session] drawing in
                guard let self, let session, self.session === session else { return }
                session.drawings.append(drawing)
                panel.state.drawings = session.drawings.count
            })
    }

    // MARK: Recording

    private func begin(
        target: InjectionTarget?, isHandsFree: Bool = false, isArmed: Bool = false,
        profile: DictationProfile? = nil, isRequested: Bool = false
    ) {
        let bundleID =
            target?.ownEditor == nil ? target?.externalApp?.bundleIdentifier : Bundle.main.bundleIdentifier
        let chosen = profile ?? library.library.profile(bundleID: bundleID, address: nil)
        guard installedModel(for: chosen) != nil else {
            field = nil
            showMessage(String(localized: "Download the dictation model in Settings first"), .danger)
            return
        }
        let session = DictationSession(
            target: target, profile: chosen, choseProfile: profile != nil, isArmed: isArmed,
            isHandsFree: isHandsFree, isRequested: isRequested)
        self.session = session
        phase = .starting
        if !isArmed { confirm(session) }
        let previous = stopTask
        startTask = Task { [weak self] in
            await previous?.value
            guard let self, self.session === session else { return }
            do {
                capture.setRaisesVolume(options.raisesMicrophoneVolume)
                try await capture.start(microphoneID: settings.dictationMicrophone)
                guard self.session === session, settings.dictationEnabled else {
                    _ = await capture.stop()
                    return
                }
                phase = .listening
                if !session.isArmed { present(session) }
            } catch {
                guard self.session === session else { return }
                let isArmed = session.isArmed
                reset()
                if !isArmed { showMessage(error.localizedDescription, .danger) }
            }
        }
    }

    /// The recording is meant: from here it is heard, seen and turns other sound down.
    private func confirm(_ session: DictationSession) {
        session.isArmed = false
        session.awaitsStartCue = settings.dictationPlaysSounds
        if !session.awaitsStartCue { audioDucker.begin(backgroundAudio(for: session)) }
        readContext(for: session)
        if session.profile.rewrites { rewriter?.prepare(session.profile) }
        updateStatus()
        if options.drawsOnScreen { beginDrawing(in: session) }
        if phase == .listening { present(session) }
    }

    private func present(_ session: DictationSession) {
        discardTask?.cancel()
        panel.state.asksToDiscard = false
        panel.state.phase = .listening
        panel.state.levels = DictationDisplayState.silence
        panel.state.text = ""
        panel.state.drawings = session.drawings.count
        refreshPanel()
        panel.show()
        listen(session)
        if session.finishWhenStarted { accept() }
    }

    private func readContext(for session: DictationSession) {
        session.contextTask = Task { [weak self] in
            let context = await DictationContextReader.read(session.target)
            guard let self, self.session === session else { return }
            session.context = context
            guard !session.choseProfile, phase == .starting || phase == .listening else { return }
            // Only now is the page known, and a site can have a mode of its own.
            let profile = library.library.profile(bundleID: context.bundleID, address: context.address)
            if profile.id != session.profile.id { use(profile, in: session) }
        }
    }

    private func use(_ profile: DictationProfile, in session: DictationSession) {
        session.profile = profile
        if profile.rewrites { rewriter?.prepare(profile) }
        refreshPanel()
        if phase == .listening, !session.isArmed { listen(session) }
    }

    private func backgroundAudio(for session: DictationSession) -> DictationBackgroundAudio {
        session.profile.backgroundAudio ?? options.backgroundAudio
    }

    private func playStartCue(_ session: DictationSession) {
        session.awaitsStartCue = false
        cueTask = Task { [weak self] in
            guard let self else { return }
            if capture.isBluetooth { try? await wait(Self.bluetoothSettle) }
            guard self.session === session, phase == .starting || phase == .listening else { return }
            cues.play(.start, set: options.soundSet, volume: options.soundVolume)
            audioDucker.begin(backgroundAudio(for: session))
        }
    }

    // MARK: Transcribing while recording

    /// Text that is rewritten as a whole can't be pasted phrase by phrase.
    private func pastesPhrases(_ session: DictationSession) -> Bool {
        settings.dictationLiveInsertion && destination(for: session).pastes && !session.profile.rewrites
            && !options.typesText
    }

    private func listen(_ session: DictationSession) {
        if let inserter = session.inserter, !inserter.text.isEmpty { return }
        if pastesPhrases(session) {
            guard session.inserter == nil else { return }
            session.background?.cancel()
            session.background = nil
            let inserter = makeInserter(for: session)
            session.inserter = inserter
            inserter.start { [weak self] in
                guard let self else { return false }
                return self.session === session && phase == .listening && settings.dictationLiveInsertion
            }
        } else {
            guard session.background == nil else { return }
            session.inserter?.cancel()
            session.inserter = nil
            let background = makeBackground(for: session)
            session.background = background
            background.start { [weak self] in
                guard let self, let model = installedModel(for: session.profile) else { return }
                await processor.warmUp(model)
            }
        }
    }

    private func makeInserter(for session: DictationSession) -> DictationLiveInserter {
        DictationLiveInserter(
            snapshot: { [weak self] in self?.capture.snapshot() ?? [] },
            transcribe: { [weak self] in try await self?.hear($0, session) ?? DictationTranscript("") },
            output: .init(
                context: { DictationInsertionContext.read(in: session.target) },
                tidy: { [weak self] text in
                    guard let self else { return text }
                    return processor.tidied(text, library: library.library)
                },
                adaptsCapitalization: { [weak self] in self?.adaptsCapitalization(session) ?? false },
                deliver: { [weak self] text, onFailed in
                    guard let self, self.session === session, session.inserter != nil else { return }
                    injector.deliver(
                        InjectedText(text), target: session.target, expectedKeyword: nil,
                        keywordLength: 0, automaticGeneration: nil,
                        isValid: { [weak self] in self?.session === session },
                        onDelivered: {}, onFailed: onFailed)
                }),
            wait: wait)
    }

    private func makeBackground(for session: DictationSession) -> DictationBackgroundTranscriber {
        var onText: (@MainActor (String) -> Void)?
        if session.profile.showsLiveText, options.panelStyle == .classic {
            onText = { [weak self] text in
                guard let self, self.session === session, phase == .listening else { return }
                panel.state.text = processor.tidied(text, library: library.library)
                panel.refresh()
            }
        }
        return DictationBackgroundTranscriber(
            snapshot: { [weak self] in self?.capture.snapshot(from: $0) ?? [] },
            transcribe: { [weak self] in try await self?.hear($0, session) ?? DictationTranscript("") },
            pace: pace, onText: onText)
    }

    private func hear(_ samples: [Float], _ session: DictationSession) async throws -> DictationTranscript {
        try await processor.transcribe(
            samples, model: installedModel(for: session.profile) ?? settings.dictationModel,
            options: options)
    }

    // MARK: Finishing

    func accept(submits: Bool = false) {
        guard phase == .listening, let session, !session.isArmed else { return }
        phase = .transcribing
        session.submits =
            submits
            || options.shiftSends && NSEvent.modifierFlags.contains(.shift) && field == nil
                && sketcher?.isDrawing != true
        discardTask?.cancel()
        panel.state.asksToDiscard = false
        panel.state.phase = .transcribing
        panel.refresh()
        field?.isTranscribing = true
        if settings.dictationPlaysSounds {
            audioDucker.restoreImmediately()
            cues.play(.stop, set: options.soundSet, volume: options.soundVolume)
        } else {
            audioDucker.end()
        }
        session.stopListening()
        sketcher?.finish()
        transcriptionTask = Task { [weak self] in await self?.complete(session) }
    }

    private func complete(_ session: DictationSession) async {
        // What is with the model finishes first: its audio must be neither lost nor pasted twice.
        await session.inserter?.finish()
        await session.background?.waitUntilStopped()
        await capture.waitForTail()
        guard self.session === session else { return }
        let samples = await capture.stop()
        // Queued phrases land first: reset would drop them, and the rest spaces after them.
        if session.inserter?.text.isEmpty == false { await injector.drain() }
        if session.draws { await sketcher?.settle() }
        guard self.session === session else { return }

        let started = ContinuousClock.now
        let offset = min(session.inserter?.offset ?? 0, samples.count)
        let heard: DictationTranscript
        do {
            if samples.count - offset < Self.shortestSpeech {
                heard = DictationTranscript("")
            } else if let background = session.background {
                heard = try await background.finish(samples)
            } else {
                heard = try await hear(Array(samples[offset...]), session)
            }
        } catch {
            guard self.session === session else { return }
            var record = record(of: session, samples: samples)
            record.fallback = error.localizedDescription
            save(record, session: session, samples: samples)
            reset(cancelTranscription: false)
            showMessage(error.localizedDescription, .danger)
            return
        }
        guard self.session === session else { return }
        guard !heard.text.isBlank || !session.drawings.isEmpty else {
            finishWithoutRemainder(session, samples: samples)
            return
        }
        var record = record(of: session, samples: samples)
        record.transcriptionTime = Self.seconds(since: started)
        let pieces = DictationPiece.arrange(
            heard, drawings: session.drawings, offset: Double(offset) / Double(DictationWire.sampleRate))
        await deliver(pieces, heard: heard, session: session, record: record, samples: samples)
    }

    private func deliver(
        _ pieces: [DictationPiece], heard: DictationTranscript, session: DictationSession,
        record: DictationRecord, samples: [Float]
    ) async {
        var record = record
        let live = session.inserter?.text ?? ""
        var context = DictationContext()
        if session.profile.rewrites {
            await session.contextTask?.value
            context = session.context
            if session.profile.usesClipboard { context.clipboard = clipboardContext(session.startedAt) }
        }
        let (outcome, written) = await processor.finish(
            pieces, profile: session.profile, context: context, library: library.library)
        guard self.session === session else { return }
        let destination = destination(for: session)
        let formatted = format(written, session: session, isPasted: destination.pastes)
        guard !formatted.isEmpty else {
            finishWithoutRemainder(session, samples: samples)
            return
        }
        let assembled = (live.isEmpty ? [] : [.text(live)]) + formatted
        record.transcript = (live.isEmpty ? "" : live + " ") + heard.text
        record.text = assembled.compactMap(\.text).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        record.segments = live.isEmpty ? heard.segments : []
        record.prompt = outcome.prompt
        record.rewriteTime = outcome.rewriteTime
        record.languageModel = outcome.languageModel
        record.fallback = outcome.fallback
        save(record, session: session, samples: samples)
        panel.close()
        if let receiver = session.receiver {
            session.receiver = nil
            reset(cancelTranscription: false)
            finished()
            receiver(record.text)
            explainFailedRewrite(outcome)
            return
        }
        guard destination.pastes else {
            copy(assembled)
            reset(cancelTranscription: false)
            finished()
            if options.showsCopiedNotice {
                showMessage(String(localized: "Copied to clipboard"), .success)
            }
            explainFailedRewrite(outcome)
            return
        }
        insert(
            pastable(formatted, session: session)[...], session: session,
            onDelivered: { [weak self] in
                guard let self, self.session === session else { return }
                if destination.copies { copy(assembled) }
                reset(cancelTranscription: false)
                finished()
                reportLostPhrases(session)
                explainFailedRewrite(outcome)
            },
            onFailed: { [weak self] in
                guard let self, self.session === session else { return }
                let isField = field != nil
                reset(cancelTranscription: false)
                if isField {
                    showMessage(String(localized: "Couldn't paste dictation into this app"), .danger)
                } else {
                    // Speech is hard to repeat word for word, so it is never just dropped.
                    copy(assembled)
                    showMessage(
                        String(localized: "Couldn't paste into this app, so your words are on the clipboard"),
                        .danger)
                }
            })
    }

    private func format(
        _ pieces: [DictationPiece], session: DictationSession, isPasted: Bool
    ) -> [DictationPiece] {
        var hasText = false
        return pieces.compactMap { piece in
            guard let text = piece.text else { return piece }
            // An edited selection is exact; anything else has to sit well next to its neighbours.
            guard !session.editsSelection else { return text.isEmpty ? nil : piece }
            let formatted =
                hasText
                ? DictationTextFormatter.format(text, context: nil, adaptCapitalization: false)
                : DictationTextFormatter.format(
                    text, context: isPasted ? insertionContext(session) : nil,
                    adaptCapitalization: adaptsCapitalization(session))
            guard !formatted.isEmpty else { return nil }
            defer { hasText = true }
            return .text(hasText ? " " + formatted : formatted)
        }
    }

    /// A terminal takes no pictures, but the agents that run in one open a path they are given.
    private func pastable(_ pieces: [DictationPiece], session: DictationSession) -> [DictationPiece] {
        guard !session.drawings.isEmpty else { return pieces }
        let bundleID = session.context.bundleID ?? session.target?.externalApp?.bundleIdentifier
        guard DictationAppCategory.terminal.matches(bundleID: bundleID, host: nil) else { return pieces }
        return [.text(DictationPiece.flattened(pieces, path: DictationPasteboard.temporaryPath))]
    }

    /// One after another, since a piece that didn't land must stop the ones behind it.
    private func insert(
        _ pieces: ArraySlice<DictationPiece>, session: DictationSession,
        onDelivered: @escaping @MainActor () -> Void, onFailed: @escaping @MainActor () -> Void
    ) {
        guard let piece = pieces.first else {
            onDelivered()
            return
        }
        let rest = pieces.dropFirst()
        let submits = session.submits && rest.isEmpty
        let isValid: @MainActor () -> Bool = { [weak self] in self?.session === session }
        let next: @MainActor () -> Void = { [weak self] in
            self?.insert(rest, session: session, onDelivered: onDelivered, onFailed: onFailed)
        }
        switch piece {
        case .text(let text):
            injector.deliver(
                InjectedText(text, isTyped: options.typesText, submits: submits), target: session.target,
                expectedKeyword: nil, keywordLength: 0, automaticGeneration: nil, isValid: isValid,
                onDelivered: next, onFailed: onFailed)
        case .drawing(let image):
            injector.deliver(
                png: image, target: session.target, submits: submits, isValid: isValid,
                onDelivered: next, onFailed: onFailed)
        }
    }

    private func copy(_ pieces: [DictationPiece]) {
        if pieces.contains(where: { $0.image != nil }) {
            copyDrawings(pieces)
        } else {
            copyText(pieces.compactMap(\.text).joined())
        }
    }

    private func finishWithoutRemainder(_ session: DictationSession, samples: [Float]) {
        let live = session.inserter?.text ?? ""
        let destination = destination(for: session)
        if !live.isEmpty {
            var record = record(of: session, samples: samples)
            record.transcript = live
            record.text = live.trimmingCharacters(in: .whitespacesAndNewlines)
            save(record, session: session, samples: samples)
        }
        reset(cancelTranscription: false)
        if live.isEmpty {
            showMessage(String(localized: "No speech was recorded"), .danger)
            return
        }
        finished()
        if destination.copies { copyText(live) }
        reportLostPhrases(session)
    }

    private func reportLostPhrases(_ session: DictationSession) {
        guard session.inserter?.deliveryFailed == true else { return }
        showMessage(String(localized: "Couldn't paste some dictation into this app"), .danger)
    }

    /// Said once: the words arrived anyway, and hearing about it every time would grate.
    private func explainFailedRewrite(_ outcome: DictationProcessor.Outcome) {
        guard let error = outcome.rewriteError, !hasExplainedRewriteFailure else { return }
        hasExplainedRewriteFailure = true
        showMessage(String(localized: "Dictated without rewriting. \(error)"), .danger)
    }

    /// A mic belongs to its field: the text goes in there, never to the clipboard.
    private func destination(for session: DictationSession) -> DictationDestination {
        guard field == nil else { return .paste }
        guard !session.isRequested else { return .copy }
        return switch session.profile.paste {
        case .inherit: settings.dictationDestination
        case .on: settings.dictationDestination.pastes ? settings.dictationDestination : .paste
        case .off: .copy
        }
    }

    private func insertionContext(_ session: DictationSession) -> DictationTextFormatter.Context? {
        if let inserter = session.inserter { return inserter.context() }
        return DictationInsertionContext.read(in: session.target)
    }

    private func adaptsCapitalization(_ session: DictationSession) -> Bool {
        session.profile.adaptsCapitalization(default: settings.dictationAdaptsCapitalization)
    }

    // MARK: History

    private func record(of session: DictationSession, samples: [Float]) -> DictationRecord {
        var record = DictationRecord()
        record.date = session.startedAt
        record.duration = Double(samples.count) / Double(DictationWire.sampleRate)
        record.profileID = session.profile.id
        record.profileName = session.profile.title
        record.applicationName = session.context.applicationName ?? session.target?.externalApp?.localizedName
        record.bundleID = session.context.bundleID ?? session.target?.externalApp?.bundleIdentifier
        record.voiceModel = (installedModel(for: session.profile) ?? settings.dictationModel).title
        return record
    }

    private func save(_ record: DictationRecord, session: DictationSession, samples: [Float]) {
        guard let history, options.textRetention != .none else { return }
        history.add(
            record, samples: options.audioRetention == .none ? [] : samples,
            drawings: session.drawings.map(\.image))
        history.prune(text: options.textRetention, audio: options.audioRetention)
    }

    private static func seconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    // MARK: Cancelling

    func cancel(in editor: any InjectableTextView) {
        guard let target = session?.target?.ownEditor, target === editor else { return }
        cancel()
    }

    /// Escape on a long recording asks first; a second press means it.
    func requestCancel() {
        guard let session, options.confirmsCancel, phase == .listening, !panel.state.asksToDiscard,
            Date.now.timeIntervalSince(session.startedAt) > Self.confirmsCancelAfter
        else {
            cancel()
            return
        }
        panel.state.asksToDiscard = true
        panel.refresh()
        discardTask?.cancel()
        discardTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.keepRecording()
        }
    }

    private func keepRecording() {
        discardTask?.cancel()
        panel.state.asksToDiscard = false
        panel.refresh()
    }

    private func togglePanelStyle() {
        library.update { $0.options.panelStyle = $0.options.panelStyle == .classic ? .mini : .classic }
        refreshPanel()
        // Live text is only worked out for the window that shows it.
        guard phase == .listening, let session, !session.isArmed else { return }
        session.background?.cancel()
        session.background = nil
        listen(session)
    }

    /// The window can lead to Settings and the history, which this feature doesn't own.
    func onOpen(settings: @escaping () -> Void, history: @escaping () -> Void) {
        panel.state.actions.openSettings = settings
        panel.state.actions.openHistory = history
    }

    func openSettings() { panel.state.actions.openSettings() }

    func cancel() {
        guard phase != .idle || !settings.dictationEnabled else { return }
        let pendingStart = startTask
        let previous = stopTask
        reset()
        stopTask = Task { [weak self] in
            await previous?.value
            await pendingStart?.value
            guard let self else { return }
            _ = await capture.stop()
            if !settings.dictationEnabled { await models.stop() }
        }
    }

    private func discardArmed() {
        if session?.isArmed == true { cancel() }
    }

    func prepareForTermination() {
        enableTask?.cancel()
        cancel()
        cueTask?.cancel()
        audioDucker.restoreImmediately()
        models.prepareForTermination()
    }

    private func reset(cancelTranscription: Bool = true) {
        session?.stopListening()
        session?.contextTask?.cancel()
        if session?.draws == true { sketcher?.cancel() }
        let receiver = session?.receiver
        session = nil
        if cancelTranscription { transcriptionTask?.cancel() }
        startTask = nil
        transcriptionTask = nil
        discardTask?.cancel()
        field = nil
        phase = .idle
        panel.state.phase = .idle
        panel.state.asksToDiscard = false
        panel.close()
        audioDucker.end()
        receiver?(nil)
    }

    // MARK: Showing what is going on

    /// Call after the modes or options change, since the panel may be on screen.
    func refreshPanel() {
        let library = library.library
        panel.state.mode = DictationDisplayState.Mode(session?.profile ?? library.activeProfile)
        panel.state.modes = library.profiles.map(DictationDisplayState.Mode.init)
        panel.state.usesContext =
            (session?.profile).map {
                $0.rewrites && ($0.usesApplication || $0.usesSelection || $0.usesClipboard)
            } ?? false
        panel.state.style = options.panelStyle
        panel.state.staysVisible = options.staysVisible && settings.dictationEnabled
        panel.refresh()
    }

    private func phaseChanged(from old: Phase) {
        if phase != old { updateStatus() }
    }

    private func updateStatus() {
        doneTask?.cancel()
        let new: Status =
            if session?.isArmed == true {
                .idle
            } else {
                switch phase {
                case .idle: .idle
                case .starting: .loading
                case .listening: .recording
                case .transcribing: .processing
                }
            }
        if status != new { status = new }
    }

    private func finished() {
        status = .done
        doneTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.status = .idle
        }
    }
}

/// Which editor a mic session belongs to, so only that field's button shows it running.
struct DictationField: Equatable {
    let editor: ObjectIdentifier
    var isTranscribing = false
}
