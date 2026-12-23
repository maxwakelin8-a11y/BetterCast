import DictationCore
import Foundation

/// Dictations written out for other tools to read.
enum DictationExport: String, CaseIterable, Sendable {
    case text, markdown, csv, json, srt, vtt

    init(named name: String) throws {
        let name = ["txt": "text", "md": "markdown"][name.lowercased()] ?? name.lowercased()
        guard let format = Self(rawValue: name) else {
            let names = Self.allCases.map(\.rawValue).joined(separator: ", ")
            throw DictationCommandError("Unknown format \(name). Use one of: \(names)")
        }
        self = format
    }

    func write(_ records: [DictationRecord]) throws -> String {
        switch self {
        case .text: return records.map { $0.text + "\n" }.joined(separator: "\n")
        case .markdown:
            return records.map { "## \(Self.stamp($0.date))\n\n\($0.text)\n" }.joined(separator: "\n")
        case .csv: return Self.csv(records)
        case .json: return try Self.json(records)
        case .srt, .vtt:
            guard records.count == 1, let record = records.first else {
                throw DictationCommandError("Subtitles need one dictation: export <id> --format \(rawValue)")
            }
            guard !record.segments.isEmpty else {
                throw DictationCommandError("This dictation was kept without timing")
            }
            return subtitles(record.segments)
        }
    }

    static func json<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self) + "\n"
    }

    static func stamp(_ date: Date) -> String {
        date.formatted(
            Date.ISO8601FormatStyle(timeZone: .current)
                .year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false))
    }

    private static func csv(_ records: [DictationRecord]) -> String {
        let rows = records.map { record in
            [
                record.id.uuidString, record.date.ISO8601Format(), String(format: "%.1f", record.duration),
                record.profileName, record.applicationName ?? record.fileName ?? "", record.text,
                record.transcript
            ]
        }
        return ([["id", "date", "seconds", "mode", "app", "text", "transcript"]] + rows)
            .map { $0.map(quoted).joined(separator: ",") + "\n" }.joined()
    }

    private static func quoted(_ cell: String) -> String {
        guard cell.contains(where: { ",\"\n\r".contains($0) }) else { return cell }
        return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private func subtitles(_ segments: [DictationTranscript.Segment]) -> String {
        let cues = Self.cues(segments).enumerated().map { index, cue in
            let number = self == .srt ? "\(index + 1)\n" : ""
            return "\(number)\(clock(cue.start)) --> \(clock(cue.end))\n\(cue.text)\n"
        }
        return (self == .vtt ? "WEBVTT\n\n" : "") + cues.joined(separator: "\n")
    }

    /// Word timing arrives a word at a time, which would flicker as subtitles.
    static func cues(_ segments: [DictationTranscript.Segment]) -> [DictationTranscript.Segment] {
        var cues: [DictationTranscript.Segment] = []
        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let last = cues.last, last.text.count + text.count < 80, segment.start - last.end < 1,
                segment.end - last.start < 6, !".?!".contains(last.text.last ?? " ")
            {
                cues[cues.count - 1] = .init(
                    start: last.start, end: segment.end, text: last.text + " " + text)
            } else {
                cues.append(.init(start: segment.start, end: segment.end, text: text))
            }
        }
        return cues
    }

    private func clock(_ seconds: Double) -> String {
        let total = Int((max(0, seconds) * 1000).rounded())
        return String(
            format: "%02d:%02d:%02d%@%03d", total / 3_600_000, total / 60_000 % 60, total / 1000 % 60,
            self == .srt ? "," : ".", total % 1000)
    }
}
