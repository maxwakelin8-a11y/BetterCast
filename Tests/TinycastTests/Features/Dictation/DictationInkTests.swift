import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Pen and ink")
    struct InkTests {
        private let start = CGPoint(x: 10, y: 10)

        private func point(_ x: CGFloat) -> CGPoint { CGPoint(x: 10 + x, y: 10) }

        // MARK: Pen

        @Test func aHeldShiftDrawsWhatMovedBeforeItCounted() {
            var pen = DictationPen()
            #expect(pen.shift(isHeld: true, at: start, time: 0) == nil)
            #expect(pen.move(to: point(5), time: 0.1) == nil)
            #expect(pen.move(to: point(10), time: 0.2) == nil)
            #expect(!pen.isReady(at: 0.2))
            #expect(pen.move(to: point(20), time: 0.3) == .start([start, point(5), point(10), point(20)]))
            #expect(pen.move(to: point(20.5), time: 0.4) == nil)
            #expect(pen.move(to: point(30), time: 0.4) == .extend(point(30)))
            #expect(pen.shift(isHeld: false, at: point(30), time: 0.5) == .end)
        }

        @Test func aNudgeIsNotADrawing() {
            var pen = DictationPen()
            _ = pen.shift(isHeld: true, at: start, time: 0)
            #expect(pen.move(to: point(4), time: 1) == nil)
            #expect(pen.shift(isHeld: false, at: point(4), time: 1.1) == nil)
        }

        @Test func typingACapitalSpendsShiftUntilItComesUp() {
            var pen = DictationPen()
            _ = pen.shift(isHeld: true, at: start, time: 0)
            #expect(pen.type() == nil)
            _ = pen.shift(isHeld: true, at: start, time: 1)
            #expect(pen.move(to: point(50), time: 2) == nil)
            _ = pen.shift(isHeld: false, at: start, time: 3)
            _ = pen.shift(isHeld: true, at: start, time: 3)
            #expect(pen.move(to: point(50), time: 4) != nil)
            #expect(pen.type() == .drop)
            #expect(!pen.isStroking)
        }

        @Test func shiftHeldFromBeforeHasToComeUpFirst() {
            var pen = DictationPen(isShiftHeld: true)
            _ = pen.shift(isHeld: true, at: start, time: 0)
            #expect(pen.move(to: point(50), time: 1) == nil)
        }

        @Test func thePenDrawsWhilePressed() {
            var pen = DictationPen()
            #expect(pen.press(at: start) == nil)
            #expect(pen.turn(on: true) == nil)
            #expect(pen.move(to: point(50), time: 0) == nil)
            #expect(pen.press(at: start) == .start([start]))
            #expect(pen.move(to: point(50), time: 0) == .extend(point(50)))
            #expect(pen.shift(isHeld: false, at: start, time: 0) == nil)
            #expect(pen.lift() == .end)
            #expect(pen.stop().wasDrawing)
            #expect(!pen.isOn && !pen.stop().wasDrawing)
        }

        // MARK: Ink

        @Test func inkThinsAsTheHandSpeedsUp() throws {
            func width(step: CGFloat) throws -> CGFloat {
                let dots = DictationInk.dots(through: (0..<60).map { CGPoint(x: CGFloat($0) * step, y: 0) })
                return try #require(dots.last).width
            }
            #expect(try width(step: 1) > width(step: 20) + 1)
        }

        @Test func aStrokeStartsAndEndsWhereTheHandDid() {
            let points = (0..<40).map { CGPoint(x: Double($0) * 5, y: 40 * sin(Double($0) / 4)) }
            let dots = DictationInk.dots(through: points)
            #expect(dots.first?.point == points.first)
            #expect(dots.last?.point == points.last)
            #expect(DictationInk.dots(through: [start]).count == 1)
            #expect(DictationInk.dots(through: []).isEmpty)
        }

        @Test func sharpTurnsAndCrossingsLeaveNoHoles() {
            let zigzag = (0..<30).map { CGPoint(x: Double($0) * 3, y: $0.isMultiple(of: 2) ? 0 : 25) }
            let loops = (0..<120).map { step in
                let turn = Double(step) / 6
                return CGPoint(x: 60 + 20 * cos(turn), y: 60 + 20 * sin(turn))
            }
            for points in [zigzag, loops] {
                let dots = DictationInk.dots(through: points)
                let outline = DictationInk.outline(of: dots)
                for (from, to) in zip(dots, dots.dropFirst()) {
                    let middle = CGPoint(
                        x: (from.point.x + to.point.x) / 2, y: (from.point.y + to.point.y) / 2)
                    #expect(outline.contains(from.point, using: .winding))
                    #expect(outline.contains(middle, using: .winding))
                }
            }
        }
    }
}
