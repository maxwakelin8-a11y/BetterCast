import AppKit

/// A clear surface over one display that shows the lines. Clicks go through it unless the pen is on.
final class DictationInkPanel: NSPanel {
    private static let tipSize: CGFloat = 4
    private static let glowDepth: CGFloat = 28
    private static let fadeTime = 0.65

    private let canvas = CALayer()
    private let tip = CALayer()
    private let glow = CALayer()
    private var strokes: [CAShapeLayer] = []
    private var fadeTask: Task<Void, Never>?
    private var glowTask: Task<Void, Never>?
    private let surface = DictationInkSurface()

    init(onPress: @escaping () -> Void, onDrag: @escaping () -> Void, onLift: @escaping () -> Void) {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        tip.backgroundColor = Theme.Colors.dictationInk.cgColor
        tip.bounds.size = CGSize(width: Self.tipSize, height: Self.tipSize)
        tip.cornerRadius = Self.tipSize / 2
        tip.isHidden = true
        glow.opacity = 0
        canvas.addSublayer(glow)
        canvas.addSublayer(tip)
        surface.layer = canvas
        surface.wantsLayer = true
        surface.onPress = onPress
        surface.onDrag = onDrag
        surface.onLift = onLift
        contentView = surface
        letClicksThrough()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // MARK: Pointer

    /// Stays under the recording window, whose pen button is the way out.
    func takePointer(on screen: NSScreen) {
        // A window lets clicks through wherever it is fully clear.
        backgroundColor = NSColor(white: 0, alpha: 0.01)
        ignoresMouseEvents = false
        level = NSWindow.Level(NSWindow.Level.floating.rawValue - 1)
        cover(screen)
    }

    func letClicksThrough() {
        backgroundColor = .clear
        ignoresMouseEvents = true
        level = NSWindow.Level(NSWindow.Level.popUpMenu.rawValue + 1)
        hideTip()
    }

    func showTip(at point: CGPoint, on screen: NSScreen) {
        cover(screen)
        withoutAnimation {
            tip.isHidden = false
            tip.position = CGPoint(x: point.x, y: screen.frame.height - point.y)
        }
    }

    func hideTip() {
        withoutAnimation { tip.isHidden = true }
        closeIfClear()
    }

    // MARK: Ink

    /// Only the last stroke is still changing, so the others keep the shape they have.
    func show(_ sketch: DictationSketch, on screen: NSScreen) {
        if fadeTask != nil { removeInk() }
        withoutAnimation {
            while strokes.count > sketch.strokes.count { strokes.removeLast().removeFromSuperlayer() }
            while strokes.count < sketch.strokes.count {
                let layer = CAShapeLayer()
                layer.fillColor = Theme.Colors.dictationInk.cgColor
                canvas.insertSublayer(layer, below: tip)
                strokes.append(layer)
            }
            guard let stroke = sketch.strokes.last else { return }
            // Sketches count from the top, and AppKit resets a flipped geometry on the view's own layer.
            var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: screen.frame.height)
            strokes.last?.path = DictationInk.outline(of: DictationInk.dots(through: stroke)).copy(
                using: &flip)
        }
        cover(screen)
    }

    func fade() {
        guard !strokes.isEmpty else { return }
        fadeTask?.cancel()
        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.fadeTime)
        // Quick at first and slow at the end, like ink drying.
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.25, 0.46, 0.45, 0.94))
        strokes.forEach { $0.opacity = 0 }
        CATransaction.commit()
        fadeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.fadeTime))
            guard !Task.isCancelled else { return }
            self?.removeInk()
            self?.closeIfClear()
        }
    }

    func clear() {
        glowTask?.cancel()
        glowTask = nil
        glow.removeAllAnimations()
        removeInk()
        hideTip()
    }

    /// A moment of colour around the edge says that the screen now takes ink.
    func flashEdge(on screen: NSScreen) {
        cover(screen)
        let size = screen.frame.size
        let depth = Self.glowDepth
        let edges: [(CGRect, CGPoint, CGPoint)] = [
            (CGRect(x: 0, y: 0, width: depth, height: size.height), .init(x: 0, y: 0.5), .init(x: 1, y: 0.5)),
            (
                CGRect(x: size.width - depth, y: 0, width: depth, height: size.height),
                .init(x: 1, y: 0.5), .init(x: 0, y: 0.5)
            ),
            (CGRect(x: 0, y: 0, width: size.width, height: depth), .init(x: 0.5, y: 0), .init(x: 0.5, y: 1)),
            (
                CGRect(x: 0, y: size.height - depth, width: size.width, height: depth),
                .init(x: 0.5, y: 1), .init(x: 0.5, y: 0)
            )
        ]
        let ink = Theme.Colors.dictationInk
        glow.sublayers = edges.map { frame, start, end in
            let edge = CAGradientLayer()
            edge.frame = frame
            edge.startPoint = start
            edge.endPoint = end
            edge.colors = [ink.withAlphaComponent(0.45).cgColor, ink.withAlphaComponent(0).cgColor]
            return edge
        }
        let flash = CAKeyframeAnimation(keyPath: "opacity")
        flash.values = [0, 1, 1, 0]
        flash.keyTimes = [0, 0.11, 0.32, 1]
        flash.duration = 1.1
        flash.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
        glow.add(flash, forKey: "flash")
        glowTask?.cancel()
        glowTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(flash.duration))
            guard !Task.isCancelled else { return }
            self?.glowTask = nil
            self?.closeIfClear()
        }
    }

    private func cover(_ screen: NSScreen) {
        if frame != screen.frame { setFrame(screen.frame, display: false) }
        if !isVisible { orderFrontRegardless() }
    }

    private func closeIfClear() {
        guard ignoresMouseEvents, strokes.isEmpty, tip.isHidden, glowTask == nil else { return }
        orderOut(nil)
    }

    private func removeInk() {
        fadeTask?.cancel()
        fadeTask = nil
        strokes.forEach { $0.removeFromSuperlayer() }
        strokes = []
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

/// Takes the pointer while the pen is on.
private final class DictationInkSurface: NSView {
    var onPress: () -> Void = {}
    var onDrag: () -> Void = {}
    var onLift: () -> Void = {}

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.activeAlways, .inVisibleRect, .cursorUpdate, .mouseMoved],
                owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.dictationPen.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.dictationPen.set() }
    override func mouseDown(with event: NSEvent) { onPress() }
    override func mouseDragged(with event: NSEvent) { onDrag() }
    override func mouseUp(with event: NSEvent) { onLift() }
}

extension NSCursor {
    /// Drawn with a light edge, so it can be seen on any page.
    @MainActor fileprivate static let dictationPen: NSCursor = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        func pencil(_ color: NSColor) -> NSImage? {
            NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration.applying(.init(paletteColors: [color])))
        }
        guard let ink = pencil(Theme.Colors.dictationInk), let edge = pencil(.white) else {
            return .crosshair
        }
        let size = CGSize(width: ink.size.width + 4, height: ink.size.height + 4)
        let image = NSImage(size: size, flipped: false) { _ in
            for x in [0.5, 2, 3.5] {
                for y in [0.5, 2, 3.5] {
                    edge.draw(at: CGPoint(x: x, y: y), from: .zero, operation: .sourceOver, fraction: 1)
                }
            }
            ink.draw(at: CGPoint(x: 2, y: 2), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 4, y: size.height - 4))
    }()
}
