import CoreGraphics
import Foundation

/// Decides when a moving pointer is drawing: Left Shift held on purpose, or pressed with the pen on.
struct DictationPen {
    enum Mark: Equatable {
        case start([CGPoint])
        case extend(CGPoint)
        case end
        /// Shift was held for a capital letter after all.
        case drop
    }

    /// Shift counts only once it is held this long, and what moved meanwhile is drawn then.
    static let hold: TimeInterval = 0.25
    /// A pointer nudged while typing a capital letter isn't a drawing.
    private static let shortestStart: CGFloat = 6
    private static let step: CGFloat = 1.5

    private(set) var isOn = false
    private(set) var isStroking = false
    private var heldSince: TimeInterval?
    /// Shift was used for something else, so it has to come up before it draws.
    private var isSpent: Bool
    private var waiting: [CGPoint] = []
    private var last = CGPoint.zero

    init(isShiftHeld: Bool = false) { isSpent = isShiftHeld }

    /// Whether moving the pointer now would draw.
    func isReady(at time: TimeInterval) -> Bool {
        isOn || isStroking || heldSince.map { time - $0 >= Self.hold } == true
    }

    mutating func turn(on: Bool) -> Mark? {
        isOn = on
        isSpent = isSpent || heldSince != nil
        return release()
    }

    /// Puts the pen down whichever way it was held; false when nobody was drawing.
    mutating func stop() -> (wasDrawing: Bool, mark: Mark?) {
        let wasDrawing = isOn || isStroking
        return (wasDrawing, wasDrawing ? turn(on: false) : nil)
    }

    mutating func shift(isHeld: Bool, at point: CGPoint, time: TimeInterval) -> Mark? {
        guard isHeld else {
            isSpent = false
            return isOn ? nil : release()
        }
        if !isOn, !isSpent, heldSince == nil {
            heldSince = time
            waiting = [point]
        }
        return nil
    }

    mutating func type() -> Mark? {
        guard heldSince != nil else { return nil }
        isSpent = true
        return release() == nil ? nil : .drop
    }

    mutating func move(to point: CGPoint, time: TimeInterval) -> Mark? {
        if isStroking {
            guard hypot(point.x - last.x, point.y - last.y) >= Self.step else { return nil }
            last = point
            return .extend(point)
        }
        guard let first = waiting.first, let previous = waiting.last else { return nil }
        if hypot(point.x - previous.x, point.y - previous.y) >= Self.step { waiting.append(point) }
        guard isReady(at: time),
            waiting.contains(where: { hypot($0.x - first.x, $0.y - first.y) >= Self.shortestStart })
        else { return nil }
        return start(waiting)
    }

    mutating func press(at point: CGPoint) -> Mark? { isOn ? start([point]) : nil }

    mutating func lift() -> Mark? { isOn ? release() : nil }

    private mutating func start(_ points: [CGPoint]) -> Mark {
        isStroking = true
        waiting = []
        last = points.last ?? .zero
        return .start(points)
    }

    private mutating func release() -> Mark? {
        defer { isStroking = false }
        heldSince = nil
        waiting = []
        return isStroking ? .end : nil
    }
}
