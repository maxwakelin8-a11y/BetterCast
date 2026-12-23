import AppKit
@preconcurrency import ApplicationServices
import SystemConfiguration

/// Reads what is around the caret: the app, its window and page, the field and what is selected.
nonisolated enum DictationContextReader {
    @MainActor
    static func read(_ target: InjectionTarget?) async -> DictationContext {
        var context = DictationContext()
        context.userName = NSFullUserName()
        context.computerName = SCDynamicStoreCopyComputerName(nil, nil) as String?
        if let editor = target?.ownEditor {
            context.applicationName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            context.bundleID = Bundle.main.bundleIdentifier
            context.windowTitle = editor.window?.title
            context.fieldText = editor.string
            let selection = editor.injectableSelection
            context.selection = selection.isEmpty ? nil : selection
            return context
        }
        guard let app = target?.externalApp else { return context }
        context.applicationName = app.localizedName
        context.bundleID = app.bundleIdentifier
        return await reading(app, into: context)
    }

    /// Another app can take a second to answer, which must not hold up the recording.
    @concurrent
    private static func reading(
        _ app: NSRunningApplication, into context: DictationContext
    ) async -> DictationContext {
        var context = context
        do {
            guard let element = try AccessibilityText.focusedElement(in: app) else { return context }
            context.selection = AccessibilityText.read(in: app).text
            context.fieldText = try AccessibilityText.attribute(kAXValueAttribute, in: element) as? String
            let window = try self.element(kAXWindowAttribute, in: element)
            if let window {
                context.windowTitle =
                    try AccessibilityText.attribute(kAXTitleAttribute, in: window) as? String
            }
            context.address = try address(around: element, window: window)
        } catch {}
        return context
    }

    /// The outermost page wins, since a comment box is often a frame with an address of its own.
    private static func address(
        around element: AXUIElement, window: AXUIElement?
    ) throws(AccessibilityText.Refusal) -> String? {
        var current: AXUIElement? = element
        var found: String?
        for _ in 0..<60 {
            guard let element = current else { break }
            if try AccessibilityText.attribute(kAXRoleAttribute, in: element) as? String == "AXWebArea",
                let url = try AccessibilityText.attribute(kAXURLAttribute, in: element) as? URL
            {
                found = url.absoluteString
            }
            current = try self.element(kAXParentAttribute, in: element)
        }
        if let found { return webAddress(found) }
        guard let window else { return nil }
        return webAddress(try AccessibilityText.attribute(kAXDocumentAttribute, in: window) as? String)
    }

    private static func webAddress(_ address: String?) -> String? {
        guard let address, address.hasPrefix("http://") || address.hasPrefix("https://") else { return nil }
        return address
    }

    private static func element(
        _ name: String, in element: AXUIElement
    ) throws(AccessibilityText.Refusal) -> AXUIElement? {
        guard let value = try AccessibilityText.attribute(name, in: element),
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }
}
