import SwiftUI

struct DictationHistoryView: View {
    @Bindable var history: DictationHistoryCoordinator

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: Theme.Size.dictationHistorySidebar)
            Divider().ignoresSafeArea()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(DictationHistoryCoordinator.canTranscribe)
            if !files.isEmpty { history.transcribe(files) }
            return !files.isEmpty
        }
    }

    private var sidebar: some View {
        VStack(spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.sm) {
                TextField("Search", text: $history.query, prompt: Text("Search"))
                    .textFieldStyle(.roundedBorder)
                Button("Transcribe File…", systemImage: "waveform.badge.plus", action: history.chooseFiles)
                    .labelStyle(.iconOnly)
                    .help("Transcribe File…")
            }
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.top, Theme.Spacing.md)
            ForEach(history.jobs) { DictationJobRow(job: $0, cancel: history.cancel) }
                .padding(.horizontal, Theme.Spacing.xl)
            list
            statistics
        }
    }

    private var list: some View {
        List(selection: $history.selection) {
            ForEach(DictationDay.grouping(history.visible)) { day in
                Section {
                    ForEach(day.records) { DictationHistoryRow(record: $0) }
                } header: {
                    Text(Self.title(of: day.day))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: UUID.self) { ids in
            Button("Copy") { history.copy(ids) }
            Button("Delete", role: .destructive) { history.delete(ids) }
        }
        .onDeleteCommand { history.delete(history.selection) }
        .onCopyCommand {
            history.copy(history.selection)
            return []
        }
        .overlay {
            if history.visible.isEmpty {
                if history.query.isBlank {
                    ContentUnavailableView(
                        "No dictations yet", systemImage: "waveform",
                        description: Text("What you dictate is kept here, on this Mac only."))
                } else {
                    ContentUnavailableView.search(text: history.query)
                }
            }
        }
    }

    @ViewBuilder
    private var statistics: some View {
        let numbers = DictationStatistics(history.store.records)
        if numbers.words > 0 {
            Text(
                "\(numbers.words) words · \(numbers.wordsPerMinute) a minute · \(numbers.minutesSaved) min saved"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .help("Time saved compared with typing 40 words a minute")
            .padding(.bottom, Theme.Spacing.lg)
        }
    }

    @ViewBuilder
    private var detail: some View {
        let selected = history.store.records.filter { history.selection.contains($0.id) }
        if let record = selected.first, selected.count == 1 {
            DictationHistoryDetailView(record: record, history: history).id(record.id)
        } else if selected.isEmpty {
            ContentUnavailableView("Nothing selected", systemImage: "text.quote")
        } else {
            ContentUnavailableView {
                Label("\(selected.count) selected", systemImage: "checklist")
            } actions: {
                Button("Copy") { history.copy(history.selection) }
                Button("Delete", role: .destructive) { history.delete(history.selection) }
            }
        }
    }

    private static func title(of day: Date) -> String {
        let style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        if Calendar.current.isDateInToday(day) { return String(localized: "Today") }
        if Calendar.current.isDateInYesterday(day) { return String(localized: "Yesterday") }
        return day.formatted(style)
    }
}

private struct DictationHistoryRow: View {
    let record: DictationRecord

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            Text(record.text.isBlank ? String(localized: "No words") : record.text)
                .lineLimit(2)
                .foregroundStyle(record.text.isBlank ? .secondary : .primary)
            HStack(spacing: Theme.Spacing.xs) {
                Text(record.date, format: .dateTime.hour().minute())
                Text(verbatim: "·")
                Text(record.fileName ?? record.applicationName ?? record.profileName).lineLimit(1)
                Spacer(minLength: 0)
                if !record.drawings.isEmpty { Image(systemName: "scribble.variable") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, Theme.Spacing.xxs)
    }
}

private struct DictationJobRow: View {
    let job: DictationHistoryCoordinator.Job
    let cancel: (DictationHistoryCoordinator.Job) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text(job.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button("Cancel", systemImage: "xmark.circle.fill") { cancel(job) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: job.progress)
                .accessibilityLabel("Transcribing \(job.name)")
        }
        .font(.caption)
    }
}
