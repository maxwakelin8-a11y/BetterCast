import AppKit

/// C entry point. The tap can hold an event back, so it answers what to do with it.
private func dictationMouseTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<DictationMouseMonitor>.fromOpaque(userInfo).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { monitor.tapWasDisabled() }
        return Unmanaged.passUnretained(event)
    }
    let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
    let isOurs = MainActor.assumeIsolated { monitor.claims(type, button: button) }
    return isOurs ? nil : Unmanaged.passUnretained(event)
}

/// Turns one extra mouse button into a dictation button, which other apps then no longer see.
@MainActor
final class DictationMouseMonitor: HealthCheckable {
    /// The left and right buttons are never offered: losing either would leave no way back.
    static let buttons = 2...7

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    weak var healthTicker: HealthTicker?

    private var button: Int?
    private var isDown = false
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    // The tap holds an unretained `self`, so it must not outlive it.
    isolated deinit { tearDown() }

    /// Nil stops watching.
    func watch(_ button: Int?) {
        let button = button.flatMap { Self.buttons.contains($0) ? $0 : nil }
        guard button != self.button else { return }
        release()
        self.button = button
        guard button != nil else {
            healthTicker?.unsubscribe(self)
            tearDown()
            return
        }
        healthTicker?.subscribe(self)
        installIfNeeded()
    }

    func claims(_ type: CGEventType, button: Int) -> Bool {
        guard button == self.button else { return false }
        switch type {
        case .otherMouseDown:
            isDown = true
            onPress?()
            return true
        case .otherMouseUp:
            // One that went down before it was ours is still the app's to finish.
            guard isDown else { return false }
            release()
            return true
        case .otherMouseDragged: return isDown
        default: return false
        }
    }

    func tapWasDisabled() {
        // The release may have been missed with it.
        release()
        if let port { CGEvent.tapEnable(tap: port, enable: true) }
    }

    /// Accessibility may only be granted, or taken back, long after the button was chosen.
    func healthCheck() {
        guard button != nil else { return }
        if let port, !CFMachPortIsValid(port) { tearDown() }
        guard let port else { return installIfNeeded() }
        if !CGEvent.tapIsEnabled(tap: port) { tapWasDisabled() }
    }

    private func release() {
        guard isDown else { return }
        isDown = false
        onRelease?()
    }

    private func installIfNeeded() {
        guard port == nil, Permissions.isAccessibilityTrusted() else { return }
        let mask: CGEventMask =
            (1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue)
            | (1 << CGEventType.otherMouseDragged.rawValue)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: dictationMouseTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return }
        self.port = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func tearDown() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        if let port, CFMachPortIsValid(port) { CFMachPortInvalidate(port) }
        port = nil
    }
}
