import AppKit
import Carbon.HIToolbox

@MainActor
protocol DictationSketching: AnyObject {
    /// Lines are being drawn, or were a moment ago.
    var isDrawing: Bool { get }
    /// The pointer draws by pressing and dragging, instead of by moving with Left Shift held.
    var isPenOn: Bool { get }

    /// `time` answers how far into the recording it is now.
    func begin(
        time: @escaping @MainActor () -> Double, onDrawing: @escaping @MainActor (DictationDrawing) -> Void,
        onPen: @escaping @MainActor (Bool) -> Void)
    func setPen(_ isOn: Bool)
    /// Puts the pen down, keeping what was drawn; false when nobody was drawing.
    func stopDrawing() -> Bool
    /// No more drawing; what is on screen still counts.
    func finish()
    /// Returns once every drawing has been handed over.
    func settle() async
    func cancel()
}

/// Lets the pointer draw on the screen, and photographs what was marked.
@MainActor
final class DictationSketcher: DictationSketching {
    private struct Drawing {
        let screen: NSScreen
        let displayID: CGDirectDisplayID
        var sketch = DictationSketch()
        var time = 0.0
        /// Taken as the first line ends, before the page can scroll away under it.
        var screenshot: Task<DictationScreenshot?, Never>?
    }

    private struct Session {
        let time: @MainActor () -> Double
        let onDrawing: @MainActor (DictationDrawing) -> Void
        let onPen: @MainActor (Bool) -> Void
        var isRefused = false
        /// Displays whose edge has already lit up during this recording.
        var announced: Set<CGDirectDisplayID> = []
    }

    /// Lines drawn sooner than this after the last one belong to the same picture.
    private static let pause = Duration.milliseconds(1_200)
    private static let leftShift: UInt64 = 0x2

    private let showMessage: (String, DialogTone) -> Void
    private var hasAskedForAccess = false
    private var session: Session?
    private var monitors: [Any] = []
    private var drawing: Drawing?
    private var pen = DictationPen()
    private var tipTask: Task<Void, Never>?
    private var pauseTask: Task<Void, Never>?
    private var overlays: [CGDirectDisplayID: DictationInkPanel] = [:]
    private var pending = 0

    init(showMessage: @escaping (String, DialogTone) -> Void) { self.showMessage = showMessage }

    var isDrawing: Bool { drawing != nil }
    var isPenOn: Bool { pen.isOn }

    func begin(
        time: @escaping @MainActor () -> Double, onDrawing: @escaping @MainActor (DictationDrawing) -> Void,
        onPen: @escaping @MainActor (Bool) -> Void
    ) {
        cancel()
        session = Session(time: time, onDrawing: onDrawing, onPen: onPen)
        pen = DictationPen(isShiftHeld: Self.isShiftHeld)
        let watched: NSEvent.EventTypeMask = [.mouseMoved, .flagsChanged, .keyDown]
        let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: watched) { [weak self] event in
            self?.follow(event)
        }
        // The recording window takes the keyboard, and the global monitor never sees its events.
        let here = NSEvent.addLocalMonitorForEvents(matching: watched) { [weak self] event in
            self?.follow(event)
            return event
        }
        monitors = [elsewhere, here].compactMap(\.self)
    }

    func setPen(_ isOn: Bool) {
        guard isOn != pen.isOn, let session, !isOn || mayDraw() else { return }
        draw(pen.turn(on: isOn))
        spreadSheets()
        session.onPen(isOn)
    }

    func stopDrawing() -> Bool {
        let wasOn = pen.isOn
        let (wasDrawing, mark) = pen.stop()
        draw(mark)
        hideTip()
        if wasOn {
            spreadSheets()
            session?.onPen(false)
        }
        return wasDrawing
    }

    func finish() {
        _ = stopDrawing()
        stopWatching()
        deliver()
        session = nil
    }

    func settle() async {
        // Bounded, so a screenshot that never comes back can't hold on to the words.
        for _ in 0..<60 where pending > 0 { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func cancel() {
        stopWatching()
        pauseTask?.cancel()
        drawing = nil
        session = nil
        pen = DictationPen()
        for overlay in overlays.values {
            overlay.letClicksThrough()
            overlay.clear()
        }
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        hideTip()
    }

    // MARK: Following the pointer

    private static var isShiftHeld: Bool {
        CGEventSource.flagsState(.combinedSessionState).rawValue & leftShift != 0
    }

    private func follow(_ event: NSEvent) {
        let point = NSEvent.mouseLocation
        let time = ProcessInfo.processInfo.systemUptime
        if event.type == .keyDown {
            // Escape puts the pen down, which is up to whoever owns the recording.
            guard event.keyCode != kVK_Escape else { return }
            hideTip()
            draw(pen.type())
            return
        }
        let isHeld = Self.isShiftHeld
        draw(pen.shift(isHeld: isHeld, at: point, time: time))
        guard isHeld, !pen.isOn else {
            if !pen.isOn { hideTip() }
            return
        }
        if event.type == .mouseMoved { draw(pen.move(to: point, time: time)) }
        followWithTip()
    }

    private func followWithTip() {
        guard session?.isRefused == false else { return }
        guard !pen.isReady(at: ProcessInfo.processInfo.systemUptime) else {
            showTip()
            return
        }
        guard tipTask == nil else { return }
        tipTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(DictationPen.hold))
            guard let self, !Task.isCancelled else { return }
            tipTask = nil
            if pen.isReady(at: ProcessInfo.processInfo.systemUptime) { showTip() }
        }
    }

    private func showTip() {
        guard let screen = NSScreen.underCursor, let displayID = screen.displayID else { return }
        for (other, overlay) in overlays where other != displayID { overlay.hideTip() }
        overlay(for: displayID).showTip(at: place(NSEvent.mouseLocation, on: screen), on: screen)
    }

    private func hideTip() {
        tipTask?.cancel()
        tipTask = nil
        overlays.values.forEach { $0.hideTip() }
    }

    /// With the pen on, a sheet over every display takes the pointer.
    private func spreadSheets() {
        guard pen.isOn else {
            overlays.values.forEach { $0.letClicksThrough() }
            return
        }
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID else { continue }
            overlay(for: displayID).takePointer(on: screen)
            announce(displayID, on: screen)
        }
    }

    private func announce(_ displayID: CGDirectDisplayID, on screen: NSScreen) {
        guard session?.announced.insert(displayID).inserted == true else { return }
        overlay(for: displayID).flashEdge(on: screen)
    }

    private func overlay(for displayID: CGDirectDisplayID) -> DictationInkPanel {
        if let overlay = overlays[displayID] { return overlay }
        let overlay = DictationInkPanel(
            onPress: { [weak self] in self?.penMoved { $0.press(at: $1) } },
            onDrag: { [weak self] in
                self?.penMoved { $0.move(to: $1, time: ProcessInfo.processInfo.systemUptime) }
            },
            onLift: { [weak self] in self?.penMoved { pen, _ in pen.lift() } })
        overlays[displayID] = overlay
        return overlay
    }

    private func penMoved(_ change: (inout DictationPen, CGPoint) -> DictationPen.Mark?) {
        draw(change(&pen, NSEvent.mouseLocation))
    }

    // MARK: Drawing

    private func draw(_ mark: DictationPen.Mark?) {
        switch mark {
        case .start(let points): startStroke(points)
        case .extend(let point): extend(to: point)
        case .end: endStroke()
        case .drop: abandonStroke()
        case nil: break
        }
    }

    private func mayDraw() -> Bool {
        guard session?.isRefused == false else { return false }
        if hasAccess() { return true }
        session?.isRefused = true
        return false
    }

    private func startStroke(_ points: [CGPoint]) {
        guard mayDraw(), let screen = NSScreen.underCursor, let displayID = screen.displayID else {
            // Nothing was started, so there is nothing to extend or end either.
            _ = pen.stop()
            hideTip()
            return
        }
        pauseTask?.cancel()
        if let drawing, drawing.displayID != displayID { deliver() }
        if drawing == nil { drawing = Drawing(screen: screen, displayID: displayID) }
        drawing?.sketch.strokes.append(points.map { place($0, on: screen) })
        announce(displayID, on: screen)
        showInk()
    }

    private func extend(to point: CGPoint) {
        guard let drawing, !drawing.sketch.strokes.isEmpty else { return }
        self.drawing?.sketch.strokes[drawing.sketch.strokes.count - 1].append(
            place(point, on: drawing.screen))
        showInk()
    }

    private func endStroke() {
        guard let drawing else { return }
        self.drawing?.time = session?.time() ?? 0
        if drawing.screenshot == nil {
            let displayID = drawing.displayID
            let scale = drawing.screen.backingScaleFactor
            self.drawing?.screenshot = Task {
                try? await DictationScreenshot.take(of: displayID, scale: scale)
            }
        }
        pauseTask?.cancel()
        pauseTask = Task { [weak self] in
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            self?.deliver()
        }
    }

    private func abandonStroke() {
        guard let drawing else { return }
        self.drawing?.sketch.strokes.removeLast()
        if drawing.sketch.strokes.count == 1 {
            self.drawing = nil
            overlays[drawing.displayID]?.clear()
        } else {
            showInk()
            deliver()
        }
    }

    // MARK: Handing over

    private func deliver() {
        pauseTask?.cancel()
        guard let drawing, let session, let screenshot = drawing.screenshot else { return }
        self.drawing = nil
        overlays[drawing.displayID]?.fade()
        pending += 1
        let ink = Theme.Colors.dictationInk.cgColor
        Task {
            defer { pending -= 1 }
            guard let image = await screenshot.value?.png(with: drawing.sketch, ink: ink) else {
                showMessage(String(localized: "Couldn't take a screenshot of your drawing"), .danger)
                return
            }
            session.onDrawing(DictationDrawing(image: image, time: drawing.time))
        }
    }

    private func showInk() {
        guard let drawing else { return }
        overlay(for: drawing.displayID).show(drawing.sketch, on: drawing.screen)
    }

    private func place(_ point: CGPoint, on screen: NSScreen) -> CGPoint {
        let frame = screen.frame
        return CGPoint(
            x: min(max(point.x - frame.minX, 0), frame.width),
            y: min(max(frame.maxY - point.y, 0), frame.height))
    }

    /// macOS asks once ever, so after that only a message can say what is missing.
    private func hasAccess() -> Bool {
        if Permissions.hasScreenRecording() { return true }
        if !hasAskedForAccess {
            hasAskedForAccess = true
            Permissions.requestScreenRecording()
        }
        showMessage(
            String(localized: "Allow BetterCast to record the screen in System Settings to draw on it"),
            .danger)
        return false
    }
}

extension NSScreen {
    fileprivate var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
