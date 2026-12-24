import DictationCore
import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Library file")
    @MainActor
    struct LibraryStoreTests {
        @Test("Changes survive a reload and are announced once")
        func changesSurvive() throws {
            let scratch = try ScratchDirectory("dictation-library")
            let store = DictationLibraryStore(directory: scratch.url)
            store.load()
            var announced = 0
            store.onChange = { _ in announced += 1 }
            #expect(store.update { $0.options.typesText = true })
            #expect(store.update { $0.options.typesText = true })
            #expect(announced == 1)

            let other = DictationLibraryStore(directory: scratch.url)
            other.load()
            #expect(other.library == store.library)
        }

        @Test("An unreadable file is never overwritten")
        func unreadableFileIsKept() throws {
            let scratch = try ScratchDirectory("dictation-library")
            let file = scratch.url.appending(path: "dictation.json")
            try Data("not json".utf8).write(to: file)
            let store = DictationLibraryStore(directory: scratch.url)
            store.load()
            #expect(!store.isAvailable)
            #expect(!store.update { $0.options.typesText = true })
            #expect(try String(contentsOf: file, encoding: .utf8) == "not json")
        }
    }

    @Suite("History")
    @MainActor
    struct HistoryStoreTests {
        private func record(daysAgo: Double, now: Date = .now) -> DictationRecord {
            var record = DictationRecord()
            record.date = now.addingTimeInterval(-daysAgo * 86_400)
            record.text = "Entry \(daysAgo)"
            return record
        }

        @Test("Entries, audio and drawings are written and read back newest first")
        func roundTrip() async throws {
            let scratch = try ScratchDirectory("dictation-history")
            let store = DictationHistoryStore(directory: scratch.url)
            let older = record(daysAgo: 2)
            let newer = record(daysAgo: 1)
            store.add(newer)
            store.add(older, samples: Speech.tone(seconds: 1), drawings: [Data([1, 2, 3])])
            await store.drain()

            let reopened = DictationHistoryStore(directory: scratch.url)
            await reopened.load()
            #expect(reopened.records.map(\.id) == [newer.id, older.id])
            let kept = try #require(reopened.record(id: older.id))
            let audio = try #require(reopened.audioURL(for: kept))
            #expect(FileManager.default.fileExists(atPath: audio.path))
            #expect(kept.drawings.count == 1)
            #expect(reopened.audioURL(for: newer) == nil)
        }

        @Test("Audio can go sooner than the words")
        func pruning() async throws {
            let scratch = try ScratchDirectory("dictation-history")
            let store = DictationHistoryStore(directory: scratch.url)
            let old = record(daysAgo: 40)
            let recent = record(daysAgo: 1)
            for entry in [old, recent] { store.add(entry, samples: Speech.tone(seconds: 1)) }
            store.prune(text: .forever, audio: .month)
            #expect(store.record(id: old.id)?.hasAudio == false)
            #expect(store.record(id: recent.id)?.hasAudio == true)
            store.prune(text: .month, audio: .month)
            await store.drain()
            #expect(store.records.map(\.id) == [recent.id])
            #expect(!FileManager.default.fileExists(atPath: store.folder(for: old.id).path))
        }
    }

    @Suite("Audio files")
    struct AudioFileTests {
        @Test("A saved recording reads back at the same length")
        func roundTrip() async throws {
            let scratch = try ScratchDirectory("dictation-audio")
            let url = scratch.url.appending(path: "audio.m4a")
            try DictationAudioFile.write(Speech.tone(seconds: 3), to: url)
            let file = try await DictationAudioFile.open(url)
            var count = 0
            while case let part = try file.read(16_000), !part.isEmpty { count += part.count }
            #expect(abs(count - 48_000) < 4_000)
        }

        @Test("A file with no audio says so")
        func notAudio() async throws {
            let scratch = try ScratchDirectory("dictation-audio")
            let url = scratch.url.appending(path: "notes.txt")
            try Data("hello".utf8).write(to: url)
            await #expect(throws: DictationAudioFile.Failure.self) {
                _ = try await DictationAudioFile.open(url)
            }
        }
    }

    @Suite("Conditioning audio")
    struct ConditionerTests {
        @Test("Silence is not worth transcribing")
        func silence() {
            let audio = DictationAudioConditioner.condition(
                Speech.silence(seconds: 3), removesSilence: true, normalizes: false)
            #expect(audio == nil)
        }

        @Test("A long pause shrinks, and times still point at the recording")
        func longPause() throws {
            let samples = Speech.tone(seconds: 2) + Speech.silence(seconds: 5) + Speech.tone(seconds: 2)
            let audio = try #require(
                DictationAudioConditioner.condition(samples, removesSilence: true, normalizes: false))
            #expect(audio.samples.count < samples.count - 4 * 16_000)
            let end = Double(audio.samples.count) / 16_000
            #expect(abs(audio.recordingTime(end - 1) - 8) < 0.05)
            #expect(abs(audio.recordingTime(1) - 1) < 0.05)
        }

        @Test("Quiet speech is raised")
        func quietSpeech() throws {
            let samples = Speech.tone(seconds: 2, level: 0.05)
            let audio = try #require(
                DictationAudioConditioner.condition(samples, removesSilence: false, normalizes: true))
            #expect(try #require(audio.samples.max()) > 0.4)
        }
    }
}

enum Speech {
    static func tone(seconds: Double, level: Float = 0.3) -> [Float] {
        (0..<Int(seconds * 16_000)).map { level * sin(Float($0) * 0.17) }
    }

    /// A quiet room, the same one every time.
    static func noise(seconds: Double, level: Float = 0.002) -> [Float] {
        var generator: UInt32 = 1
        return (0..<Int(seconds * 16_000)).map { _ in
            generator = generator &* 1_664_525 &+ 1_013_904_223
            return level * (Float(generator >> 16) / 32_768 - 1)
        }
    }

    static func silence(seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * 16_000))
    }
}
