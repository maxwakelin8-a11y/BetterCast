import DictationCore
import SwiftUI

struct DictationModeEditorPanel: View {
    let isNew: Bool

    @Environment(\.settingsEditorDismiss) private var dismiss
    @Environment(DictationLibraryStore.self) private var store
    @State private var profile: DictationProfile
    @State private var sites: String
    @State private var showsIconPicker = false
    @State private var failed = false

    private static let symbols = [
        "text.bubble", "bubble.left.and.bubble.right", "waveform", "envelope", "note.text", "sparkles",
        "slider.horizontal.3", "doc.text", "pencil.and.outline", "book", "lightbulb", "brain",
        "list.bullet", "checklist", "curlybraces", "terminal", "hammer", "paintbrush", "megaphone",
        "briefcase", "person.crop.circle", "globe", "graduationcap", "heart", "star", "flag", "leaf",
        "bolt"
    ]

    init(profile: DictationProfile, isNew: Bool) {
        self.isNew = isNew
        _profile = State(initialValue: profile)
        _sites = State(initialValue: profile.sites.joined(separator: "\n"))
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsEditorHeader(
                title: isNew ? "New Mode" : "Edit \(profile.title)",
                subtitle: "How this mode writes your words."
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.dialogInset)
            .padding(.top, Theme.Spacing.dialogInset)

            Form {
                identity
                writing
                if profile.preset == .custom { examples }
                if profile.preset == .custom || profile.preset == .assistant { context }
                models
                places
                behaviour
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()
            HStack(spacing: Theme.Spacing.md) {
                if failed {
                    Text("Couldn't save this mode.")
                        .foregroundStyle(Theme.Colors.destructive)
                }
                Button("Cancel") { dismiss() }
                    .buttonStyle(.modalAction(.cancel))
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.modalAction(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(profile.preset == .custom && profile.instructions.isBlank)
            }
            .padding(Theme.Spacing.dialogInset)
        }
        .frame(width: Theme.Size.dictationModeEditor.width, height: Theme.Size.dictationModeEditor.height)
        .settingsEditorPanelSurface()
    }

    private var identity: some View {
        Section {
            TextField("Name", text: $profile.name, prompt: Text(profile.preset.title))
            LabeledContent("Icon") {
                Button {
                    showsIconPicker = true
                } label: {
                    SymbolImage(name: profile.symbol, size: 14)
                }
                .popover(isPresented: $showsIconPicker, arrowEdge: .bottom) {
                    SymbolPicker(selection: symbol, fallback: profile.preset.symbol, symbols: Self.symbols) {
                        showsIconPicker = false
                    }
                }
            }
            Picker(selection: preset) {
                ForEach(DictationProfile.Preset.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Kind")
                Text(profile.preset.summary)
            }
        }
    }

    @ViewBuilder
    private var writing: some View {
        if profile.preset == .message || profile.preset == .mail {
            Section {
                Picker("Tone", selection: $profile.tone) {
                    ForEach(DictationProfile.Tone.allCases) { Text($0.title).tag($0) }
                }
                if profile.preset == .message {
                    Picker(selection: $profile.polish) {
                        ForEach(DictationProfile.Polish.allCases) { Text($0.title).tag($0) }
                    } label: {
                        Text("Polish")
                        Text(profile.polish.summary)
                    }
                }
            }
        }
        if profile.preset != .voiceToText {
            Section {
                TextEditor(text: $profile.instructions)
                    .font(.body)
                    .settingsEditorTextArea(height: Theme.Size.editorTextHeight)
                    .accessibilityLabel("Instructions")
            } header: {
                Text(profile.preset == .custom ? "Instructions" : "Extra instructions")
            } footer: {
                Text(
                    profile.preset == .custom
                        ? "Say how your words should be written, for example “Turn this into a bulleted list”."
                        : "Optional. Anything this mode should always or never do."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .disabled(!profile.rewrites)
        }
    }

    private var examples: some View {
        Section {
            ForEach($profile.examples) { $example in
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    HStack {
                        Text("What you say")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            profile.examples.removeAll { $0.id == example.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove this example")
                    }
                    TextField("What you say", text: $example.input, axis: .vertical)
                        .labelsHidden()
                        .lineLimit(1...4)
                    Text("What it should write")
                        .foregroundStyle(.secondary)
                    TextField("What it should write", text: $example.output, axis: .vertical)
                        .labelsHidden()
                        .lineLimit(1...6)
                }
            }
            Button("Add Example") { profile.examples.append(DictationProfile.Example()) }
        } header: {
            Text("Examples")
        } footer: {
            Text("Small models copy examples better than they follow rules. Two or three are plenty.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var context: some View {
        Section {
            Toggle(isOn: $profile.usesApplication) {
                Text("App")
                Text("The app's name, its window and the text around the cursor.")
            }
            Toggle("Selected text", isOn: $profile.usesSelection)
            Toggle(isOn: $profile.usesClipboard) {
                Text("Copied text")
                Text("Only what you copied just before or while dictating.")
            }
        } header: {
            Text("What it can see")
        } footer: {
            Text("Stays on this Mac unless you pick an online language model below.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var models: some View {
        Section {
            Picker("Voice model", selection: $profile.voiceModel) {
                Text("Default").tag(DictationModel?.none)
                Divider()
                ForEach(DictationModel.allCases) { Text($0.title).tag(Optional($0)) }
            }
            if profile.rewrites {
                AIModelSelectionRows(
                    selection: profile.languageModel,
                    inheritedTitle: String(localized: "Built into macOS"),
                    select: { profile.languageModel = $0 },
                    modelLabel: {
                        Text("Language model")
                        Text(languageModelNote)
                    },
                    effortLabel: { Text("Reasoning effort") })
            }
            Toggle(isOn: $profile.showsLiveText) {
                Text("Show text while you talk")
            }
        } header: {
            Text("Models")
        }
    }

    private var languageModelNote: String {
        if profile.languageModel == nil, let message = AppleIntelligenceProvider.status().message {
            return message
        }
        return String(localized: "Rewrites the transcript. Add more in the AI settings.")
    }

    private var places: some View {
        Section {
            ForEach(DictationAppCategory.allCases) { category in
                Toggle(category.title, isOn: includes(category))
                    .toggleStyle(.checkbox)
            }
            DisabledApplicationsList(bundleIDs: $profile.applications) { "Remove \($0)" }
            LabeledContent {
                TextField(
                    "Websites", text: $sites, prompt: Text(verbatim: "docs.google.com"), axis: .vertical
                )
                .labelsHidden()
                .lineLimit(1...5)
            } label: {
                Text("Websites")
                Text("One per line.")
            }
        } header: {
            Text("Use automatically in")
        } footer: {
            Text("Each app, kind of app or website belongs to one mode, so choosing it here moves it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var behaviour: some View {
        Section {
            Picker("Other sound while recording", selection: $profile.backgroundAudio) {
                Text("Default").tag(DictationBackgroundAudio?.none)
                Divider()
                ForEach(DictationBackgroundAudio.allCases) { Text($0.title).tag(Optional($0)) }
            }
            Picker("Adapt capitalization", selection: $profile.capitalizesInsert) {
                Text("Default").tag(Bool?.none)
                Text("On").tag(Optional(true))
                Text("Off").tag(Optional(false))
            }
            Picker("Paste when finished", selection: $profile.paste) {
                ForEach(DictationProfile.Paste.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Behavior")
        }
    }

    private var symbol: Binding<String?> {
        Binding(
            get: { profile.symbol == profile.preset.symbol ? nil : profile.symbol },
            set: { profile.symbol = $0 ?? profile.preset.symbol })
    }

    private var preset: Binding<DictationProfile.Preset> {
        Binding(
            get: { profile.preset },
            set: { profile.change(to: $0) })
    }

    private func includes(_ category: DictationAppCategory) -> Binding<Bool> {
        Binding(
            get: { profile.categories.contains(category) },
            set: { included in
                profile.categories.removeAll { $0 == category }
                if included { profile.categories.append(category) }
            })
    }

    private func save() {
        var saved = profile
        saved.examples.removeAll { !$0.isComplete }
        saved.sites = DictationSite.list(sites)
        if store.update({ $0.save(saved) }) { dismiss() } else { failed = true }
    }
}
