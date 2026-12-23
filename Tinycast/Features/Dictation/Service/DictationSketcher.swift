import AppKit
import Carbon.HIToolbox

@MainActor
protocol DictationSketching: AnyObject {
    /// Lines are being drawn, or were a moment ago.
    var isDrawing: Bool { get }

    /// `time` answers how far into the recording it is now.
    func begin(
        time: @escaping @MainActor () -> Double, onDrawing: @escaping @MainActor (DictationDrawing) -> Void)
    /// No more drawing; what is on screen still counts.
    func finish()
    /// Returns once every drawing has been handed over.
    func settle() async
    func cancel()
}

/// Lets the pointer draw on the screen while Left Shift is held, and photographs what was marked.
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
        var isRefused = false
    }

    /// A pointer nudged while typing a capital letter isn't a drawing.
    private static let shortestStart: CGFloat = 6
    private static let step: CGFloat = 1.5
    /// Lines drawn sooner than this after the last one belong to the same picture.
    private static let pause = Duration.milliseconds(800)
    private static let leftShift: UInt64 = 0x2

    private let showMessage: (String, DialogTone) -> Void
    private var hasAskedForAccess = false
    private var session: Session?
    private var monitors: [Any] = []
    private var drawing: Drawing?
    private var anchor: CGPoint?
    private var isStroking = false
    private var pauseTask: Task<Void, Never>?
    private var overlays: [CGDirectDisplayID: DictationInkPanel] = [:]
    private var pending = 0

    init(showMessage: @escaping (String, DialogTone) -> Void) { self.showMessage = showMessage }

    var isDrawing: Bool { drawing != nil }

    func begin(
        time: @escaping @MainActor () -> Double, onDrawing: @escaping @MainActor (DictationDrawing) -> Void
    ) {
        cancel()
        session = Session(time: time, onDrawing: onDrawing)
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

    func finish() {
        stopWatching()
        endStroke()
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
        isStroking = false
        drawing = nil
        session = nil
        overlays.values.forEach { $0.clear() }
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        anchor = nil
    }

    // MARK: Following the pointer

    private func follow(_ event: NSEvent) {
        if event.type == .keyDown {
            anchor = nil
            abandonStroke()
            return
        }
        guard CGEventSource.flagsState(.combinedSessionState).rawValue & Self.leftShift != 0 else {
            anchor = nil
            endStroke()
            return
        }
        guard event.type == .mouseMoved else { return }
        let point = NSEvent.mouseLocation
        if isStroking {
            extend(to: point)
        } else if let anchor {
            if hypot(point.x - anchor.x, point.y - anchor.y) >= Self.shortestStart {
                startStroke(from: anchor, to: point)
            }
        } else {
            anchor = point
        }
    }

    private func startStroke(from start: CGPoint, to point: CGPoint) {
        guard let session, !session.isRefused, let screen = NSScreen.underCursor,
            let displayID = screen.displayID
        else { return }
        guard hasAccess() else {
            self.session?.isRefused = true
            return
        }
        pauseTask?.cancel()
        if let drawing, drawing.displayID != displayID { deliver() }
        if drawing == nil { drawing = Drawing(screen: screen, displayID: displayID) }
        isStroking = true
        drawing?.sketch.strokes.append([place(start, on: screen), place(point, on: screen)])
        showInk()
    }

    private func extend(to point: CGPoint) {
        guard let drawing, let last = drawing.sketch.strokes.last?.last else { return }
        let next = place(point, on: drawing.screen)
        guard hypot(next.x - last.x, next.y - last.y) >= Self.step else { return }
        self.drawing?.sketch.strokes[drawing.sketch.strokes.count - 1].append(next)
        showInk()
    }

    private func endStroke() {
        guard isStroking, let drawing else { return }
        isStroking = false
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

    /// Shift was held for a capital letter after all.
    private func abandonStroke() {
        guard isStroking, let drawing else { return }
        isStroking = false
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
        isStroking = false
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
        let panel = overlays[drawing.displayID] ?? DictationInkPanel()
        overlays[drawing.displayID] = panel
        panel.show(drawing.sketch, on: drawing.screen)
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
