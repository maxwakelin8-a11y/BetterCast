import AVFoundation
import AppKit
import DictationCore
import SwiftUI

struct DictationSettingsView: View {
    @Environment(DictationCoordinator.self) private var coordinator
    @Environment(MainAppLink.self) private var mainApp
    @Environment(AppSettings.self) private var settings
    @Environment(DictationLibraryStore.self) private var store
    @Environment(HotKeyManager.self) private var hotKeys
    @State private var microphones: [AVCaptureDevice] = []
    @State private var modelSize: Int64?
    @State private var microphoneAccess = Permissions.microphoneAccess()
    var body: some View {
        @Bindable var settings = settings
        return Form {
            Section {
                Toggle(isOn: enabledBinding) {
                    SettingsFeatureToggleLabel(
                        anchor: .dictationDictation, title: "Enable Dictation",
                        subtitle: "Transcribe speech on your Mac with a local model.")
                }
                if microphoneAccess != .authorized {
                    HStack(alignment: .center, spacing: Theme.Spacing.lg) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .frame(width: SettingsListMetrics.iconSize)
                        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                            Text("Microphone access required")
                                .foregroundStyle(.orange)
                            Text("Needed to record your dictation.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: Theme.Spacing.lg)
                        Button(
                            microphoneAccess == .notDetermined
                                ? "Grant Access…" : "Open System Settings"
                        ) {
                            if microphoneAccess == .notDetermined {
                                Task {
                                    _ = await Permissions.requestMicrophoneAccess()
                                    microphoneAccess = Permissions.microphoneAccess()
                                }
                            } else {
                                Permissions.openMicrophoneSettings()
                            }
                        }
                    }
                }
            }
            .settingsAnchor(.dictationDictation)

            if settings.dictationEnabled {
                Section {
                    Picker(selection: $settings.dictationMode) {
                        ForEach(DictationMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    } label: {
                        SettingsRowTitle(.dictationCommands, "Shortcut behavior")
                    }
                    HStack {
                        SettingsRowTitle(.dictationCommands, "Shortcut")
                        Spacer()
                        ShortcutRecorder(action: .dictation)
                    }
                    let issue = coordinator.holdShortcutIssue
                    if settings.dictationMode == .pushToTalk {
                        Text(issue ?? Self.holdHint)
                            .font(.caption)
                            .foregroundStyle(issue == nil ? Color.secondary : Color.orange)
                    }
                    if usesGlobe, Permissions.globeKeyOpensSomething {
                        LabeledContent {
                            Button("Keyboard Settings…") { Permissions.openKeyboardSettings() }
                        } label: {
                            Text("macOS uses the Globe key too")
                                .foregroundStyle(.orange)
                            Text("Set “Press Globe key to” to “Do Nothing” so it only starts dictation.")
                        }
                    }
                    Picker(selection: store.option(\.mouseButton)) {
                        Text("None").tag(Int?.none)
                        Divider()
                        ForEach(DictationMouseMonitor.buttons, id: \.self) { button in
                            Text(button == 2 ? "Middle button" : "Button \(button + 1)").tag(
                                Int?.some(button))
                        }
                    } label: {
                        SettingsRowTitle(.dictationCommands, "Mouse button")
                        Text("Click to start and finish, or hold it to talk. Other apps no longer see it.")
                    }
                    Toggle(isOn: store.option(\.drawsOnScreen)) {
                        SettingsRowTitle(.dictationCommands, "Draw while dictating")
                        Text("Hold Left Shift and move the pointer to add a marked-up screenshot.")
                    }
                    HStack {
                        SettingsRowTitle(.dictationCommands, "Draw on Screen shortcut")
                        Spacer()
                        ShortcutRecorder(action: .command(.drawOnScreen))
                    }
                    HStack {
                        SettingsRowTitle(.dictationCommands, "Paste Last Dictation shortcut")
                        Spacer()
                        ShortcutRecorder(action: .command(.pasteLastDictation))
                    }
                    Toggle(isOn: store.option(\.confirmsCancel)) {
                        SettingsRowTitle(.dictationCommands, "Ask before discarding")
                        Text("Only for recordings longer than 30 seconds.")
                    }
                } header: {
                    SettingsSectionHeader(.dictationCommands)
                }

                DictationModesSection()
                DictationVocabularySection()

                Section {
                    Picker(selection: $settings.dictationModel) {
                        ForEach(DictationModel.allCases) { model in
                            Text(model.title).tag(model)
                        }
                    } label: {
                        SettingsRowTitle(.dictationModel, "Voice model")
                        Text(settings.dictationModel.summary)
                    }

                    let installed = models.isInstalled(settings.dictationModel)
                    let downloading = models.downloading == settings.dictationModel
                    if downloading {
                        DownloadProgressView(models: models) { mainApp.send(.cancelDictationDownload) }
                    } else {
                        LabeledContent {
                            if installed {
                                Button("Remove") { removeModel(settings.dictationModel) }
                                    .disabled(
                                        models.transcribing || models.removing != nil)
                            } else {
                                Button("Download") { downloadModel(settings.dictationModel) }
                                    .disabled(
                                        models.downloading != nil
                                            || models.removing == settings.dictationModel)
                            }
                        } label: {
                            Text(
                                installed
                                    ? LocalizedStringResource(
                                        "dictation-model-installed", defaultValue: "Installed")
                                    : "Not installed")
                            Text(modelDescription)
                        }
                    }
                } header: {
                    SettingsSectionHeader(.dictationModel)
                }

                Section {
                    Picker(selection: $settings.dictationIdleRelease) {
                        ForEach(DictationIdleRelease.allCases) { option in
                            Text(option.title(locale: .current)).tag(option)
                        }
                    } label: {
                        SettingsRowTitle(.dictationMemory, "Release model from memory")
                    }
                } header: {
                    SettingsSectionHeader(.dictationMemory)
                } footer: {
                    Text("Releasing it when idle frees memory. The next dictation takes a moment longer.")
                }

                DictationAudioSection(microphones: microphones)
                DictationCleanupSection()
                DictationOutputSection()
                DictationWindowSection()
                DictationHistorySection()
                DictationIntegrationsSection()
            }
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.dictation)
        .onAppear {
            microphoneAccess = Permissions.microphoneAccess()
            if settings.dictationEnabled { microphones = DictationCapture.microphones }
        }
        .onChange(of: settings.dictationEnabled) { _, enabled in
            if enabled { microphones = DictationCapture.microphones }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification)
            {
                microphoneAccess = Permissions.microphoneAccess()
                if settings.dictationEnabled { microphones = DictationCapture.microphones }
            }
        }
        .task(id: settings.dictationEnabled ? settings.dictationModel : nil) {
            modelSize = nil
            guard settings.dictationEnabled else { return }
            mainApp.send(.refreshDictationModels)
            await refreshModelSize(settings.dictationModel)
        }
        .onChange(of: models.installed) {
            Task { await refreshModelSize(settings.dictationModel) }
        }
    }

    /// Downloads, removals and the helper run in the main app, which reports their state here.
    private var models: MainAppStatus.DictationModels { mainApp.status.dictationModels }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.dictationEnabled },
            set: { coordinator.setEnabled($0) })
    }

    private var usesGlobe: Bool {
        switch hotKeys.binding(for: .dictation) {
        case .globe, .doubleGlobe: true
        default: false
        }
    }

    private static let holdHint = String(
        localized: """
            Hold it to talk and let go to finish. Double-tap it to keep recording hands-free until \
            the next tap; for a key combination, one quick tap does that.
            """)

    private var modelDescription: String {
        let approximate = Int64(settings.dictationModel.approximateInstalledMegabytes) * 1_000_000
        return modelSize.map {
            String(localized: "\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) on disk")
        } ?? String(localized: "About \(approximate.formatted(.byteCount(style: .file))) on disk")
    }

    private struct DownloadProgressView: View {
        let models: MainAppStatus.DictationModels
        let cancel: () -> Void

        var body: some View {
            let progress = models.downloadProgress
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                LabeledContent {
                    Button("Cancel", action: cancel)
                } label: {
                    Text(title)
                }
                if let progress, progress.total > 0 {
                    ProgressView(value: Double(progress.received), total: Double(progress.total))
                        .tint(.accentColor)
                        .accessibilityLabel("Model download progress")
                    HStack {
                        let received = progress.received.formatted(.byteCount(style: .file))
                        let total = progress.total.formatted(.byteCount(style: .file))
                        Text("\(received) of \(total)")
                        Spacer()
                        Text(
                            Double(progress.received) / Double(progress.total),
                            format: .percent.precision(.fractionLength(0)))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Preparing model download")
                }
            }
        }

        private var title: String {
            guard let progress = models.downloadProgress else {
                return String(localized: "Preparing download…")
            }
            return progress.total > 0 && progress.received >= progress.total
                ? String(localized: "Finishing download…") : String(localized: "Downloading model…")
        }
    }

    private func refreshModelSize(_ model: DictationModel) async {
        let size = await coordinator.models.installedSize(model)
        if !Task.isCancelled, settings.dictationModel == model { modelSize = size }
    }

    private func downloadModel(_ model: DictationModel) {
        mainApp.send(.downloadDictationModel(model))
    }

    private func removeModel(_ model: DictationModel) {
        mainApp.send(.removeDictationModel(model))
    }
}
