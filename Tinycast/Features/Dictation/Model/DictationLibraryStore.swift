import Foundation

/// Owns the modes, vocabulary and options. Without a directory it lives in memory only.
@MainActor
@Observable
final class DictationLibraryStore {
    private(set) var library = DictationLibrary()
    /// False when the file wouldn't read; every change then refuses rather than overwrite it.
    private(set) var isAvailable = true
    @ObservationIgnored var onChange: ((DictationLibrary) -> Void)?

    private let fileURL: URL?

    init(directory: URL? = nil) {
        fileURL = directory?.appending(path: "dictation.json", directoryHint: .notDirectory)
    }

    func load() {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        guard let data = try? Data(contentsOf: fileURL),
            let decoded = try? JSONDecoder().decode(DictationLibrary.self, from: data)
        else {
            isAvailable = false
            return
        }
        isAvailable = true
        if decoded != library { library = decoded }
    }

    @discardableResult
    func update(_ change: (inout DictationLibrary) -> Void) -> Bool {
        guard isAvailable else { return false }
        var updated = library
        change(&updated)
        guard updated != library else { return true }
        guard persist(updated) else { return false }
        library = updated
        onChange?(updated)
        return true
    }

    private func persist(_ library: DictationLibrary) -> Bool {
        guard let fileURL else { return true }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(library) else { return false }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: fileURL, options: .atomic)) != nil
    }
}
