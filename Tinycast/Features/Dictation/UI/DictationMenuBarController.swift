import AVFoundation
import AppKit

/// The menu bar item: a click records, and its dot says what dictation is doing.
@MainActor
final class DictationMenuBarController: NSObject, NSMenuDelegate {
    private unowned let dictation: DictationCoordinator
    private unowned let history: DictationHistoryCoordinator
    private let settings: AppSettings
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let dot = StatusDot()

    init(
        dictation: DictationCoordinator, history: DictationHistoryCoordinator, settings: AppSettings
    ) {
        self.dictation = dictation
        self.history = history
        self.settings = settings
        super.init()
        status.autosaveName = "Dictation"
        menu.delegate = self
        guard let button = status.button else { return }
        button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        button.target = self
        button.action = #selector(click)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.addSubview(dot)
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: StatusDot.diameter),
            dot.heightAnchor.constraint(equalToConstant: StatusDot.diameter),
            dot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -Theme.Spacing.xxs),
            dot.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -Theme.Spacing.xs)
        ])
        showStatus()
    }

    func remove() {
        menu.cancelTracking()
        NSStatusBar.system.removeStatusItem(status)
    }

    func showStatus() {
        dot.color = Self.color(of: dictation.status)
        status.button?.setAccessibilityLabel(Self.label(of: dictation.status))
        status.button?.toolTip = Self.label(of: dictation.status)
    }

    static func color(of status: DictationCoordinator.Status) -> NSColor? {
        switch status {
        case .idle: nil
        case .loading: .systemYellow
        case .recording: .systemRed
        case .processing: .systemBlue
        case .done: .systemGreen
        }
    }

    private static func label(of status: DictationCoordinator.Status) -> String {
        switch status {
        case .idle: String(localized: "Dictation")
        case .loading: String(localized: "Dictation: getting ready")
        case .recording: String(localized: "Dictation: recording")
        case .processing: String(localized: "Dictation: transcribing")
        case .done: String(localized: "Dictation: done")
        }
    }

    @objc private func click(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent,
            event.type == .rightMouseUp || !event.modifierFlags.isDisjoint(with: [.control, .option])
        else { return dictation.toggleHandsFree() }
        // Attached only for this click, so a plain click stays free to record.
        status.menu = menu
        sender.performClick(nil)
        status.menu = nil
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        let dictation = dictation
        let history = history
        menu.removeAllItems()
        menu.addItem(
            ClosureMenuItem(
                dictation.isRunning
                    ? String(localized: "Finish Dictation") : String(localized: "Start Dictation"),
                symbol: dictation.isRunning ? "stop.fill" : "mic"
            ) { dictation.toggleHandsFree() })
        menu.addItem(
            ClosureMenuItem(
                CommandID.drawOnScreen.name, symbol: CommandID.drawOnScreen.sfSymbol
            ) { dictation.toggleDrawing() })
        menu.addItem(.separator())
        menu.addItem(
            ClosureMenuItem(String(localized: "Transcribe File…"), symbol: "waveform.badge.plus") {
                history.chooseFiles()
            })
        menu.addItem(
            ClosureMenuItem(
                CommandID.pasteLastDictation.name, symbol: CommandID.pasteLastDictation.sfSymbol
            ) { dictation.pasteLast() })
        menu.addItem(
            ClosureMenuItem(CommandID.dictationHistory.name, symbol: "clock.arrow.circlepath") {
                history.show()
            })
        menu.addItem(.separator())
        menu.addItem(submenu(String(localized: "Mode"), symbol: "slider.horizontal.3", items: modes()))
        menu.addItem(submenu(String(localized: "Microphone"), symbol: "mic", items: microphones()))
        menu.addItem(.separator())
        menu.addItem(
            ClosureMenuItem(String(localized: "Dictation Settings…"), symbol: "gearshape") {
                dictation.openSettings()
            })
    }

    private func submenu(_ title: String, symbol: String, items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        let submenu = NSMenu()
        items.forEach(submenu.addItem)
        item.submenu = submenu
        return item
    }

    private func modes() -> [NSMenuItem] {
        let library = dictation.library.library
        return library.profiles.map { mode in
            let item = ClosureMenuItem(mode.title, symbol: mode.symbol) { [dictation] in
                dictation.selectMode(mode.id)
            }
            item.state = mode.id == library.activeProfile.id ? .on : .off
            return item
        }
    }

    private func microphones() -> [NSMenuItem] {
        let choice = { [settings] (title: String, id: String?) in
            let item = ClosureMenuItem(title) { settings.dictationMicrophone = id }
            item.state = settings.dictationMicrophone == id ? .on : .off
            return item
        }
        let microphones = DictationCapture.microphones
        return [choice(String(localized: "System default"), nil)]
            + (microphones.isEmpty ? [] : [.separator()])
            + microphones.map { choice($0.localizedName, $0.uniqueID) }
    }
}

/// Beside the icon rather than part of it, so the icon can stay a template the menu bar tints.
private final class StatusDot: NSView {
    static let diameter: CGFloat = 6

    var color: NSColor? {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
