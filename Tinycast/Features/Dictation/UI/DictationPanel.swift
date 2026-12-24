import AppKit
import Carbon.HIToolbox
import SwiftUI

private final class DictationPanel: NSPanel, AnimatedPanel {
    var onAccept: (() -> Void)?
    var onSend: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCycle: ((Int) -> Void)?
    var onDraw: (() -> Void)?
    /// The resting pill must never take typing from the app underneath.
    var takesKeys = false

    init(content: NSView) {
        super.init(
            contentRect: NSRect(origin: .zero, size: Theme.Size.dictationPanel),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        contentView = content
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        followMotion()
    }

    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            switch Int(event.keyCode) {
            case kVK_Return, kVK_ANSI_KeypadEnter:
                guard !event.isARepeat else { return }
                if event.modifierFlags.contains(.command) { onSend?() } else { onAccept?() }
                return
            case kVK_Escape:
                if !event.isARepeat { onCancel?() }
                return
            case kVK_Space where event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]):
                if !event.isARepeat { onDraw?() }
                return
            case kVK_LeftArrow, kVK_UpArrow: onCycle?(-1); return
            case kVK_RightArrow, kVK_DownArrow: onCycle?(1); return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

/// Reports the pointer itself: SwiftUI's hover needs a key window, and the pill never is one.
private final class DictationHostingView<Content: View>: NSHostingView<Content> {
    var onHover: ((Bool) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self && area.userInfo?["panel"] != nil {
            removeTrackingArea(area)
        }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self,
                userInfo: ["panel": true]))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea?.userInfo?["panel"] != nil { onHover?(true) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea?.userInfo?["panel"] != nil { onHover?(false) }
    }
}

@MainActor
protocol DictationPanelPresenting: AnyObject {
    var state: DictationDisplayState { get }
    var onAccept: (() -> Void)? { get set }
    var onCancel: (() -> Void)? { get set }

    func show()
    func close()
    /// Something the window's size or presence depends on changed.
    func refresh()
}

extension DictationPanelPresenting {
    func refresh() {}
}

@MainActor
final class DictationPanelController: DictationPanelPresenting {
    let state = DictationDisplayState()
    private var panel: DictationPanel?
    private var screen: NSScreen?
    var onAccept: (() -> Void)?
    var onCancel: (() -> Void)?

    func show() {
        screen = NSScreen.main
        state.phase = .listening
        state.levels = DictationDisplayState.silence
        refresh()
    }

    func close() {
        // Taken down even when the pill stays, since only that hands the keyboard back.
        panel?.orderOut(nil)
        state.phase = .idle
        state.asksToDiscard = false
        refresh()
    }

    func refresh() {
        guard let layout = state.layout else {
            panel?.orderOut(nil)
            panel = nil
            state.isHovering = false
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.takesKeys = state.phase != .idle
        place(panel, layout)
        if panel.takesKeys {
            if !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func makePanel() -> DictationPanel {
        let content = DictationHostingView(rootView: DictationPanelView(state: state).motionScope())
        content.onHover = { [weak self] in
            self?.state.isHovering = $0
            self?.refresh()
        }
        let panel = DictationPanel(content: content)
        panel.onAccept = { [weak self] in self?.onAccept?() }
        panel.onSend = { [weak self] in self?.state.actions.send() }
        panel.onCancel = { [weak self] in self?.onCancel?() }
        panel.onDraw = { [weak self] in self?.state.actions.draw() }
        panel.onCycle = { [weak self] in self?.state.actions.cycleMode($0) }
        return panel
    }

    private func place(_ panel: DictationPanel, _ layout: DictationDisplayState.Layout) {
        if screen == nil || !NSScreen.screens.contains(where: { $0 == screen }) { screen = NSScreen.main }
        guard let frame = screen?.visibleFrame else { return }
        let size = layout.size
        // Only the top edge moves as text arrives, so the controls stay under the pointer.
        let bottom = frame.minY + frame.height * 0.1 - Theme.Size.dictationPanel.height / 2
        panel.setFrame(
            NSRect(x: frame.midX - size.width / 2, y: bottom, width: size.width, height: size.height),
            display: true)
        panel.invalidateShadow()
    }
}
