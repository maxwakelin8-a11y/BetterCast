import AppKit
import DictationCore
import SwiftUI
import Testing

@testable import Tinycast

extension DictationSuite {
    @MainActor
    @Suite("Field", .timeLimit(.minutes(1)))
    struct DictationFieldTests {
        @Test(arguments: [DictationMode.toggle, .pushToTalk])
        func fieldMicInsertsEvenWithCopyOnlyDestination(_ mode: DictationMode) async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            recording.settings.dictationMode = mode
            let editor = ComposerTextView()

            try await recording.start(editor)
            #expect(recording.coordinator.field?.editor == ObjectIdentifier(editor))
            recording.coordinator.toggle(into: editor)
            try await recording.finishTranscript("Spoken words")

            #expect(editor.string == "Spoken words")
            #expect(recording.output.copies.isEmpty)
            #expect(recording.coordinator.field == nil)
        }

        @Test func onlyTheOwningEditorCanCancelStartingOrActiveCapture() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            let editor = ComposerTextView()

            recording.coordinator.toggle(into: editor)
            recording.coordinator.cancel(in: editor)
            await recording.coordinator.stopTask?.value

            #expect(recording.capture.stopCount > 0)
            #expect(recording.coordinator.field == nil)
            #expect(!recording.capture.isRecording)

            try await recording.start(editor)
            recording.coordinator.cancel(in: ComposerTextView())
            #expect(recording.capture.isRecording)
            #expect(recording.coordinator.field?.editor == ObjectIdentifier(editor))

            recording.coordinator.cancel(in: editor)
            await recording.coordinator.stopTask?.value
            #expect(!recording.capture.isRecording)
        }

        @Test func switchingChatsDiscardsALateTranscriptInTheReusedEditor() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            let first = Draft("First draft")
            let second = Draft("Second draft")
            let surface = ComposerWindow(draft: first, coordinator: recording.coordinator)
            defer { surface.close() }
            let editor = try #require(surface.editor)

            try await recording.start(editor)
            recording.coordinator.accept()
            let request = try await recording.nextTranscript()
            surface.show(second)

            #expect(surface.editor === editor)
            #expect(editor.string == "Second draft")
            #expect(recording.coordinator.field == nil)
            request.finish("Late speech for the first chat")
            await recording.coordinator.stopTask?.value
            await recording.queue.drain()
            #expect(first.text == "First draft")
            #expect(second.text == "Second draft")
            #expect(recording.output.messages.isEmpty)
        }

        @Test func closingDisablesTheOldEditorAndReopeningCanRecord() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            let draft = Draft("First draft")
            let surface = ComposerWindow(draft: draft, coordinator: recording.coordinator)
            let oldEditor = try #require(surface.editor)

            try await recording.start(oldEditor)
            surface.close()
            await recording.coordinator.stopTask?.value

            #expect(recording.coordinator.field == nil)
            #expect(!recording.capture.isRecording)
            #expect(!oldEditor.isEditable)
            #expect(oldEditor.delegate == nil)
            #expect(oldEditor.onDropFiles == nil)

            let reopened = ComposerWindow(draft: draft, coordinator: recording.coordinator)
            defer { reopened.close() }
            let editor = try #require(reopened.editor)
            #expect(editor !== oldEditor)
            try await recording.start(editor)
            #expect(recording.capture.isRecording)
            recording.coordinator.cancel(in: editor)
            await recording.coordinator.stopTask?.value
            #expect(!recording.capture.isRecording)
        }

        enum ComposerChange: Sendable { case switchChat, closeWindow }

        @Test(arguments: [ComposerChange.switchChat, .closeWindow])
        func discardingTheComposerInvalidatesAlreadyQueuedSpeech(_ change: ComposerChange) async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            let first = Draft("First draft")
            let second = Draft("New chat")
            let surface = ComposerWindow(draft: first, coordinator: recording.coordinator)
            defer { surface.close() }
            let editor = try #require(surface.editor)
            let gate = recording.holdDeliveries()
            defer { gate.finish() }

            try await recording.start(editor)
            recording.coordinator.accept()
            let transcription = try #require(recording.coordinator.transcriptionTask)
            try await recording.nextTranscript().finish("Already transcribed")
            await transcription.value

            #expect(!recording.panel.isVisible)
            #expect(recording.coordinator.field?.isTranscribing == true)

            switch change {
            case .switchChat:
                surface.show(second)
                #expect(surface.editor?.string == "New chat")
            case .closeWindow:
                surface.close()
            }

            #expect(recording.coordinator.field == nil)
            gate.finish()
            await recording.coordinator.stopTask?.value
            await recording.queue.drain()
            #expect(first.text == "First draft")
            #expect(second.text == "New chat")
            #expect(recording.output.messages.isEmpty)
        }

        @Test func mutedCuesDuckImmediatelyAndPlayNeitherSound() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            recording.settings.dictationPlaysSounds = false
            let editor = ComposerTextView()

            recording.coordinator.toggle(into: editor)
            #expect(recording.output.audio == [.duck])
            let start = try #require(recording.coordinator.startTask)
            await start.value
            #expect(recording.capture.isRecording)
            recording.coordinator.toggle(into: editor)
            try await recording.finishTranscript("Spoken words")

            #expect(recording.coordinator.field == nil)
            #expect(!recording.output.audio.contains(.startCue))
            #expect(!recording.output.audio.contains(.stopCue))
        }

        @Test func theStopCueWaitsUntilTheMicrophoneCannotHearIt() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            let editor = ComposerTextView()

            try await recording.start(editor)
            #expect(recording.output.audio.isEmpty)
            recording.capture.onLevels?([])
            let cue = try #require(recording.coordinator.cueTask)
            await cue.value
            #expect(recording.output.audio == [.startCue, .duck])

            var beforeClosing: [DictationRecording.Output.Audio] = []
            recording.capture.onTail = { beforeClosing = recording.output.audio }
            recording.coordinator.toggle(into: editor)
            try await recording.finishTranscript("Spoken words")
            #expect(beforeClosing == [.startCue, .duck])
            #expect(recording.output.audio.prefix(4) == [.startCue, .duck, .restore, .stopCue])
            #expect(recording.coordinator.field == nil)
            #expect(editor.string == "Spoken words")
        }

        @Test func wordsShowWhileRecordingAndAreReadyWhenItEnds() async throws {
            let shown = AsyncStream<Void>.makeStream()
            var passes = 0
            let recording = try DictationRecording(pace: { _ in
                passes += 1
                guard passes > 1 else { return }
                shown.continuation.yield()
                try await Task.sleep(for: .seconds(3600))
            })
            defer { recording.shutdown() }
            recording.capture.stage(
                Speech.silence(seconds: 0.1) + Speech.tone(seconds: 4) + Speech.silence(seconds: 1))
            let editor = ComposerTextView()
            try await recording.start(editor)
            try await recording.nextTranscript().finish("Spoken words")
            var updates = shown.stream.makeAsyncIterator()
            _ = await updates.next()
            #expect(recording.panel.state.text == "Spoken words")

            // Nothing was said since, so the model isn't asked again.
            recording.coordinator.toggle(into: editor)
            await recording.coordinator.transcriptionTask?.value
            await recording.queue.drain()
            #expect(editor.string == "Spoken words")
        }

        @Test func cancelingAfterTheStartCueDoesNotPlayAStopCue() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            let editor = ComposerTextView()
            try await recording.start(editor)
            recording.capture.onLevels?([])
            let cue = try #require(recording.coordinator.cueTask)
            await cue.value
            try #require(recording.output.audio.contains(.duck))

            recording.coordinator.cancel(in: editor)
            await recording.coordinator.stopTask?.value

            #expect(!recording.capture.isRecording)
            #expect(!recording.output.audio.contains(.stopCue))
        }

        @Test(arguments: [false, true])
        func bluetoothCueWaitsHalfASecondAndIsSuppressedByCancellation(_ cancel: Bool) async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            let editor = ComposerTextView()
            try await recording.start(editor)
            recording.capture.isBluetooth = true

            recording.capture.onLevels?([])
            let cue = try #require(recording.coordinator.cueTask)
            let settle = try await recording.clock.next()
            defer { settle.release() }
            #expect(settle.duration == .milliseconds(500))
            #expect(recording.output.audio.isEmpty)

            if cancel { recording.coordinator.cancel(in: editor) }
            settle.release()
            await cue.value

            if cancel {
                await recording.coordinator.stopTask?.value
                #expect(!recording.output.audio.contains(.startCue))
                #expect(!recording.output.audio.contains(.duck))
            } else {
                #expect(recording.output.audio == [.startCue, .duck])
                recording.coordinator.cancel(in: editor)
                await recording.coordinator.stopTask?.value
            }
        }

        @MainActor
        @Observable
        fileprivate final class Draft {
            let id = UUID()
            var text: String

            init(_ text: String) { self.text = text }
        }

        private struct Composer: View {
            let draft: Draft?
            let coordinator: DictationCoordinator
            let handle: ComposerTextViewHandle
            @State private var targeted = false

            var body: some View {
                if let draft {
                    @Bindable var draft = draft
                    ChatComposerTextView(
                        text: $draft.text, focusKey: draft.id, maximumTextHeight: 180, handle: handle,
                        isFileDragTargeted: $targeted, onDropFiles: { _ in },
                        onInvalidate: { coordinator.cancel(in: $0) }, onSubmit: {})
                }
            }
        }

        @MainActor
        private final class ComposerWindow {
            private let window: NSWindow
            private var hosting: NSHostingView<Composer>?
            private let coordinator: DictationCoordinator
            private let handle = ComposerTextViewHandle()

            var editor: ComposerTextView? { handle.textView }

            init(draft: Draft, coordinator: DictationCoordinator) {
                self.coordinator = coordinator
                window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 500, height: 200),
                    styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let hosting = NSHostingView(
                    rootView: Composer(draft: draft, coordinator: coordinator, handle: handle))
                self.hosting = hosting
                window.contentView = hosting
                hosting.layoutSubtreeIfNeeded()
            }

            func show(_ draft: Draft) {
                hosting?.rootView = Composer(draft: draft, coordinator: coordinator, handle: handle)
                hosting?.layoutSubtreeIfNeeded()
            }

            func close() {
                guard let hosting else { return }
                hosting.rootView = Composer(draft: nil, coordinator: coordinator, handle: handle)
                hosting.layoutSubtreeIfNeeded()
                window.contentView = nil
                self.hosting = nil
                window.close()
            }

            isolated deinit { close() }
        }
    }
}
