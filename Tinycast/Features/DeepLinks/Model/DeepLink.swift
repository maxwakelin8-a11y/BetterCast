import Foundation

/// A `tinycast://` link. See deeplinks.md.
enum DeepLink: Equatable, Sendable {
    case launcher(fallbackText: String?)
    /// `<kind>/<id>` for the launcher row `<kind>:<id>`, run as its shortcut would be.
    case entry(HotKeyAction, DeepLinkInput)
    /// A pane by its slug; nil opens Settings where it was left.
    case settings(slug: String?)
    /// A note by its file name, which is all a note is known by.
    case note(name: String)
    case chat(id: UUID)
    case windowSize(CustomWindowSize)
    case dictation(Dictation)

    enum Dictation: Equatable, Sendable {
        case toggle, start, stop, history
        /// By the ID or the name a mode has.
        case mode(key: String)
    }

    static let searchHost = "search"
    static let windowSizeHost = "window-size"
    private static let noteHost = "note"
    private static let chatHost = "chat"
    private static let recordHost = "record"
    private static let modeHost = "mode"
    private static let historyHost = "history"

    init?(url: URL, scheme: String) {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let input = DeepLinkInput(queryItems: items),
            let link = Self.link(
                host: url.host(percentEncoded: false)?.lowercased() ?? "",
                path: String(url.path(percentEncoded: false).dropFirst()), input: input,
                key: items.first { $0.name == "key" }?.value)
        else { return nil }
        if case .entry(.extensionCommand, _) = link, !items.isEmpty {
            guard items.count == 1, !input.isEmpty, input.context == nil else { return nil }
        }
        self = link
    }

    /// Nil for a row no link can run, so a copied link always resolves.
    static func url(forEntryID entryID: String, scheme: String, input: DeepLinkInput = .none) -> URL? {
        guard HotKeyAction(entryID: entryID) != nil,
            let colon = entryID.firstIndex(of: ":")
        else { return nil }
        return url(
            scheme: scheme, host: String(entryID[..<colon]),
            path: String(entryID[entryID.index(after: colon)...]), input: input)
    }

    static func url(forNote name: String, scheme: String) -> URL? {
        url(scheme: scheme, host: noteHost, path: name, input: .none)
    }

    static func url(forChat id: UUID, scheme: String) -> URL? {
        url(scheme: scheme, host: chatHost, path: id.uuidString.lowercased(), input: .none)
    }

    private static func url(scheme: String, host: String, path: String, input: DeepLinkInput) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/" + path
        let items = input.percentEncodedQueryItems
        if !items.isEmpty {
            components.percentEncodedQueryItems = items
            guard let decoded = components.queryItems,
                decoded.allSatisfy({ ($0.value?.utf8.count ?? 0) <= DeepLinkInput.maximumParameterBytes })
            else { return nil }
        }
        return components.url
    }

    private static func link(host: String, path: String, input: DeepLinkInput, key: String?) -> DeepLink? {
        switch (host, path.isEmpty) {
        case ("", true), (searchHost, true):
            return .launcher(fallbackText: input.fallbackText)
        case ("settings", false):
            return path.contains("/") ? nil : .settings(slug: path.lowercased())
        case ("settings", true):
            return .settings(slug: nil)
        case (recordHost, _):
            return recording(path).map { .dictation($0) }
        case (historyHost, true):
            return .dictation(.history)
        case (modeHost, true):
            guard let key, !key.isEmpty, key.utf8.count <= DeepLinkInput.maximumParameterBytes
            else { return nil }
            return .dictation(.mode(key: key))
        case (noteHost, false):
            return path.contains("/") || path == "." || path == ".." ? nil : .note(name: path)
        case (chatHost, false):
            return UUID(uuidString: path).map { .chat(id: $0) }
        case (windowSizeHost, true):
            guard case .named(let fields)? = input.arguments else { return nil }
            return CustomWindowSize(linkFields: fields).map { .windowSize($0) }
        case (_, true):
            return nil
        default:
            return HotKeyAction(entryID: host + ":" + path).map { .entry($0, input) }
        }
    }

    private static func recording(_ path: String) -> Dictation? {
        switch path.lowercased() {
        case "": .toggle
        case "start": .start
        case "stop": .stop
        default: nil
        }
    }
}
