import DictationCore
import Foundation

/// Every dictation kept on this Mac, a folder each: its details, its audio and any drawings.
@MainActor
@Observable
final class DictationHistoryStore {
    /// Newest first.
    private(set) var records: [DictationRecord] = []
    @ObservationIgnored private let files: DictationHistoryFiles
    @ObservationIgnored private var work: Task<Void, Never>?

    init(directory: URL) { files = DictationHistoryFiles(directory: directory) }

    var directory: URL { files.directory }

    func load() async {
        await drain()
        let files = files
        let loaded = await Task.detached { files.load() }.value
        let known = Set(records.map(\.id))
        records = (records + loaded.filter { !known.contains($0.id) }).sorted { $0.date > $1.date }
    }

    func record(id: UUID) -> DictationRecord? { records.first { $0.id == id } }

    func add(_ record: DictationRecord, samples: [Float] = [], drawings: [Data] = []) {
        var record = record
        record.hasAudio = !samples.isEmpty
        record.drawings = drawings.indices.map { "drawing-\($0 + 1).png" }
        let index = records.firstIndex { $0.date <= record.date } ?? records.endIndex
        records.insert(record, at: index)
        enqueue { [record] files in files.save(record, samples: samples, drawings: drawings) }
    }

    func update(_ record: DictationRecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        records[index] = record
        enqueue { files in files.save(record) }
    }

    func delete(_ ids: Set<UUID>) {
        records.removeAll { ids.contains($0.id) }
        enqueue { files in ids.forEach(files.delete) }
    }

    /// Text goes with its whole entry; audio alone can go sooner and leave the words behind.
    func prune(text: DictationRetention, audio: DictationRetention, now: Date = .now) {
        delete(Set(records.filter { !text.keeps($0.date, now: now) }.map(\.id)))
        for record in records where record.hasAudio && !audio.keeps(record.date, now: now) {
            var silent = record
            silent.hasAudio = false
            update(silent)
            enqueue { files in files.deleteAudio(record.id) }
        }
    }

    func folder(for id: UUID) -> URL { files.folder(id) }

    func audioURL(for record: DictationRecord) -> URL? {
        record.hasAudio ? files.audio(record.id) : nil
    }

    func drain() async {
        while let current = work {
            await current.value
            if work == current { work = nil }
        }
    }

    private func enqueue(_ operation: @escaping @Sendable (DictationHistoryFiles) -> Void) {
        let previous = work
        let files = files
        work = Task.detached(priority: .utility) {
            await previous?.value
            operation(files)
        }
    }
}

nonisolated struct DictationHistoryFiles: Sendable {
    let directory: URL

    func folder(_ id: UUID) -> URL {
        directory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    func audio(_ id: UUID) -> URL { folder(id).appending(path: "audio.m4a") }

    func load() -> [DictationRecord] {
        let folders =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: "entry.json")) else { return nil }
            return try? Self.decoder.decode(DictationRecord.self, from: data)
        }
    }

    func save(_ record: DictationRecord, samples: [Float] = [], drawings: [Data] = []) {
        let folder = folder(record.id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !samples.isEmpty { try? DictationAudioFile.write(samples, to: audio(record.id)) }
        for (name, data) in zip(record.drawings, drawings) {
            try? data.write(to: folder.appending(path: name))
        }
        guard let data = try? Self.encoder.encode(record) else { return }
        try? data.write(to: folder.appending(path: "entry.json"), options: .atomic)
    }

    func delete(_ id: UUID) { try? FileManager.default.removeItem(at: folder(id)) }
    func deleteAudio(_ id: UUID) { try? FileManager.default.removeItem(at: audio(id)) }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
