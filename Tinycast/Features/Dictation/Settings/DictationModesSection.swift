import SwiftUI

struct DictationModesSection: View {
    @Environment(DictationLibraryStore.self) private var store
    @State private var editing: DictationProfile?
    @State private var pendingDeletion: DictationProfile?

    private var library: DictationLibrary { store.library }

    var body: some View {
        Section {
            if !store.isAvailable {
                Label(
                    "The modes file couldn't be read, so changes here won't be saved.",
                    systemImage: "xmark.octagon"
                )
                .foregroundStyle(.orange)
            }
            ForEach(library.profiles) { profile in
                DictationModeRow(
                    profile: profile, isActive: profile.id == library.activeProfileID,
                    onEdit: { editing = profile }, onDelete: { pendingDeletion = profile })
            }
            Button("Add Mode…") {
                editing = DictationProfile(name: "", preset: .message)
            }
            Toggle(isOn: store.option(\.switchesModeByApp)) {
                SettingsRowTitle(.dictationModes, "Switch modes by app")
                Text("Use a mode's apps and websites to pick it. Anywhere else uses the active mode.")
            }
        } header: {
            SettingsSectionHeader(.dictationModes)
        } footer: {
            Text("A mode decides how your words are written. Its shortcut starts recording in it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .settingsEditorPanel(item: $editing) { profile in
            DictationModeEditorPanel(profile: profile, isNew: library.profile(id: profile.id) == nil)
        }
        .confirmationDialog(
            pendingDeletion.map { String(localized: "Delete “\($0.title)”?") } ?? "",
            isPresented: Binding(
                get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { profile in
            Button("Delete", role: .destructive) { store.update { $0.remove(profile.id) } }
        } message: { _ in
            Text("Past dictations stay in your history.")
        }
    }
}

private struct DictationModeRow: View {
    let profile: DictationProfile
    let isActive: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(DictationLibraryStore.self) private var store
    @Environment(AppIndex.self) private var appIndex

    var body: some View {
        SettingsRow(title: profile.title, subtitle: subtitle) {
            Button {
                store.update { $0.activeProfileID = profile.id }
            } label: {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .buttonStyle(.plain)
            .help("Use this mode")
            .accessibilityLabel("Use \(profile.title)")
            .accessibilityAddTraits(isActive ? .isSelected : [])
            SymbolImage(name: profile.symbol, size: 14)
                .frame(width: Theme.Size.settingsRowIcon)
        } trailing: {
            ShortcutRecorder(action: .dictationMode(id: profile.id))
            Button(action: onEdit) {
                Image(systemName: "pencil")
            }
            .buttonStyle(.plain)
            .help("Edit \(profile.title)")
            .accessibilityLabel("Edit \(profile.title)")
            menu
        }
    }

    private var menu: some View {
        let profiles = store.library.profiles
        return Menu {
            Button("Duplicate", systemImage: "plus.square.on.square") {
                store.update { $0.duplicate(profile.id) }
            }
            Button("Move Up", systemImage: "arrow.up") { store.update { $0.move(profile.id, by: -1) } }
                .disabled(profiles.first?.id == profile.id)
            Button("Move Down", systemImage: "arrow.down") { store.update { $0.move(profile.id, by: 1) } }
                .disabled(profiles.last?.id == profile.id)
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive, action: onDelete)
                .disabled(profiles.count == 1)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More for \(profile.title)")
    }

    private var subtitle: String {
        let places =
            profile.categories.map(\.title)
            + profile.applications.map { AppPresentation.resolve(bundleID: $0, in: appIndex).name }
            + profile.sites
        return ([profile.preset.title] + places).joined(separator: " · ")
    }
}

extension DictationLibraryStore {
    func option<Value: Sendable>(
        _ path: WritableKeyPath<DictationOptions, Value> & Sendable
    ) -> Binding<Value> {
        Binding(
            get: { self.library.options[keyPath: path] },
            set: { value in self.update { $0.options[keyPath: path] = value } })
    }
}
