import AppKit
import SwiftUI

@MainActor
protocol DictationAgentPresenting: AnyObject {
    /// Shows, resizes or hides the pop-up to match what is being asked.
    func refresh(_ agents: DictationAgentCoordinator)
}

private final class DictationAgentPanel: NSPanel, AnimatedPanel {
    var onCancel: (() -> Void)?

    init(content: NSView) {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        contentView = content
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // It arrives while someone types elsewhere, so only a click in its field takes the keyboard.
        becomesKeyOnlyIfNeeded = true
        followMotion()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

private final class DictationAgentHostingView<Content: View>: NSHostingView<Content> {
    var onResize: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onResize?()
    }
}

@MainActor
final class DictationAgentPanelController: DictationAgentPresenting {
    private var panel: DictationAgentPanel?
    private var placing = false

    func refresh(_ agents: DictationAgentCoordinator) {
        guard agents.current != nil else {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        let panel = panel ?? makePanel(agents)
        self.panel = panel
        place()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel(_ agents: DictationAgentCoordinator) -> DictationAgentPanel {
        let content = DictationAgentHostingView(rootView: DictationAgentView(agents: agents).motionScope())
        content.sizingOptions = .intrinsicContentSize
        // After the layout that asked for it, which can't be entered twice.
        content.onResize = { [weak self] in
            guard let self, !placing else { return }
            placing = true
            Task { [weak self] in
                self?.placing = false
                self?.place()
            }
        }
        let panel = DictationAgentPanel(content: content)
        panel.onCancel = { [weak agents] in agents?.dismiss() }
        return panel
    }

    private func place() {
        guard let panel, let content = panel.contentView,
            let frame = (panel.isVisible ? panel.screen : NSScreen.main)?.visibleFrame
        else { return }
        let size = content.fittingSize
        let inset = Theme.Spacing.xl
        panel.setFrame(
            NSRect(
                x: frame.maxX - size.width - inset, y: frame.maxY - size.height - inset, width: size.width,
                height: size.height), display: true)
        panel.invalidateShadow()
    }
}

struct DictationAgentView: View {
    let agents: DictationAgentCoordinator
    @FocusState private var isTyping: Bool

    var body: some View {
        if let request = agents.current {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                header(request.prompt)
                switch request.prompt.kind {
                case .finished(let message): if !message.isBlank { passage(message, isCode: false) }
                case .approval(let tool, let detail, _):
                    Text("Wants to use \(tool)")
                        .font(.body.weight(.medium))
                    if !detail.isEmpty { passage(detail, isCode: true) }
                case .questions: if let question = agents.question { choices(question) }
                }
                if agents.isTalking {
                    Label("Listening…", systemImage: "waveform")
                        .font(Theme.Typography.bar)
                        .foregroundStyle(Theme.Colors.textSecondary)
                } else {
                    field(request.prompt.kind)
                }
                buttons(request.prompt.kind)
            }
            .id(request.id)
            .padding(Theme.Spacing.dialogInset)
            .frame(width: Theme.Size.dictationAgentPanel)
            .fixedSize(horizontal: false, vertical: true)
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.dialog))
        }
    }

    private func header(_ prompt: DictationAgentPrompt) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(verbatim: prompt.agent.title)
                    .font(.headline)
                if !prompt.project.isEmpty {
                    Text(verbatim: prompt.project)
                        .font(.caption)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            Spacer(minLength: 0)
            if agents.requests.count > 1 {
                Text("\(agents.requests.count - 1) more")
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            Button(action: agents.dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: Theme.Size.dictationButton, height: Theme.Size.dictationButton)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("Answer in the agent instead")
            .accessibilityLabel("Close")
        }
    }

    private func passage(_ text: String, isCode: Bool) -> some View {
        ScrollView {
            Text(isCode ? AttributedString(text) : styled(text))
                .font(isCode ? .callout.monospaced() : .body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: Theme.Size.dictationAgentPassage)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func styled(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }

    private func choices(_ question: DictationAgentPrompt.Question) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(verbatim: question.text)
                .font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                let isPicked = agents.picked.contains(option.label)
                Button {
                    agents.pick(option.label)
                } label: {
                    HStack(spacing: Theme.Spacing.md) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                            Text(verbatim: option.label)
                            if !option.detail.isEmpty {
                                Text(verbatim: option.detail)
                                    .font(.caption)
                                    .foregroundStyle(Theme.Colors.textSecondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if isPicked { Image(systemName: "checkmark") }
                    }
                    .padding(.horizontal, Theme.Spacing.lg)
                    .padding(.vertical, Theme.Spacing.sm)
                    .background(Theme.Colors.controlSurface, in: .rect(cornerRadius: Theme.Radius.row))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isPicked ? .isSelected : [])
            }
        }
    }

    private func field(_ kind: DictationAgentPrompt.Kind) -> some View {
        @Bindable var agents = agents
        let prompt: LocalizedStringKey =
            switch kind {
            case .finished: "What next?"
            case .approval: "Say no, and what to do instead"
            case .questions: "Another answer"
            }
        return TextField("Answer", text: $agents.draft, prompt: Text(prompt), axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...5)
            .focused($isTyping)
            .onSubmit(agents.submit)
            .padding(.horizontal, Theme.Spacing.lg)
            .padding(.vertical, Theme.Spacing.md)
            .background(Theme.Colors.controlSurface, in: .rect(cornerRadius: Theme.Radius.formField))
    }

    private func buttons(_ kind: DictationAgentPrompt.Kind) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            Button("Talk", systemImage: "mic.fill", action: agents.talk)
                .buttonStyle(ModalActionButtonStyle(role: .standard))
                .disabled(agents.isTalking)
            if case .approval(_, _, let canAlwaysAllow) = kind {
                Button("Deny", action: agents.deny)
                    .buttonStyle(ModalActionButtonStyle(role: .cancel))
                if canAlwaysAllow {
                    Button("Always") { agents.allow(always: true) }
                        .buttonStyle(ModalActionButtonStyle(role: .standard))
                        .help("Always Allow")
                }
                Button("Allow") { agents.allow() }
                    .buttonStyle(ModalActionButtonStyle(role: .primary))
            } else {
                Button("Send", action: agents.submit)
                    .buttonStyle(ModalActionButtonStyle(role: .primary))
                    .disabled(agents.draft.isBlank && agents.picked.isEmpty)
            }
        }
    }
}
