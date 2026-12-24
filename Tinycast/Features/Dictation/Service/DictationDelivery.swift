import Foundation

/// Puts finished words and drawings where they belong: an app, one of our fields or the clipboard.
@MainActor
final class DictationDelivery {
    private let settings: AppSettings
    private let library: DictationLibraryStore
    private let injector: TextInjector
    private let copyText: @MainActor (String) -> Void
    private let copyDrawings: @MainActor ([DictationPiece]) -> Void

    init(
        settings: AppSettings, library: DictationLibraryStore, injector: TextInjector,
        copyText: (@MainActor (String) -> Void)? = nil,
        copyDrawings: (@MainActor ([DictationPiece]) -> Void)? = nil
    ) {
        self.settings = settings
        self.library = library
        self.injector = injector
        self.copyText =
            copyText ?? { text in
                if library.library.options.keepsOutOfClipboardHistory {
                    Paster.copyString(text)
                } else {
                    Paster.copyPlainText(text)
                }
            }
        self.copyDrawings =
            copyDrawings ?? { pieces in
                DictationPasteboard.write(
                    pieces, isMarked: library.library.options.keepsOutOfClipboardHistory)
            }
    }

    private var typesText: Bool { library.library.options.typesText }

    /// Spacing and capitals to suit what is already in the field.
    func format(
        _ pieces: [DictationPiece], for session: DictationSession, isPasted: Bool
    ) -> [DictationPiece] {
        var hasText = false
        return pieces.compactMap { piece in
            guard let text = piece.text else { return piece }
            // An edited selection is exact; anything else has to sit well next to its neighbours.
            guard !session.editsSelection else { return text.isEmpty ? nil : piece }
            let formatted =
                hasText
                ? DictationTextFormatter.format(text, context: nil, adaptCapitalization: false)
                : DictationTextFormatter.format(
                    text, context: isPasted ? DictationInsertionContext.read(in: session.target) : nil,
                    adaptCapitalization: session.profile.adaptsCapitalization(
                        default: settings.dictationAdaptsCapitalization))
            guard !formatted.isEmpty else { return nil }
            defer { hasText = true }
            return .text(hasText ? " " + formatted : formatted)
        }
    }

    func copy(_ pieces: [DictationPiece]) {
        if pieces.contains(where: { $0.image != nil }) {
            copyDrawings(pieces)
        } else {
            copyText(pieces.compactMap(\.text).joined())
        }
    }

    func paste(
        _ pieces: [DictationPiece], for session: DictationSession,
        isValid: @escaping @MainActor () -> Bool, onDelivered: @escaping @MainActor () -> Void,
        onFailed: @escaping @MainActor () -> Void
    ) {
        insert(
            pastable(pieces, for: session)[...], target: session.target, submits: session.submits,
            isValid: isValid, onDelivered: onDelivered, onFailed: onFailed)
    }

    func paste(_ text: String, to target: InjectionTarget, onFailed: @escaping @MainActor () -> Void) {
        insert(
            [.text(text)], target: target, submits: false, isValid: { true }, onDelivered: {},
            onFailed: onFailed)
    }

    /// A terminal takes no pictures, but the agents that run in one open a path they are given.
    private func pastable(_ pieces: [DictationPiece], for session: DictationSession) -> [DictationPiece] {
        guard !session.drawings.isEmpty,
            DictationAppCategory.terminal.matches(bundleID: session.bundleID, host: nil)
        else { return pieces }
        return [.text(DictationPiece.flattened(pieces, path: DictationPasteboard.temporaryPath))]
    }

    /// One after another, since a piece that didn't land must stop the ones behind it.
    private func insert(
        _ pieces: ArraySlice<DictationPiece>, target: InjectionTarget?, submits: Bool,
        isValid: @escaping @MainActor () -> Bool, onDelivered: @escaping @MainActor () -> Void,
        onFailed: @escaping @MainActor () -> Void
    ) {
        guard let piece = pieces.first else {
            onDelivered()
            return
        }
        let rest = pieces.dropFirst()
        let submitsNow = submits && rest.isEmpty
        let next: @MainActor () -> Void = { [weak self] in
            self?.insert(
                rest, target: target, submits: submits, isValid: isValid, onDelivered: onDelivered,
                onFailed: onFailed)
        }
        switch piece {
        case .text(let text):
            injector.deliver(
                InjectedText(text, isTyped: typesText, submits: submitsNow), target: target,
                expectedKeyword: nil, keywordLength: 0, automaticGeneration: nil, isValid: isValid,
                onDelivered: next, onFailed: onFailed)
        case .drawing(let image):
            injector.deliver(
                png: image, target: target, submits: submitsNow, isValid: isValid, onDelivered: next,
                onFailed: onFailed)
        }
    }
}
