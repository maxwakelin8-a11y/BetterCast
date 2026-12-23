import SwiftUI
import UniformTypeIdentifiers

struct DictationVocabularySection: View {
    @Environment(DictationLibraryStore.self) private var store
    @State private var query = ""
    @State private var spoken = ""
    @State private var written = ""
    @State private var importing = false
    @State private var exporting: DictationVocabularyFile?
    @State private var notice: String?

    private static let filtersFrom = 8

    private var entries: [DictationVocabularyEntry] { store.library.vocabulary }

    private var visible: [DictationVocabularyEntry] {
        guard !query.isBlank, entries.count >= Self.filtersFrom else { return entries }
        return entries.filter {
            $0.written.localizedStandardContains(query) || $0.spoken.localizedStandardContains(query)
        }
    }

    var body: some View {
        Section {
            HStack(spacing: Theme.Spacing.md) {
                TextField("Word", text: $written, prompt: Text("Word or name"))
                TextField("Heard as", text: $spoken, prompt: Text("When I say (optional)"))
                Button("Add", action: add)
                    .disabled(written.isBlank)
            }
            .labelsHidden()
            .onSubmit(add)
            if entries.count >= Self.filtersFrom {
                SettingsFilterField(prompt: "Filter words", query: $query)
            }
            ForEach(visible) { entry in
                LabeledContent {
                    Button {
                        store.update { $0.vocabulary.removeAll { $0.id == entry.id } }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(entry.written)")
                } label: {
                    if entry.isReplacement {
                        Text(verbatim: "\(entry.spoken) → \(entry.written)")
                    } else {
                        Text(entry.written)
                    }
                }
            }
            HStack {
                Button("Import CSV…") { importing = true }
                Button("Export CSV…") { exporting = DictationVocabularyFile(entries: entries) }
                    .disabled(entries.isEmpty)
                Spacer()
                if let notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            SettingsSectionHeader(.dictationVocabulary)
        } footer: {
            Text(
                """
                A word on its own fixes near misses, such as names. A replacement swaps what you say \
                for what it should write, so “my email” can become your address.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .fileImporter(
            isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText],
            onCompletion: load
        )
        .fileExporter(
            isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } }),
            document: exporting, contentType: .commaSeparatedText,
            defaultFilename: String(localized: "Vocabulary")
        ) { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
        }
    }

    private func add() {
        guard !written.isBlank else { return }
        let entry = DictationVocabularyEntry(
            spoken: spoken.trimmingCharacters(in: .whitespacesAndNewlines),
            written: written.trimmingCharacters(in: .whitespacesAndNewlines))
        merge([entry])
        spoken = ""
        written = ""
    }

    private func load(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            merge(DictationVocabulary.entries(csv: try String(contentsOf: url, encoding: .utf8)))
        } catch {
            notice = error.localizedDescription
        }
    }

    private func merge(_ new: [DictationVocabularyEntry]) {
        let count = entries.count
        store.update { $0.vocabulary = DictationVocabulary.merging(new, into: $0.vocabulary) }
        let added = entries.count - count
        notice = added == 0 ? String(localized: "Already in the list") : String(localized: "Added \(added)")
    }
}

private struct DictationVocabularyFile: FileDocument {
    static let readableContentTypes = [UTType.commaSeparatedText]
    let text: String

    init(entries: [DictationVocabularyEntry]) {
        text = DictationVocabulary.csv(entries)
    }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
