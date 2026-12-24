import AppKit
import Carbon.HIToolbox

/// C entry point: reduce to Sendable scalars, then cross in. Listen-only, so nothing changes.
private func modifierTapEventTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<ModifierTapMonitor>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { monitor.tapWasDisabled() }
        return Unmanaged.passUnretained(event)
    }

    // macOS follows a bare Globe release with key-down 179; it is not a separate key press.
    if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 179 {
        return Unmanaged.passUnretained(event)
    }
    let isFlagsChanged = type == .flagsChanged
    let flagsRaw = event.flags.rawValue
    let keyCode =
        type == .keyDown || isFlagsChanged
        ? Int(event.getIntegerValueField(.keyboardEventKeycode)) : -1
    MainActor.assumeIsolated {
        monitor.process(isFlagsChanged: isFlagsChanged, flagsRaw: flagsRaw, keyCode: keyCode)
    }
    return Unmanaged.passUnretained(event)
}

/// The listen-only modifier tap. See docs/features/hotkeys.md#modifier-only-shortcuts.
@MainActor
@Observable
final class ModifierTapMonitor: HealthCheckable {
    @MainActor
    struct Installer {
        let create: (CGEventMask, CGEventTapCallBack, UnsafeMutableRawPointer) -> CFMachPort?
        let enable: (CFMachPort, Bool) -> Void
        var isEnabled: (CFMachPort) -> Bool = { CGEvent.tapIsEnabled(tap: $0) }

        static let session = Installer(
            create: { mask, callback, userInfo in
                // Appended, so HyperKeyTap's rewrite lands first.
                CGEvent.tapCreate(
                    tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                    eventsOfInterest: mask, callback: callback, userInfo: userInfo)
            },
            enable: { CGEvent.tapEnable(tap: $0, enable: $1) })
    }

    /// True while something is bound and the tap can't be created; the recorder surfaces it.
    private(set) var needsAccessibility = false

    func needsAccessibility(for binding: HotKeyBinding) -> Bool {
        binding.usesModifierTapMonitor && needsAccessibility
    }

    /// Fired on the tap's final release, so the key is up by the time the action runs.
    @ObservationIgnored var onTrigger: ((HotKeyBinding) -> Void)?
    /// The hold key went down, which may still turn out to be a tap or a chord.
    @ObservationIgnored var onHoldArmed: (() -> Void)?
    /// A press too short to hold; the argument says it completes a double tap, true uses it up.
    @ObservationIgnored var onHoldTapped: ((Bool) -> Bool)?
    @ObservationIgnored var onHoldPressed: (() -> Void)?
    @ObservationIgnored var onHoldReleased: (() -> Void)?
    @ObservationIgnored var onHoldCancelled: (() -> Void)?

    /// Set while a recorder captures, so editing a binding can't trigger it.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            resetDetectors()
        }
    }

    private let installer: Installer
    private let wait: @MainActor (Duration) async throws -> Void
    private var bound: Set<HotKeyBinding> = []
    @ObservationIgnored private var doubleTapDetector = DoubleTapDetector()
    @ObservationIgnored private var modifierDetector = ModifierKeyDetector()
    @ObservationIgnored private var pendingSingle: Task<Void, Never>?
    @ObservationIgnored private var pendingHold: Task<Void, Never>?
    @ObservationIgnored private var pendingBinding: HotKeyBinding?
    private var globeDown = false
    private var holdKey: ModifierKey?
    /// Keys that mean something to a confirmed hold, so pressing one doesn't make it a chord.
    private var holdCompanions: Set<Int> = []
    /// When the current hold was confirmed, on the system uptime clock.
    private var holdingSince: TimeInterval?
    /// How long after confirmation a key still reads as a shortcut rather than as typing.
    static let chordWindow: TimeInterval = 1
    @ObservationIgnored private var tapPort: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var sessionTokens: [NotificationToken] = []
    private var sessionActive = true
    private var loggedTapFailure = false

    @ObservationIgnored weak var healthTicker: HealthTicker?

    init(
        installer: Installer = .session,
        wait: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.installer = installer
        self.wait = wait
    }

    // The tap holds an unretained `self`, so it must not outlive it.
    isolated deinit {
        tearDownTap()
    }

    func start() {
        installObserversIfNeeded()
        syncTapPresence()
    }

    /// Settings' process runs no tap, so its recorders show the main app's answer.
    func adoptNeedsAccessibility(_ needs: Bool) {
        if needsAccessibility != needs { needsAccessibility = needs }
    }

    /// Modifier-only bindings currently assigned; an empty set tears the tap down entirely.
    func update(
        bound: Set<HotKeyBinding>, holdKey: ModifierKey? = nil, holdCompanions: Set<Int> = []
    ) {
        self.holdCompanions = holdCompanions
        guard bound != self.bound || holdKey != self.holdKey else { return }
        self.bound = bound
        self.holdKey = holdKey
        resetDetectors()
        syncTapPresence()
    }

    // MARK: - Detection

    // `systemUptime` is monotonic, so a wall-clock adjustment can't turn a tap into a hold.
    func process(
        isFlagsChanged: Bool, flagsRaw: UInt64, keyCode: Int,
        at now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard !isPaused else { return }
        let input: DoubleTapDetector.Input
        if isFlagsChanged {
            let flags = CGEventFlags(rawValue: flagsRaw)
            let modifiers = Self.modifiers(in: flags)
            if keyCode == kVK_Function { globeDown = flags.contains(.maskSecondaryFn) }
            let keys = ModifierKey.held(in: flagsRaw, globeDown: globeDown)
            if holdingSince != nil {
                _ = modifierDetector.handle(keys, at: now)
                doubleTapDetector.reset()
                if holdKey.map(keys.contains) != true { finishHold() }
                return
            }
            if let event = modifierDetector.handle(keys, at: now) {
                handleModifier(event, at: now)
            }
            input = .modifiers(modifiers, hasOtherModifiers: Self.hasOtherModifiers(in: flags))
        } else {
            // Globe is no click modifier, so a click meanwhile only places the cursor.
            if pendingHold != nil, holdKey == .globe, keyCode < 0 { return }
            if let holdingSince {
                // Return and Escape belong to the dictation panel while a hold is active.
                let endsDictation = [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape].contains(keyCode)
                let isClick = keyCode < 0
                guard !endsDictation, !isClick, !holdCompanions.contains(keyCode),
                    now - holdingSince < Self.chordWindow
                else { return }
            }
            modifierDetector.cancel()
            cancelPendingSingle()
            cancelHold()
            input = .otherInput
        }
        guard let modifier = doubleTapDetector.handle(input, at: now),
            bound.contains(.doubleTap(modifier))
        else { return }
        cancelPendingSingle()
        onTrigger?(.doubleTap(modifier))
    }

    private func handleModifier(_ event: ModifierKeyDetector.Event, at now: TimeInterval) {
        switch event {
        case .pressed(let key):
            if let holdKey, key == holdKey {
                onHoldArmed?()
                pendingHold = Task { [weak self] in
                    try? await self?.wait(.seconds(DoubleTapDetector.maxHold))
                    guard !Task.isCancelled, let self else { return }
                    pendingHold = nil
                    holdingSince = now + DoubleTapDetector.maxHold
                    onHoldPressed?()
                }
            } else if key.singleBinding != pendingBinding {
                cancelPendingSingle()
            }
        case .released(let key, let doubleTap, let held):
            if key == holdKey {
                guard let pendingHold else { return }
                pendingHold.cancel()
                self.pendingHold = nil
                if held {
                    onHoldCancelled?()
                } else if onHoldTapped?(doubleTap) == true {
                    modifierDetector.cancel()
                }
                return
            }
            guard !held else { cancelPendingSingle(); return }
            if doubleTap, bound.contains(key.doubleBinding) {
                cancelPendingSingle()
                onTrigger?(key.doubleBinding)
            } else if bound.contains(key.singleBinding) {
                cancelPendingSingle()
                let hasDoubleTap =
                    bound.contains(key.doubleBinding)
                    || key.modifier.map { bound.contains(.doubleTap($0)) } == true
                guard hasDoubleTap else {
                    modifierDetector.cancel()
                    onTrigger?(key.singleBinding)
                    return
                }
                pendingBinding = key.singleBinding
                pendingSingle = Task { [weak self] in
                    try? await Task.sleep(for: ModifierKeyDetector.resolutionWindow)
                    guard !Task.isCancelled, let self else { return }
                    pendingSingle = nil
                    pendingBinding = nil
                    onTrigger?(key.singleBinding)
                }
            }
        case .cancelled:
            cancelPendingSingle()
            cancelHold()
        }
    }

    private func cancelPendingSingle() {
        pendingSingle?.cancel()
        pendingSingle = nil
        pendingBinding = nil
    }

    private func finishHold() {
        guard holdingSince != nil else { return }
        holdingSince = nil
        modifierDetector.cancel()
        onHoldReleased?()
    }

    private func cancelHold() {
        guard pendingHold != nil || holdingSince != nil else { return }
        pendingHold?.cancel()
        pendingHold = nil
        holdingSince = nil
        onHoldCancelled?()
    }

    private func resetDetectors() {
        doubleTapDetector.reset()
        modifierDetector.reset()
        globeDown = false
        cancelPendingSingle()
        cancelHold()
    }

    private static func modifiers(in flags: CGEventFlags) -> Set<DoubleTapModifier> {
        var held: Set<DoubleTapModifier> = []
        if flags.contains(.maskControl) { held.insert(.control) }
        if flags.contains(.maskAlternate) { held.insert(.option) }
        if flags.contains(.maskShift) { held.insert(.shift) }
        if flags.contains(.maskCommand) { held.insert(.command) }
        return held
    }

    // Never `maskAlphaShift`: it tracks the latch, killing every tap while Caps Lock is on.
    private static func hasOtherModifiers(in flags: CGEventFlags) -> Bool {
        flags.contains(.maskSecondaryFn)
    }

    // MARK: - Tap lifecycle

    private func installObserversIfNeeded() {
        guard sessionTokens.isEmpty else { return }
        // Fast user switching: another session owns the keyboard, so stop watching.
        let center = NSWorkspace.shared.notificationCenter
        sessionTokens = [
            NotificationToken(
                center.addObserver(
                    forName: NSWorkspace.sessionDidResignActiveNotification, object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sessionDidChange(active: false) }
                }, center: center),
            NotificationToken(
                center.addObserver(
                    forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sessionDidChange(active: true) }
                }, center: center)
        ]
    }

    private func sessionDidChange(active: Bool) {
        sessionActive = active
        resetDetectors()
        syncTapPresence()
    }

    private func syncTapPresence() {
        guard !bound.isEmpty, sessionActive else {
            tearDownTap()
            healthTicker?.unsubscribe(self)
            needsAccessibility = false
            return
        }
        healthTicker?.subscribe(self)
        installTapIfNeeded()
    }

    private func installTapIfNeeded() {
        guard tapPort == nil else { return }
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
        guard
            let port = installer.create(
                mask, modifierTapEventTapCallback, Unmanaged.passUnretained(self).toOpaque())
        else {
            if !loggedTapFailure {
                NSLog("BetterCast: Failed to create modifier event tap")
                loggedTapFailure = true
            }
            needsAccessibility = true
            return
        }
        loggedTapFailure = false
        tapPort = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        installer.enable(port, true)
        needsAccessibility = false
    }

    private func tearDownTap() {
        resetDetectors()
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let tapPort, CFMachPortIsValid(tapPort) {
            installer.enable(tapPort, false)
            CFMachPortInvalidate(tapPort)
        }
        tapPort = nil
    }

    /// Called when the system disables the tap; any half-tracked press is stale by then.
    func tapWasDisabled() {
        // The release may have been missed with it, so end the hold and keep what was said.
        finishHold()
        resetDetectors()
        if let tapPort { installer.enable(tapPort, true) }
    }

    /// One-second watchdog while something is bound. See docs/features/hotkeys.md#lifecycle.
    func healthCheck() {
        guard !bound.isEmpty, sessionActive else { return }
        guard let tapPort else { return installTapIfNeeded() }
        guard CFMachPortIsValid(tapPort) else {
            tearDownTap()
            return installTapIfNeeded()
        }
        guard !installer.isEnabled(tapPort) else { return }
        tapWasDisabled()
        if !installer.isEnabled(tapPort) {
            tearDownTap()
            needsAccessibility = true
        }
    }
}
