import DictationCore
import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Recording window")
    @MainActor
    struct PanelLayoutTests {
        typealias Layout = DictationDisplayState.Layout

        @Test(
            "What shows follows the style, the phase and the words",
            arguments: [
                (.classic, .listening, "", false, .classic),
                (.classic, .listening, "hello", false, .classicText),
                (.mini, .transcribing, "hello", false, .mini),
                (.classic, .idle, "", false, nil),
                (.classic, .idle, "", true, .pill),
                (.mini, .idle, "", true, .pill),
                (.hidden, .listening, "hello", true, nil)
            ] as [(DictationPanelStyle, DictationDisplayState.Phase, String, Bool, Layout?)])
        func layout(
            style: DictationPanelStyle, phase: DictationDisplayState.Phase, text: String, stays: Bool,
            expected: Layout?
        ) {
            let state = DictationDisplayState()
            state.style = style
            state.phase = phase
            state.text = text
            state.staysVisible = stays
            #expect(state.layout == expected)
        }

        @Test("The pill opens under the pointer, and the discard question always shows")
        func hoverAndQuestion() {
            let state = DictationDisplayState()
            state.staysVisible = true
            state.isHovering = true
            #expect(state.layout == .resting)
            state.style = .hidden
            state.asksToDiscard = true
            #expect(state.layout == .question)
        }
    }

    @Suite("History window")
    @MainActor
    struct HistoryCoordinatorTests {
        private let recording: DictationRecording
        private let scratch: ScratchDirectory
        private let store: DictationHistoryStore
        private let history: DictationHistoryCoordinator

        init() throws {
            recording = try DictationRecording(preset: .voiceToText)
            scratch = try ScratchDirectory("dictation-history-window")
            store = DictationHistoryStore(directory: scratch.url.appending(path: "entries"))
            let output = recording.output
            history = DictationHistoryCoordinator(
                store: store, dictation: recording.coordinator, activation: nil,
                copyText: { output.copies.append($0) },
                showMessage: { message, _ in output.messages.append(message) })
        }

        private func audioFile() throws -> URL {
            let url = scratch.url.appending(path: "talk.m4a")
            try DictationAudioFile.write(Speech.tone(seconds: 1), to: url)
            return url
        }

        @Test("A file becomes an entry with its audio, and can be done over")
        func transcribesAFile() async throws {
            let url = try audioFile()
            async let answered: Void = recording.nextTranscript().finish("hello from a file")
            let record = try await history.transcribe(url)
            try await answered
            await store.drain()
            #expect(record.source == .file)
            #expect(record.fileName == "talk.m4a")
            #expect(record.transcript == "hello from a file")
            #expect(store.records.map(\.id) == [record.id])
            let kept = try #require(store.records.first)
            #expect(store.audioURL(for: kept) != nil)

            var other = DictationProfile(name: "Other", preset: .voiceToText)
            other.name = "Other"
            async let again: Void = recording.nextTranscript().finish("heard again")
            history.process(kept, with: other)
            #expect(history.reworking == [record.id])
            try await again
            while history.reworking.contains(record.id) { await Task.yield() }
            #expect(store.records.first?.transcript == "heard again")
            #expect(store.records.first?.profileName == "Other")
            recording.shutdown()
        }

        @Test("The last dictation can be had again, but a file's transcript isn't one")
        func pastesTheLastDictation() {
            recording.coordinator.pasteLast()
            #expect(recording.output.copies.isEmpty)
            #expect(recording.output.messages.count == 1)
            var spoken = DictationRecord()
            spoken.text = "Said a minute ago."
            spoken.date = .now.addingTimeInterval(-60)
            var file = DictationRecord()
            file.source = .file
            file.text = "A long meeting."
            recording.history.add(spoken)
            recording.history.add(file)
            recording.coordinator.pasteLast()
            #expect(recording.output.copies == ["Said a minute ago."])
            recording.shutdown()
        }

        @Test("Nothing is kept when history is off")
        func keepsNothing() async throws {
            recording.library.update { $0.options.textRetention = .none }
            let url = try audioFile()
            async let answered: Void = recording.nextTranscript().finish("private words")
            let record = try await history.transcribe(url)
            try await answered
            #expect(record.transcript == "private words")
            #expect(store.records.isEmpty)
            recording.shutdown()
        }

        @Test("Copying several joins them oldest first, and deleting clears the selection")
        func copiesAndDeletes() {
            var older = DictationRecord()
            older.date = .now.addingTimeInterval(-60)
            older.text = "first"
            var newer = DictationRecord()
            newer.text = "second"
            store.add(older)
            store.add(newer)
            history.copy([older.id, newer.id])
            #expect(recording.output.copies == ["first\n\nsecond"])
            history.query = "SEC"
            #expect(history.visible.map(\.id) == [newer.id])
            history.selection = [older.id, newer.id]
            history.delete([older.id])
            #expect(history.selection == [newer.id])
            #expect(store.records.map(\.id) == [newer.id])
        }

        @Test(arguments: [
            ("/a/talk.m4a", true), ("/a/clip.mov", true), ("/a/notes.txt", false), ("/a/none", false)
        ])
        func onlyMediaIsTranscribed(_ path: String, _ expected: Bool) {
            #expect(DictationHistoryCoordinator.canTranscribe(URL(filePath: path)) == expected)
        }
    }
}
