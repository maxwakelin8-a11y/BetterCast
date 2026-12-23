import AppKit
import DictationCore
import UniformTypeIdentifiers

/// The History window, and the two jobs it can start: transcribing a file and doing one over.
@MainActor
@Observable
final class DictationHistoryCoordinator {
    struct Job: Identifiable, Equatable {
        let id = UUID()
        let name: String
        var progress = 0.0
    }

    /// An hour of audio; a longer file is transcribed whole but not copied into the history.
    private static let longestKept = DictationWire.sampleRate * 3600

    let store: DictationHistoryStore
    private(set) var jobs: [Job] = []
    /// Entries being processed again.
    private(set) var reworking: Set<UUID> = []
    var selection: Set<UUID> = []
    var query = ""

    @ObservationIgnored private let dictation: DictationCoordinator
    @ObservationIgnored private let activation: ActivationPolicy?
    @ObservationIgnored private let copyText: (String) -> Void
    @ObservationIgnored private let showMessage: (String, DialogTone) -> Void
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var menuBar: DictationMenuBarController?
    @ObservationIgnored private lazy var window = AppWindowController(
        title: String(localized: "Dictation History"), contentSize: Theme.Size.dictationHistoryWindow,
        minimumSize: Theme.Size.dictationHistoryWindowMinimum, resizable: true,
        autosaveName: "DictationHistoryWindow", activation: activation)

    init(
        store: DictationHistoryStore, dictation: DictationCoordinator, activation: ActivationPolicy?,
        copyText: @escaping (String) -> Void = { Paster.copyPlainText($0) },
        showMessage: @escaping (String, DialogTone) -> Void
    ) {
        self.store = store
        self.dictation = dictation
        self.activation = activation
        self.copyText = copyText
        self.showMessage = showMessage
    }

    var modes: [DictationProfile] { dictation.library.library.profiles }

    var visible: [DictationRecord] {
        query.isBlank ? store.records : store.records.filter { $0.matches(query) }
    }

    func show() {
        if selection.isEmpty, let latest = store.records.first { selection = [latest.id] }
        window.show { DictationHistoryView(history: self) }
    }

    func setMenuBarItem(visible: Bool, settings: AppSettings) {
        guard visible != (menuBar != nil) else { return }
        menuBar?.remove()
        menuBar =
            visible
            ? DictationMenuBarController(dictation: dictation, history: self, settings: settings) : nil
    }

    func showStatusInMenuBar() { menuBar?.showStatus() }

    func focusExisting() -> Bool { window.focus() }

    // MARK: Entries

    func copy(_ ids: Set<UUID>) {
        let texts = store.records.filter { ids.contains($0.id) }.reversed().map(\.text)
        guard !texts.isEmpty else { return }
        copyText(texts.joined(separator: "\n\n"))
    }

    func delete(_ ids: Set<UUID>) {
        store.delete(ids)
        selection.subtract(ids)
    }

    func reveal(_ record: DictationRecord) {
        let audio = store.audioURL(for: record)
        NSWorkspace.shared.activateFileViewerSelecting([audio ?? store.folder(for: record.id)])
    }

    /// Runs the kept audio through another mode, or the kept words when the audio is gone.
    func process(_ record: DictationRecord, with mode: DictationProfile) {
        guard !reworking.contains(record.id) else { return }
        reworking.insert(record.id)
        tasks[record.id] = Task { [weak self] in
            await self?.rework(record, with: mode)
            self?.reworking.remove(record.id)
            self?.tasks[record.id] = nil
        }
    }

    private func rework(_ record: DictationRecord, with mode: DictationProfile) async {
        var new = record
        do {
            if let url = store.audioURL(for: record), let model = dictation.installedModel(for: mode) {
                await store.drain()
                let started = Date.now
                let file = try await DictationAudioFile.open(url)
                let heard = try await dictation.processor.transcribe(
                    file: file, model: model, options: dictation.library.library.options, onProgress: { _ in }
                )
                new.transcript = heard.transcript.text
                new.segments = heard.transcript.segments
                new.voiceModel = model.title
                new.transcriptionTime = Date.now.timeIntervalSince(started)
            }
            guard !Task.isCancelled else { return }
            await finish(&new, with: mode)
            guard !Task.isCancelled, store.record(id: record.id) != nil else { return }
            store.update(new)
        } catch {
            guard !Task.isCancelled else { return }
            showMessage(error.localizedDescription, .danger)
        }
    }

    private func finish(_ record: inout DictationRecord, with mode: DictationProfile) async {
        var context = DictationContext()
        context.applicationName = record.applicationName
        context.bundleID = record.bundleID
        let outcome = await dictation.processor.finish(
            record.transcript, profile: mode, context: context, library: dictation.library.library)
        record.text = outcome.text.trimmingCharacters(in: .whitespacesAndNewlines)
        record.prompt = outcome.prompt
        record.rewriteTime = outcome.rewriteTime
        record.languageModel = outcome.languageModel
        record.fallback = outcome.fallback
        record.profileID = mode.id
        record.profileName = mode.title
    }

    // MARK: Files

    static func canTranscribe(_ url: URL) -> Bool {
        guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .audiovisualContent)
    }

    func chooseFiles() {
        guard isReady() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audiovisualContent]
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Transcribe")
        activation?.windowWillOpen()
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        transcribe(panel.urls)
    }

    func transcribe(_ urls: [URL]) {
        guard isReady() else { return }
        show()
        for url in urls { start(url) }
    }

    func cancel(_ job: Job) {
        tasks[job.id]?.cancel()
    }

    private func isReady() -> Bool {
        guard dictation.isEnabled, dictation.hasModel else {
            showMessage(String(localized: "Turn on dictation and download a voice model first"), .danger)
            return false
        }
        return true
    }

    private func start(_ url: URL) {
        let job = Job(name: url.lastPathComponent)
        jobs.append(job)
        tasks[job.id] = Task { [weak self] in
            do {
                try await self?.transcribe(url, job: job)
            } catch {
                if !Task.isCancelled { self?.showMessage(error.localizedDescription, .danger) }
            }
            self?.jobs.removeAll { $0.id == job.id }
            self?.tasks[job.id] = nil
        }
    }

    private func report(_ progress: Double, for job: Job?) {
        guard let index = jobs.firstIndex(where: { $0.id == job?.id }) else { return }
        jobs[index].progress = progress
    }

    /// Returns the finished entry, which is also kept unless the person keeps no history.
    @discardableResult
    func transcribe(
        _ url: URL, job: Job? = nil, mode: DictationProfile? = nil
    ) async throws -> DictationRecord {
        let library = dictation.library.library
        let mode = mode ?? library.activeProfile
        let model = dictation.installedModel(for: mode) ?? .cohere
        let started = Date.now
        let file = try await DictationAudioFile.open(url)
        let keepsAudio =
            library.options.audioRetention != .none
            && file.duration * Double(DictationWire.sampleRate) <= Double(Self.longestKept)
        var samples: [Float] = []
        let keep: @MainActor ([Float]) -> Void = { if keepsAudio { samples += $0 } }
        let report: @MainActor (Double) -> Void = { [weak self] in self?.report($0, for: job) }
        let heard = try await dictation.processor.transcribe(
            file: file, model: model, options: library.options, keep: keep, onProgress: report)
        try Task.checkCancellation()
        var record = DictationRecord()
        record.source = .file
        record.fileName = url.lastPathComponent
        record.duration = heard.duration
        record.voiceModel = model.title
        record.transcript = heard.transcript.text
        record.segments = heard.transcript.segments
        record.transcriptionTime = Date.now.timeIntervalSince(started)
        await finish(&record, with: mode)
        try Task.checkCancellation()
        if library.options.textRetention != .none {
            store.add(record, samples: samples)
            if job != nil { selection = [record.id] }
        } else if job != nil {
            copyText(record.text)
            showMessage(String(localized: "Copied to clipboard"), .success)
        }
        return record
    }
}
