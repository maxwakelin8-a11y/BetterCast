import AppKit
import DictationCore
import Testing

@testable import Tinycast

extension DictationSuite {
    @MainActor
    @Suite("Drawing", .timeLimit(.minutes(1)))
    struct DictationDrawingTests {
        private let first = DictationDrawing(image: Data([1]), time: 1)
        private let second = DictationDrawing(image: Data([2]), time: 3)
        private let spoken = DictationTranscript(
            "Look here. And there.",
            segments: [
                .init(start: 0, end: 1.5, text: "Look here."), .init(start: 2, end: 4, text: "And there.")
            ])

        @Test func drawingsFollowTheSentenceTheyWereDrawnDuring() {
            #expect(
                DictationPiece.arrange(spoken, drawings: [second, first]) == [
                    .text("Look here."), .drawing(Data([1])), .text("And there."), .drawing(Data([2]))
                ])
        }

        @Test func drawingsFollowTextWithoutTimes() {
            #expect(
                DictationPiece.arrange(DictationTranscript("Look."), drawings: [first]) == [
                    .text("Look."), .drawing(Data([1]))
                ])
            #expect(
                DictationPiece.arrange(DictationTranscript(""), drawings: [first]) == [.drawing(Data([1]))])
            #expect(DictationPiece.arrange(DictationTranscript(""), drawings: []).isEmpty)
        }

        @Test func aTerminalGetsPaths() {
            let pieces: [DictationPiece] = [
                .text("See"), .drawing(Data([1])), .text(" now"), .drawing(Data())
            ]
            #expect(
                DictationPiece.flattened(pieces) { $0.isEmpty ? nil : "/tmp/a.png" } == "See /tmp/a.png now")
        }

        @Test(arguments: [
            CGPoint(x: 0, y: 0), CGPoint(x: 700, y: 400), CGPoint(x: 1_440, y: 900)
        ])
        func theCutoutHoldsTheMarksAndStaysOnTheDisplay(_ point: CGPoint) {
            let display = CGSize(width: 1_440, height: 900)
            let sketch = DictationSketch(strokes: [[point, CGPoint(x: 720, y: 450)]])
            let area = sketch.area(in: display)
            #expect(CGRect(origin: .zero, size: display).contains(area))
            #expect(area.contains(sketch.bounds) || sketch.bounds.union(area) == area)
            #expect(area.width >= 240 && area.height >= 160)
        }

        @Test func drawingsAreCopiedWhereTheyWereDrawn() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            try await begin(recording)
            recording.sketcher.draw?(first)
            #expect(recording.panel.state.drawings == 1)
            recording.sketcher.late = second
            recording.coordinator.accept()
            let finished = try #require(recording.coordinator.transcriptionTask)
            try await recording.nextTranscript().finish(spoken.text, segments: spoken.segments)
            await finished.value

            let pieces = try #require(recording.output.drawings.first)
            #expect(pieces.compactMap(\.image) == [Data([1]), Data([2])])
            #expect(pieces.map { $0.image == nil } == [true, false, true, false])
            #expect(pieces.compactMap(\.text).joined() == "Look here. And there.")
            #expect(recording.output.copies.isEmpty)
        }

        @Test func drawingsWithoutSpeechStillArrive() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            try await begin(recording)
            recording.sketcher.draw?(first)
            recording.coordinator.accept()
            try await recording.finishTranscript("")
            #expect(recording.output.drawings == [[.drawing(Data([1]))]])
        }

        @Test func aCancelledRecordingTakesNoMoreDrawings() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            try await begin(recording)
            let draw = try #require(recording.sketcher.draw)
            recording.coordinator.cancel()
            #expect(!recording.sketcher.isWatching)
            draw(first)
            #expect(recording.panel.state.drawings == 0)
        }

        @Test func theCommandDrawsEvenWhenDrawingIsOff() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            recording.library.update { $0.options.drawsOnScreen = false }
            try await begin(recording)
            #expect(!recording.sketcher.isWatching)
            recording.coordinator.cancel()
            await recording.coordinator.stopTask?.value

            recording.coordinator.toggleDrawing()
            await recording.coordinator.startTask?.value
            #expect(recording.sketcher.isWatching)
            recording.sketcher.isDrawing = true
            recording.coordinator.toggleDrawing()
            #expect(recording.capture.isRecording)
            recording.sketcher.isDrawing = false
            recording.coordinator.toggleDrawing()
            #expect(recording.coordinator.transcriptionTask != nil)
        }

        @Test func escapePutsThePenDownBeforeItCancels() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            try await begin(recording)
            #expect(recording.panel.state.canDraw)
            recording.panel.state.actions.togglePen()
            #expect(recording.panel.state.isPenOn)
            recording.coordinator.requestCancel()
            #expect(!recording.panel.state.isPenOn)
            #expect(recording.capture.isRecording)
            recording.coordinator.requestCancel()
            await recording.coordinator.stopTask?.value
            #expect(!recording.capture.isRecording)
        }

        @Test func thePenButtonDrawsEvenWhenDrawingIsOff() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            recording.library.update { $0.options.drawsOnScreen = false }
            try await begin(recording)
            #expect(!recording.sketcher.isWatching)
            recording.panel.state.actions.togglePen()
            #expect(recording.sketcher.isWatching && recording.sketcher.isPenOn)
        }

        @Test func ourOwnEditorsHaveNoRoomForDrawings() async throws {
            let recording = try DictationRecording()
            defer { recording.shutdown() }
            try await recording.start(ComposerTextView())
            #expect(!recording.sketcher.isWatching)
            #expect(!recording.panel.state.canDraw)
            recording.panel.state.actions.togglePen()
            #expect(!recording.sketcher.isPenOn)
        }

        @Test func theClipboardHoldsWordsAndEveryDrawing() throws {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            DictationPasteboard.write(
                [.text("See"), .drawing(Data([1])), .drawing(Data([2]))], isMarked: true, to: pasteboard)
            let items = try #require(pasteboard.pasteboardItems)
            #expect(items.compactMap { $0.data(forType: .png) } == [Data([1]), Data([2])])
            #expect(items[0].string(forType: .string) == "See")
            #expect(items[0].types.contains(ClipboardManager.internalType))
            #expect(items[0].data(forType: .rtfd) != nil)
        }

        @Test func theInkLandsWhereItWasDrawn() async throws {
            let colors = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(
                CGContext(
                    data: nil, width: 1_600, height: 1_000, bitsPerComponent: 8, bytesPerRow: 0,
                    space: colors,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(.black)
            context.fill(CGRect(x: 0, y: 0, width: 1_600, height: 1_000))
            let image = try #require(context.makeImage())
            let screenshot = DictationScreenshot(image: image, scale: 2)
            // In points from the top left, so the line has to end up near the top of the cutout.
            let sketch = DictationSketch(strokes: [[CGPoint(x: 100, y: 20), CGPoint(x: 300, y: 20)]])
            let area = sketch.area(in: CGSize(width: 800, height: 500))
            let ink = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            let png = await screenshot.png(with: sketch, ink: ink)
            let data = try #require(png)
            let picture = try #require(NSBitmapImageRep(data: data))

            #expect(picture.pixelsWide == Int(area.width) * 2 && picture.pixelsHigh == Int(area.height) * 2)
            #expect(picture.size == area.size)
            func red(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                let color = picture.colorAt(x: Int((x - area.minX) * 2), y: Int((y - area.minY) * 2))
                return color?.redComponent ?? -1
            }
            #expect(red(200, 20) > 0.9)
            #expect(red(200, 60) < 0.1)
        }

        private func begin(_ recording: DictationRecording) async throws {
            recording.coordinator.startHandsFree()
            await recording.coordinator.startTask?.value
            try #require(recording.capture.isRecording)
        }
    }
}
