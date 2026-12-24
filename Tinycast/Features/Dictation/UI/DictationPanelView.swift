import SwiftUI

struct DictationWaveform: View {
    let levels: [Float]
    let processing: Bool

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.dictationWaveGap) {
            ForEach(levels.indices, id: \.self) { index in
                let emphasis =
                    processing
                    ? Double(levels[index])
                    : min(1, Double(min(index, levels.count - 1 - index)) / 3)
                Capsule()
                    .fill(Theme.Colors.textPrimary.opacity(0.4 + 0.6 * emphasis))
                    .frame(
                        width: Theme.Size.dictationWaveBar,
                        height: 3 + (processing ? 9 : 25) * CGFloat(levels[index]))
            }
        }
        .animation(.easeOut(duration: 0.06), value: levels)
    }
}

struct DictationProcessingWave: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let progress =
                timeline.date.timeIntervalSince(startedAt)
                .truncatingRemainder(dividingBy: 1.2) / 1.2
            let center = (reduceMotion ? 0.5 : progress) * 28 - 4
            DictationWaveform(
                levels: (0..<DictationSpectrum.barCount).map { index in
                    Float(max(0, 1 - abs(Double(index) - center) / 4))
                }, processing: true)
        }
    }
}

struct DictationPanelView: View {
    let state: DictationDisplayState

    var body: some View {
        let layout = state.layout ?? .mini
        content(layout)
            .frame(width: layout.size.width, height: layout.size.height)
            .glassEffect(.regular, in: .rect(cornerRadius: layout.cornerRadius))
            .contentShape(.rect(cornerRadius: layout.cornerRadius))
            .contextMenu { menu }
    }

    @ViewBuilder
    private func content(_ layout: DictationDisplayState.Layout) -> some View {
        switch layout {
        case .pill:
            Capsule()
                .fill(Theme.Colors.textSecondary)
                .frame(width: Theme.Size.dictationPillMark.width, height: Theme.Size.dictationPillMark.height)
                .accessibilityLabel("Dictation")
        case .resting: resting
        case .mini: mini
        case .classic: controls
        case .classicText:
            VStack(spacing: 0) {
                transcript
                controls.frame(height: Theme.Size.dictationPanel.height)
            }
        case .question: question
        }
    }

    private var resting: some View {
        HStack(spacing: Theme.Spacing.md) {
            DictationPanelButton("Start dictating", symbol: "mic.fill", action: state.actions.start)
            modePicker
        }
        .padding(.horizontal, Theme.Spacing.lg)
    }

    @ViewBuilder
    private var mini: some View {
        if state.isHovering {
            HStack(spacing: Theme.Spacing.sm) {
                cancelButton
                Spacer(minLength: 0)
                penButton
                expandButton
                Spacer(minLength: 0)
                stopButton
            }
            .padding(.horizontal, Theme.Spacing.lg)
        } else {
            activity
        }
    }

    private var controls: some View {
        HStack(spacing: Theme.Spacing.md) {
            modePicker.frame(maxWidth: .infinity, alignment: .leading)
            activity
            HStack(spacing: Theme.Spacing.xs) {
                if state.drawings > 0 {
                    Label("\(state.drawings)", systemImage: "scribble.variable")
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .font(.caption)
                        .accessibilityLabel("\(state.drawings) drawings")
                }
                if state.usesContext {
                    Image(systemName: "eye")
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .font(.caption)
                        .help("This mode reads the app you are in")
                }
                penButton
                expandButton
                cancelButton
                stopButton
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, Theme.Spacing.xl)
    }

    private var transcript: some View {
        ScrollView {
            Text(state.text)
                .font(.body)
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .defaultScrollAnchor(.bottom)
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.top, Theme.Spacing.xl)
    }

    private var question: some View {
        HStack(spacing: Theme.Spacing.md) {
            Text("Discard this recording?")
                .font(Theme.Typography.bar)
                .foregroundStyle(Theme.Colors.textPrimary)
            Spacer(minLength: 0)
            DictationPanelButton("Keep recording", symbol: "arrow.uturn.backward", action: state.actions.keep)
            DictationPanelButton("Discard", symbol: "trash.fill", action: state.actions.cancel)
        }
        .padding(.horizontal, Theme.Spacing.xl)
    }

    @ViewBuilder
    private var activity: some View {
        if state.phase == .listening {
            DictationWaveform(
                levels: state.levels.enumerated().map { index, level in
                    let edge = min(1, Float(min(index, state.levels.count - 1 - index)) / 4)
                    let taper = edge * edge * (3 - 2 * edge)
                    return level * (0.2 + 0.8 * taper)
                }, processing: false
            )
            .accessibilityLabel("Dictation listening")
        } else {
            DictationProcessingWave()
                .accessibilityLabel("Transcribing dictation")
        }
    }

    private var modePicker: some View {
        Menu {
            ForEach(state.modes) { mode in
                Button {
                    state.actions.selectMode(mode.id)
                } label: {
                    Label(mode.name, systemImage: mode.symbol)
                }
            }
        } label: {
            Label(state.mode?.name ?? "", systemImage: state.mode?.symbol ?? "waveform")
                .font(Theme.Typography.bar)
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(state.phase == .transcribing)
        .help("Change mode")
    }

    @ViewBuilder
    private var penButton: some View {
        if state.canDraw, state.phase == .listening {
            DictationPanelButton(
                state.isPenOn ? "Stop drawing" : "Draw on the screen", symbol: "pencil.tip",
                isOn: state.isPenOn, action: state.actions.togglePen)
        }
    }

    private var expandButton: some View {
        DictationPanelButton(
            state.style == .classic ? "Make smaller" : "Expand",
            symbol: state.style == .classic
                ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            action: state.actions.toggleStyle)
    }

    private var cancelButton: some View {
        DictationPanelButton("Cancel", symbol: "xmark", action: state.actions.cancel)
    }

    @ViewBuilder
    private var stopButton: some View {
        if state.phase == .listening {
            DictationPanelButton("Finish", symbol: "stop.fill", action: state.actions.finish)
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button(state.style == .classic ? "Make Smaller" : "Expand", action: state.actions.toggleStyle)
        Divider()
        Button("Settings…", action: state.actions.openSettings)
        Button("History…", action: state.actions.openHistory)
    }
}

private struct DictationPanelButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    init(_ title: LocalizedStringKey, symbol: String, isOn: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isOn = isOn
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: Theme.Size.dictationButton, height: Theme.Size.dictationButton)
                .background(isOn ? Color(nsColor: Theme.Colors.dictationInk) : .clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var color: Color {
        if isOn { return .white }
        return hovering ? Theme.Colors.textPrimary : Theme.Colors.textSecondary
    }
}

extension DictationDisplayState.Layout {
    var size: CGSize {
        switch self {
        case .pill: Theme.Size.dictationPill
        case .mini: Theme.Size.dictationPanel
        case .resting, .question: Theme.Size.dictationPanelWide
        case .classic:
            CGSize(width: Theme.Size.dictationPanelFull.width, height: Theme.Size.dictationPanel.height)
        case .classicText: Theme.Size.dictationPanelFull
        }
    }

    var cornerRadius: CGFloat {
        self == .classicText ? Theme.Radius.dialog : size.height / 2
    }
}
