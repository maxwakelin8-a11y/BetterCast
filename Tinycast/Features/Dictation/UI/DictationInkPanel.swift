import AppKit

/// A clear sheet over one display that shows the lines and lets every click through.
final class DictationInkPanel: NSPanel {
    private let outline = CAShapeLayer()
    private let ink = CAShapeLayer()
    private let canvas = CALayer()
    private var fadeTask: Task<Void, Never>?

    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        canvas.isGeometryFlipped = true
        for layer in [outline, ink] {
            layer.fillColor = nil
            layer.lineCap = .round
            layer.lineJoin = .round
            canvas.addSublayer(layer)
        }
        outline.strokeColor = .white
        outline.lineWidth = DictationSketch.outlineWidth
        ink.strokeColor = Theme.Colors.dictationInk.cgColor
        ink.lineWidth = DictationSketch.lineWidth
        let view = NSView()
        view.layer = canvas
        view.wantsLayer = true
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ sketch: DictationSketch, on screen: NSScreen) {
        fadeTask?.cancel()
        let path = CGMutablePath()
        for stroke in sketch.strokes { path.addPath(DictationSketch.path(through: stroke)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.path = path
        ink.path = path
        CATransaction.commit()
        alphaValue = 1
        if frame != screen.frame { setFrame(screen.frame, display: false) }
        if !isVisible { orderFrontRegardless() }
    }

    func fade() {
        fadeTask?.cancel()
        fadeTask = Task { [weak self] in
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.35
                self?.animator().alphaValue = 0
            }
            guard !Task.isCancelled else { return }
            self?.clear()
        }
    }

    func clear() {
        fadeTask?.cancel()
        outline.path = nil
        ink.path = nil
        orderOut(nil)
    }
}
