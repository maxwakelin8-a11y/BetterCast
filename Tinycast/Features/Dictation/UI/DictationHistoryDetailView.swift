import DictationCore
import SwiftUI

struct DictationHistoryDetailView: View {
    let record: DictationRecord
    let history: DictationHistoryCoordinator
    @State private var player = DictationPlayer()
    @State private var version = Version.formatted
    @State private var showsPrompt = false

    private enum Version: CaseIterable {
        case formatted, raw, segments

        var title: LocalizedStringKey {
            switch self {
            case .formatted: "Formatted"
            case .raw: "Raw"
            case .segments: "Segments"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            header
            if record.hasAudio { playback }
            Picker("Version", selection: $version) {
                ForEach(Version.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                    words
                    drawings
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            details
        }
        .padding(Theme.Spacing.xxl)
        .task(id: record.hasAudio) { await player.load(history.store.audioURL(for: record)) }
        .onDisappear { player.stop() }
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(record.fileName ?? record.applicationName ?? String(localized: "Dictation"))
                    .font(.headline)
                Text(record.date, format: .dateTime.weekday().day().month().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.Spacing.md)
            if history.reworking.contains(record.id) { ProgressView().controlSize(.small) }
            Menu("Process Again", systemImage: "arrow.clockwise") {
                ForEach(history.modes) { mode in
                    Button(mode.title, systemImage: mode.symbol) { history.process(record, with: mode) }
                }
            }
            .fixedSize()
            .disabled(history.reworking.contains(record.id))
            Button("Copy", systemImage: "doc.on.doc") { history.copy([record.id]) }
            Button("Show in Finder", systemImage: "folder") { history.reveal(record) }
            Button("Delete", systemImage: "trash", role: .destructive) { history.delete([record.id]) }
        }
        .labelStyle(.iconOnly)
    }

    private var playback: some View {
        HStack(spacing: Theme.Spacing.lg) {
            Button(
                player.isPlaying ? "Pause" : "Play",
                systemImage: player.isPlaying ? "pause.fill" : "play.fill", action: player.toggle
            )
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            GeometryReader { area in
                HStack(alignment: .center, spacing: 1) {
                    ForEach(player.bars.indices, id: \.self) { index in
                        let isPast = Double(index) / Double(player.bars.count) < progress
                        Capsule()
                            .fill(isPast ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                            .frame(height: max(2, area.size.height * CGFloat(player.bars[index])))
                    }
                }
                .frame(width: area.size.width, height: area.size.height)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged {
                        player.seek(to: player.duration * $0.location.x / max(1, area.size.width))
                    })
            }
            .frame(height: Theme.Size.dictationHistoryWave)
            .accessibilityElement()
            .accessibilityLabel("Recording")
            Text(verbatim: "\(Self.clock(player.time)) / \(Self.clock(player.duration))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private var progress: Double { player.duration > 0 ? player.time / player.duration : 0 }

    @ViewBuilder
    private var words: some View {
        switch version {
        case .formatted: Text(record.text).textSelection(.enabled)
        case .raw: Text(record.transcript).textSelection(.enabled)
        case .segments:
            let sentences = DictationTranscript.sentences(from: record.segments)
            ForEach(sentences.indices, id: \.self) { index in
                let sentence = sentences[index]
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.lg) {
                    Button(Self.clock(sentence.start)) { player.seek(to: sentence.start, playing: true) }
                        .buttonStyle(.link)
                        .monospacedDigit()
                        .disabled(!record.hasAudio)
                    Text(sentence.text).textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private var drawings: some View {
        let folder = history.store.folder(for: record.id)
        ForEach(record.drawings, id: \.self) { name in
            let url = folder.appending(path: name)
            if let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: Theme.Size.dictationHistoryDrawing)
                    .clipShape(.rect(cornerRadius: Theme.Radius.thumbnail))
                    .draggable(url)
                    .accessibilityLabel("Drawing")
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            if let fallback = record.fallback {
                Label(fallback, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.Colors.warning)
            }
            Text(summary).foregroundStyle(.secondary)
            if let prompt = record.prompt {
                DisclosureGroup("Prompt", isExpanded: $showsPrompt) {
                    ScrollView {
                        Text(prompt)
                            .font(Theme.Typography.code)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: Theme.Size.dictationHistoryPrompt)
                }
            }
        }
        .font(.caption)
    }

    private var summary: String {
        var parts = [record.profileName, record.voiceModel].filter { !$0.isEmpty }
        if record.duration > 0 { parts.append(String(localized: "\(Self.clock(record.duration)) recorded")) }
        if record.transcriptionTime > 0 {
            parts.append(String(localized: "transcribed in \(Self.seconds(record.transcriptionTime))"))
        }
        if let time = record.rewriteTime, let model = record.languageModel {
            parts.append(String(localized: "rewritten by \(model) in \(Self.seconds(time))"))
        }
        return parts.joined(separator: " · ")
    }

    private static func seconds(_ time: Double) -> String {
        Measurement(value: time, unit: UnitDuration.seconds)
            .formatted(
                .measurement(width: .abbreviated, numberFormatStyle: .number.precision(.fractionLength(1))))
    }

    private static func clock(_ time: Double) -> String {
        Duration.seconds(time).formatted(.time(pattern: time >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}
