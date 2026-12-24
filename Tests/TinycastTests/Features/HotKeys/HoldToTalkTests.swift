import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

extension HotKeysSuite {
    @MainActor
    @Suite("Hold to talk", .timeLimit(.minutes(1)))
    struct HoldToTalkTests {
        @Test func aConfirmedHoldEndsWithItsKey() async throws {
            let globe = Globe()
            try await globe.hold()
            #expect(globe.events == [.armed, .pressed])
            globe.globe(down: false, at: 30)
            #expect(globe.events == [.armed, .pressed, .released])
        }

        @Test func tapsReportWhetherTheyComeInPairs() {
            let globe = Globe()
            globe.tap(at: 0)
            globe.tap(at: 0.3)
            globe.tap(at: 5)
            #expect(globe.events == [.armed, .tap, .armed, .doubleTap, .armed, .tap])
        }

        @Test func aUsedTapNeverStartsADoubleTap() {
            let globe = Globe()
            globe.usesTaps = true
            globe.tap(at: 0)
            globe.tap(at: 0.3)
            #expect(globe.events == [.armed, .tap, .armed, .tap])
        }

        @Test func clicksAndOtherModifiersLeaveAConfirmedHoldAlone() async throws {
            let globe = Globe()
            try await globe.hold()
            globe.key(-1, at: 0.5)
            globe.shift(down: true, at: 0.6)
            globe.shift(down: false, at: 0.8)
            #expect(globe.events == [.armed, .pressed])
            globe.shift(down: true, at: 1)
            globe.globe(down: false, shift: true, at: 2)
            #expect(globe.events == [.armed, .pressed, .released])
        }

        @Test(arguments: [(0.6, true), (4.0, false)])
        func aKeyOnlyCancelsWhileItCouldBeAShortcut(_ time: Double, _ cancels: Bool) async throws {
            let globe = Globe()
            try await globe.hold()
            globe.key(kVK_LeftArrow, at: time)
            #expect(globe.events.contains(.cancelled) == cancels)
        }

        @Test(arguments: [kVK_Return, kVK_Escape])
        func theDictationPanelsKeysNeverCancel(_ key: Int) async throws {
            let globe = Globe()
            try await globe.hold()
            globe.key(key, at: 0.4)
            #expect(globe.events == [.armed, .pressed])
        }

        @Test func theDrawingKeysKeepAConfirmedHold() async throws {
            let globe = Globe()
            globe.monitor.update(bound: [.globe], holdKey: .globe, holdCompanions: [kVK_ANSI_D])
            try await globe.hold()
            globe.key(kVK_ANSI_D, at: 0.4)
            #expect(globe.events == [.armed, .pressed])
            globe.key(kVK_ANSI_E, at: 0.5)
            #expect(globe.events == [.armed, .pressed, .cancelled])
        }

        /// Until then Globe+D is an ordinary chord, which starts its own recording.
        @Test func aDrawingKeyBeforeConfirmationIsAChord() {
            let globe = Globe()
            globe.monitor.update(bound: [.globe], holdKey: .globe, holdCompanions: [kVK_ANSI_D])
            globe.globe(down: true, at: 0)
            globe.key(kVK_ANSI_D, at: 0.1)
            #expect(globe.events == [.armed, .cancelled])
        }

        @Test func aChordBeforeConfirmationCancelsWhatWasArmed() {
            let globe = Globe()
            globe.globe(down: true, at: 0)
            globe.key(kVK_LeftArrow, at: 0.1)
            globe.globe(down: false, at: 0.2)
            #expect(globe.events == [.armed, .cancelled])
        }

        @Test func aClickWhileArmingChangesNothing() async throws {
            let globe = Globe()
            globe.globe(down: true, at: 0)
            globe.key(-1, at: 0.1)
            try await globe.confirm()
            #expect(globe.events == [.armed, .pressed])
        }

        @Test func aDisabledListenerFinishesTheHoldInsteadOfDroppingIt() async throws {
            let globe = Globe()
            try await globe.hold()
            globe.monitor.tapWasDisabled()
            #expect(globe.events == [.armed, .pressed, .released])
        }

        @MainActor
        private final class Globe {
            enum Event { case armed, tap, doubleTap, pressed, released, cancelled }

            let monitor: ModifierTapMonitor
            var usesTaps = false
            private(set) var events: [Event] = []
            private let clock = ControlledWaits()
            private var confirmed: AsyncStream<Void>.Continuation?

            init() {
                let clock = self.clock
                monitor = ModifierTapMonitor(
                    installer: .init(create: { _, _, _ in nil }, enable: { _, _ in }), wait: clock.suspend)
                monitor.onHoldArmed = { [weak self] in self?.events.append(.armed) }
                monitor.onHoldTapped = { [weak self] isDouble in
                    self?.events.append(isDouble ? .doubleTap : .tap)
                    return self?.usesTaps ?? false
                }
                monitor.onHoldPressed = { [weak self] in
                    self?.events.append(.pressed)
                    self?.confirmed?.finish()
                }
                monitor.onHoldReleased = { [weak self] in self?.events.append(.released) }
                monitor.onHoldCancelled = { [weak self] in self?.events.append(.cancelled) }
                monitor.update(bound: [.globe], holdKey: .globe)
            }

            func hold() async throws {
                globe(down: true, at: 0)
                try await confirm()
            }

            func confirm() async throws {
                let (stream, continuation) = AsyncStream<Void>.makeStream()
                confirmed = continuation
                try await clock.next().release()
                for await _ in stream {}
            }

            func tap(at time: TimeInterval) {
                globe(down: true, at: time)
                globe(down: false, at: time + 0.1)
            }

            func globe(down: Bool, shift: Bool = false, at time: TimeInterval) {
                send(kVK_Function, globe: down, shift: shift, at: time)
            }

            func shift(down: Bool, at time: TimeInterval) {
                send(kVK_Shift, globe: true, shift: down, at: time)
            }

            func key(_ code: Int, at time: TimeInterval) {
                monitor.process(isFlagsChanged: false, flagsRaw: 0, keyCode: code, at: time)
            }

            private func send(_ code: Int, globe: Bool, shift: Bool, at time: TimeInterval) {
                var flags: CGEventFlags = globe ? .maskSecondaryFn : []
                if shift { flags.insert(.maskShift) }
                let side = shift ? ModifierKey.leftShift.deviceMask : 0
                monitor.process(
                    isFlagsChanged: true, flagsRaw: flags.rawValue | side, keyCode: code, at: time)
            }
        }
    }
}
