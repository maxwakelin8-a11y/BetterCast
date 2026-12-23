import CoreGraphics
import DictationCore
import Foundation

/// A marked-up screenshot, and how far into the recording it was drawn.
struct DictationDrawing: Equatable, Sendable {
    let image: Data
    let time: Double
}

/// Text and drawings in the order they are pasted.
enum DictationPiece: Equatable, Sendable {
    case text(String)
    case drawing(Data)

    var text: String? {
        if case .text(let text) = self { text } else { nil }
    }

    var image: Data? {
        if case .drawing(let image) = self { image } else { nil }
    }

    /// Each drawing follows the sentence it was drawn during, so no sentence is ever split.
    static func arrange(
        _ transcript: DictationTranscript, drawings: [DictationDrawing], offset: Double = 0
    ) -> [DictationPiece] {
        let drawings = drawings.sorted { $0.time < $1.time }
        guard !drawings.isEmpty, !transcript.segments.isEmpty else {
            return (transcript.text.isBlank ? [] : [.text(transcript.text)])
                + drawings.map { .drawing($0.image) }
        }
        var pieces: [DictationPiece] = []
        var sentences: [String] = []
        var waiting = drawings[...]
        func endText() {
            if !sentences.isEmpty { pieces.append(.text(sentences.joined(separator: " "))) }
            sentences = []
        }
        for segment in transcript.segments {
            while let next = waiting.first, next.time - offset <= segment.start {
                endText()
                pieces.append(.drawing(next.image))
                waiting.removeFirst()
            }
            sentences.append(segment.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        endText()
        return pieces + waiting.map { .drawing($0.image) }
    }

    /// Everything as text, with each drawing given as the path `path` answers for it.
    static func flattened(_ pieces: [DictationPiece], path: (Data) -> String?) -> String {
        pieces.reduce(into: "") { result, piece in
            switch piece {
            case .text(let text):
                let needsSpace = result.last?.isWhitespace == false && text.first?.isWhitespace == false
                result += (needsSpace ? " " : "") + text
            case .drawing(let image):
                guard let path = path(image) else { return }
                result += (result.isEmpty || result.last?.isWhitespace == true ? "" : " ") + path
            }
        }
    }
}

/// Lines drawn close together, in points from the top left of the display they are on.
struct DictationSketch: Equatable, Sendable {
    static let lineWidth: CGFloat = 4
    static let outlineWidth: CGFloat = 8
    private static let smallestArea = CGSize(width: 240, height: 160)

    var strokes: [[CGPoint]] = []

    var bounds: CGRect {
        let points = strokes.joined()
        guard let first = points.first else { return .null }
        return points.reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }

    /// What to cut out of the screenshot: the marks, and enough around them to make sense of them.
    func area(in display: CGSize) -> CGRect {
        let bounds = bounds
        guard !bounds.isNull else { return .null }
        let margin = max(40, max(bounds.width, bounds.height) * 0.25)
        let width = min(max(bounds.width + margin * 2, Self.smallestArea.width), display.width)
        let height = min(max(bounds.height + margin * 2, Self.smallestArea.height), display.height)
        return CGRect(
            x: min(max(bounds.midX - width / 2, 0), display.width - width),
            y: min(max(bounds.midY - height / 2, 0), display.height - height),
            width: width, height: height
        ).integral.intersection(CGRect(origin: .zero, size: display))
    }

    /// Curves through the midpoints, since the raw points show every wobble of the hand.
    static func path(through points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        for (point, next) in zip(points.dropFirst(), points.dropFirst(2)) {
            path.addQuadCurve(
                to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2), control: point)
        }
        path.addLine(to: last)
        return path
    }
}
