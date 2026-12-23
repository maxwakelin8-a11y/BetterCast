import AppKit

/// An `NSMenuItem` that runs a closure, so a menu built per open needs no selector per row.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(
        _ title: String, symbol: String? = nil, key: String = "",
        modifiers: NSEvent.ModifierFlags = .command, _ run: @escaping () -> Void
    ) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
        image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func runAction() { run() }
}
