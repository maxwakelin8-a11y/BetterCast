import AppKit

/// Words and drawings on the clipboard, in each form the app they end up in might read.
@MainActor
enum DictationPasteboard {
    static func write(
        _ pieces: [DictationPiece], isMarked: Bool, to pasteboard: NSPasteboard = .general
    ) {
        let images = pieces.compactMap(\.image)
        let first = NSPasteboardItem()
        let text = pieces.compactMap(\.text).joined()
        if !text.isEmpty { first.setString(text, forType: .string) }
        if let document = document(pieces) { first.setData(document, forType: .rtfd) }
        if let image = images.first { first.setData(image, forType: .png) }
        if isMarked { first.setData(Data(), forType: ClipboardManager.internalType) }
        let others = images.dropFirst().map { image in
            let item = NSPasteboardItem()
            item.setData(image, forType: .png)
            return item
        }
        pasteboard.clearContents()
        pasteboard.writeObjects([first] + others)
    }

    /// Free of spaces, so a shell reads it as one word.
    static func temporaryPath(for image: Data) -> String? {
        let name = "dictation-\(UUID().uuidString.prefix(8).lowercased()).png"
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        return (try? image.write(to: url)) == nil ? nil : url.path
    }

    private static func document(_ pieces: [DictationPiece]) -> Data? {
        let document = NSMutableAttributedString()
        for piece in pieces {
            switch piece {
            case .text(let text):
                document.append(NSAttributedString(string: text))
            case .drawing(let image):
                let file = FileWrapper(regularFileWithContents: image)
                file.preferredFilename = "Drawing.png"
                let attachment = NSTextAttachment(fileWrapper: file)
                document.append(NSAttributedString(string: document.length > 0 ? "\n" : ""))
                document.append(NSAttributedString(attachment: attachment))
                document.append(NSAttributedString(string: "\n"))
            }
        }
        return document.rtfd(from: NSRange(location: 0, length: document.length), documentAttributes: [:])
    }
}
