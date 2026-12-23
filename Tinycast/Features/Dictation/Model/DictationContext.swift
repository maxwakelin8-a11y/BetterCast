import Foundation

/// What the Mac can tell a rewrite about where its text is going.
struct DictationContext: Codable, Equatable, Sendable {
    var applicationName: String?
    var bundleID: String?
    var windowTitle: String?
    /// The page's address in a browser; only ever used to choose a mode.
    var address: String?
    var fieldText: String?
    var selection: String?
    var clipboard: String?
    var userName: String?
    var computerName: String?

    static let maximumCharacters = 2_000

    /// Only what `profile` asks for leaves this value, whichever model reads it.
    func limited(to profile: DictationProfile) -> DictationContext {
        var result = self
        if !profile.usesApplication {
            result.applicationName = nil
            result.windowTitle = nil
            result.fieldText = nil
            result.computerName = nil
        }
        if !profile.usesSelection { result.selection = nil }
        if !profile.usesClipboard { result.clipboard = nil }
        if !profile.usesApplication, profile.preset != .mail { result.userName = nil }
        result.address = nil
        return result
    }

    func sections(date: Date, locale: Locale = .current) -> String {
        var application: [String] = []
        if let applicationName { application.append("App: \(applicationName)") }
        if let windowTitle, !windowTitle.isBlank { application.append("Window: \(windowTitle)") }
        if let fieldText, !fieldText.isBlank {
            application.append("Text already in the field:\n\(Self.end(of: fieldText))")
        }
        if let userName { application.append("User's name: \(userName)") }
        if let computerName { application.append("Computer: \(computerName)") }
        if !application.isEmpty {
            let style = Date.FormatStyle(date: .complete, time: .shortened, locale: locale)
            application.append("Now: \(date.formatted(style))")
        }
        var parts: [String] = []
        if !application.isEmpty {
            parts.append("Application Context:\n" + application.joined(separator: "\n"))
        }
        if let selection, !selection.isBlank {
            parts.append("Selected Text:\n<selected>\(selection)</selected>")
        }
        if let clipboard, !clipboard.isBlank {
            parts.append(
                "Clipboard Context:\n<clipboard>\(clipboard.prefix(Self.maximumCharacters))</clipboard>")
        }
        return parts.joined(separator: "\n\n")
    }

    /// The words nearest the caret say the most about what comes next.
    private static func end(of text: String) -> String { String(text.suffix(maximumCharacters)) }
}
