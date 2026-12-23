import AppKit
import DictationCore
import Testing

@testable import Tinycast

extension DictationSuite {
    @MainActor
    @Suite("Hold", .timeLimit(.minutes(1)))
    struct DictationHoldTests {
        private func recording(preset: DictationProfile.Preset = .voiceToText) throws -> DictationRecording {
            let recording = try DictationRecording(preset: preset)
            recording.settings.dictationMode = .pushToTalk
            recording.settings.dictationPlaysSounds = false
            recording.hotKeys.setBinding(.globe, for: .dictation)
            return recording
        }

        private func arm(_ recording: DictationRecording) async throws {
            recording.coordinator.armed()
            await (try #require(recording.coordinator.startTask)).value
            try #require(recording.capture.isRecording)
        }

        @Test func armingRecordsWithoutBeingSeenOrHeard() async throws {
            let recording = try recording()
            defer { recording.shutdown() }
            try await arm(recording)

            #expect(!recording.panel.isVisible)
            #expect(recording.output.audio.isEmpty)
            #expect(recording.coordinator.status == .idle)
            #expect(!recording.coordinator.isRunning)

            recording.coordinator.pressed()
            #expect(recording.panel.isVisible)
            #expect(recording.output.audio == [.duck])
            #expect(recording.coordinator.status == .recording)
        }

        @Test func releasingAHoldTranscribes() async throws {
            let recording = try recording()
            defer { recording.shutdown() }
            try await arm(recording)
            recording.coordinator.pressed()
            recording.coordinator.released()
            try await recording.finishTranscript("Spoken words")
            #expect(recording.output.copies == ["Spoken words"])
            #expect(!recording.panel.isVisible)
        }

        @Test func aSingleTapLeavesNothingBehind() async throws {
            let recording = try recording()
            defer { recording.shutdown() }
            try await arm(recording)
            #expect(!recording.coordinator.tapped(completesDouble: false))
            await recording.coordinator.stopTask?.value
            #expect(!recording.capture.isRecording)
            #expect(recording.output.messages.isEmpty)
        }

        @Test func aDoubleTapRecordsUntilTheNextTap() async throws {
            let recording = try recording()
            defer { recording.shutdown() }
            try await arm(recording)
            #expect(recording.coordinator.tapped(completesDouble: true))
            #expect(recording.panel.isVisible)

            recording.coordinator.released()
            recording.coordinator.holdCancelled()
            #expect(recording.capture.isRecording)

            recording.coordinator.armed()
            #expect(recording.coordinator.tapped(completesDouble: false))
            try await recording.finishTranscript("Hands free")
            #expect(recording.output.copies == ["Hands free"])
        }

        @Test func anotherShortcutOnTheSameKeyDiscardsTheHold() async throws {
            let recording = try recording()
            defer { recording.shutdown() }
            try await arm(recording)
            recording.coordinator.pressed()
            recording.coordinator.holdCancelled()
            await recording.coordinator.stopTask?.value
            #expect(!recording.capture.isRecording)
            #expect(!recording.panel.isVisible)
            #expect(recording.coordinator.status == .idle)
        }

        @Test func aNewHoldWaitsForTheDiscardedOneToLetGoOfTheMicrophone() async throws {
            let recording = try recording()
            defer { recording.shutdown() }
            try await arm(recording)
            recording.coordinator.holdCancelled()
            try await arm(recording)
            recording.coordinator.pressed()
            recording.coordinator.released()
            try await recording.finishTranscript("Second try")
            #expect(recording.output.copies == ["Second try"])
        }

        @Test func aModesOwnShortcutRecordsInItAndThenFinishes() async throws {
            let recording = try recording(preset: .message)
            defer { recording.shutdown() }
            let plain = DictationProfile(name: "Plain", preset: .voiceToText)
            recording.library.update { $0.profiles.append(plain) }

            recording.coordinator.toggle(mode: plain.id)
            await (try #require(recording.coordinator.startTask)).value
            #expect(recording.panel.state.mode?.name == "Plain")
            #expect(recording.library.library.activeProfile.name != "Plain")
            recording.coordinator.toggle(mode: plain.id)
            try await recording.finishTranscript("Word for word")
            #expect(recording.output.copies == ["Word for word"])
        }

        @Test func changingModeWhileRecordingKeepsTheRecording() async throws {
            let recording = try recording(preset: .message)
            defer { recording.shutdown() }
            let plain = DictationProfile(name: "Plain", preset: .voiceToText)
            recording.library.update { $0.profiles.append(plain) }

            recording.coordinator.startHandsFree()
            await (try #require(recording.coordinator.startTask)).value
            recording.coordinator.cycleMode()
            #expect(recording.panel.state.mode?.id == plain.id)
            #expect(recording.library.library.activeProfileID == plain.id)
            #expect(recording.capture.isRecording)
            recording.coordinator.finish()
            try await recording.finishTranscript("Still here")
            #expect(recording.output.copies == ["Still here"])
        }

        @Test func aPasteThatFailsLeavesTheWordsOnTheClipboard() async throws {
            let recording = try recording()
            defer { recording.shutdown() }
            recording.settings.dictationDestination = .paste
            recording.coordinator.startHandsFree()
            await (try #require(recording.coordinator.startTask)).value
            recording.coordinator.finish()
            try await recording.finishTranscript("Do not lose me")
            #expect(recording.output.copies == ["Do not lose me"])
            #expect(recording.output.messages.count == 1)
        }
    }
}
