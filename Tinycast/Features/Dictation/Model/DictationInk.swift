import CoreGraphics

/// Turns the raw points of a stroke into ink that thins as the hand speeds up.
/// Follows Hex; see NOTICE.md.
enum DictationInk {
    struct Dot: Equatable, Sendable {
        var point: CGPoint
        var width: CGFloat
    }

    private static let width: CGFloat = 4.5
    private static let startPressure: CGFloat = 0.85

    static func dots(through points: [CGPoint]) -> [Dot] {
        let dots = curve(through: steadied(points))
        return dots.map { Dot(point: $0.point, width: width * min(max($0.width, 0.55), 1.15)) }
    }

    /// One shape per stroke, so it fades as a whole; `margin` widens it on every side.
    static func outline(of dots: [Dot], margin: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        for dot in dots {
            let radius = dot.width / 2 + margin
            path.addEllipse(
                in: CGRect(
                    x: dot.point.x - radius, y: dot.point.y - radius, width: radius * 2, height: radius * 2))
        }
        for (from, to) in zip(dots, dots.dropFirst()) {
            let run = CGVector(dx: to.point.x - from.point.x, dy: to.point.y - from.point.y)
            let length = hypot(run.dx, run.dy)
            guard length > 0 else { continue }
            func side(_ dot: Dot, _ sign: CGFloat) -> CGPoint {
                let reach = sign * (dot.width / 2 + margin) / length
                return CGPoint(x: dot.point.x - run.dy * reach, y: dot.point.y + run.dx * reach)
            }
            // Wound the same way as the ellipses, or the overlaps would cancel out into holes.
            path.addLines(between: [side(from, -1), side(to, -1), side(to, 1), side(from, 1)])
            path.closeSubpath()
        }
        return path
    }

    /// Takes the tremor out of the hand; widths are pressures until the end.
    private static func steadied(_ points: [CGPoint]) -> [Dot] {
        guard let first = points.first, let last = points.last else { return [] }
        guard points.count > 1 else { return [Dot(point: first, width: startPressure)] }
        var dots = [Dot(point: first, width: startPressure)]
        var smooth = first
        var pressure = startPressure
        for point in points.dropFirst() {
            smooth.x += (point.x - smooth.x) * 0.45
            smooth.y += (point.y - smooth.y) * 0.45
            let previous = dots[dots.count - 1].point
            let distance = hypot(smooth.x - previous.x, smooth.y - previous.y)
            guard distance >= 0.5 else { continue }
            pressure += (1.08 - 0.36 * min(distance / 14, 1) - pressure) * 0.32
            dots.append(Dot(point: smooth, width: min(max(pressure, 0.65), 1.12)))
        }
        let end = dots[dots.count - 1].point
        if hypot(last.x - end.x, last.y - end.y) >= 0.5 {
            dots.append(Dot(point: last, width: min(max(pressure, 0.65), 1.12)))
        } else {
            dots[dots.count - 1].point = last
        }
        return dots
    }

    private static func curve(through dots: [Dot]) -> [Dot] {
        guard dots.count > 2 else { return dots }
        var result: [Dot] = []
        for index in 1..<(dots.count - 1) {
            let control = dots[index]
            let from = result.isEmpty ? dots[0] : middle(dots[index - 1], control)
            let to = index + 2 == dots.count ? dots[index + 1] : middle(control, dots[index + 1])
            let length =
                hypot(from.point.x - control.point.x, from.point.y - control.point.y)
                + hypot(control.point.x - to.point.x, control.point.y - to.point.y)
            let steps = Int(min(max((length / 3).rounded(.up), 2), 8))
            for step in 0..<steps {
                let part = CGFloat(step) / CGFloat(steps)
                let (a, b, c) = ((1 - part) * (1 - part), 2 * (1 - part) * part, part * part)
                result.append(
                    Dot(
                        point: CGPoint(
                            x: a * from.point.x + b * control.point.x + c * to.point.x,
                            y: a * from.point.y + b * control.point.y + c * to.point.y),
                        width: a * from.width + b * control.width + c * to.width))
            }
        }
        return result + dots.suffix(1)
    }

    private static func middle(_ first: Dot, _ second: Dot) -> Dot {
        Dot(
            point: CGPoint(
                x: (first.point.x + second.point.x) / 2, y: (first.point.y + second.point.y) / 2),
            width: (first.width + second.width) / 2)
    }
}
