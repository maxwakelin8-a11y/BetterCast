import AppKit
import Testing

@testable import Tinycast

extension DictationSuite {
    @MainActor
    @Suite("Controls", .timeLimit(.minutes(1)))
    struct DictationControlTests {
        @Test func onlyTheChosenButtonIsHeldBack() {
            let monitor = DictationMouseMonitor()
            var events: [String] = []
            monitor.onPress = { events.append("press") }
            monitor.onRelease = { events.append("release") }
            #expect(!monitor.claims(.otherMouseDown, button: 3))
            monitor.watch(3)
            defer { monitor.watch(nil) }

            #expect(!monitor.claims(.otherMouseUp, button: 3))
            #expect(!monitor.claims(.otherMouseDown, button: 2))
            #expect(monitor.claims(.otherMouseDown, button: 3))
            #expect(monitor.claims(.otherMouseDragged, button: 3))
            #expect(monitor.claims(.otherMouseUp, button: 3))
            #expect(events == ["press", "release"])
        }

        @Test(arguments: [0, 1]) func theMainButtonsCannotBeTaken(_ button: Int) {
            let monitor = DictationMouseMonitor()
            monitor.watch(button)
            #expect(!monitor.claims(.otherMouseDown, button: button))
        }

        @Test func losingTheButtonMidPressEndsThePress() {
            let monitor = DictationMouseMonitor()
            var releases = 0
            monitor.onRelease = { releases += 1 }
            monitor.watch(4)
            #expect(monitor.claims(.otherMouseDown, button: 4))
            monitor.watch(nil)
            #expect(releases == 1)
        }

        @Test func aQuickClickKeepsRecordingUntilTheNext() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            recording.coordinator.mousePressed()
            recording.coordinator.mouseReleased()
            await recording.coordinator.startTask?.value
            #expect(recording.capture.isRecording)
            #expect(recording.coordinator.status == .recording)

            recording.coordinator.mousePressed()
            recording.coordinator.mouseReleased()
            try await recording.finishTranscript("Clicked")
            #expect(recording.output.copies == ["Clicked"])
        }

        @Test func holdingTheButtonTalks() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            recording.coordinator.mousePressed()
            await recording.coordinator.startTask?.value
            try await Task.sleep(for: .milliseconds(320))
            recording.coordinator.mouseReleased()
            try await recording.finishTranscript("Held")
            #expect(recording.output.copies == ["Held"])
        }
    }
}
