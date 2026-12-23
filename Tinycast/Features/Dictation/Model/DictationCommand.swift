import Foundation

/// What the command-line tool asks the running app, word for word as it was typed.
struct DictationCommandRequest: Codable, Equatable, Sendable {
    /// Room for an agent's last message or a long word list, and far below what would hurt.
    static let maximumBytes = 8_000_000

    var arguments: [String]
    var directory = "/"
    var input: String?
    /// The processes above a hook, which tell whose window its agent is in.
    var ancestors: [Int32] = []
}

struct DictationCommandReply: Codable, Equatable, Sendable {
    static let maximumBytes = 256_000_000

    var output = ""
    var error: String?

    var exitCode: Int32 { error == nil ? 0 : 1 }
}

struct DictationCommandError: LocalizedError, Equatable {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
}

/// Words, `--flags` and `--options value`, in any order; `--` makes the rest plain words.
struct DictationArguments: Equatable, Sendable {
    private static let flags: Set<String> = ["json", "raw", "help"]
    private static let options: Set<String> = ["limit", "mode", "format"]

    private(set) var words: [String] = []
    private var values: [String: String] = [:]

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if argument == "--" {
                words += rest
                return
            }
            guard argument.hasPrefix("--") else {
                if argument == "-h" { values["help"] = "" } else { words.append(argument) }
                continue
            }
            let parts = argument.dropFirst(2).split(separator: "=", maxSplits: 1).map(String.init)
            let name = parts.first ?? ""
            if Self.flags.contains(name), parts.count == 1 {
                values[name] = ""
            } else if Self.options.contains(name) {
                guard let value = parts.count > 1 ? parts[1] : rest.popFirst() else {
                    throw DictationCommandError("--\(name) needs a value")
                }
                values[name] = value
            } else {
                throw DictationCommandError("Unknown option \(argument)")
            }
        }
    }

    func has(_ flag: String) -> Bool { values[flag] != nil }
    func value(_ option: String) -> String? { values[option] }

    func limit(default fallback: Int) throws -> Int {
        guard let text = values["limit"] else { return fallback }
        guard let limit = Int(text), limit > 0 else {
            throw DictationCommandError("--limit needs a whole number above 0")
        }
        return limit
    }
}

enum DictationCommandHelp {
    static let name = "bettercast"

    static let text = """
        Usage: \(name) <command> [options]

        Record
          record start|stop|toggle|cancel   Control a recording (start, stop: the same, shorter)
          dictate                           Record, then print what was said instead of pasting it
          transcribe <file>                 Transcribe an audio or video file
          status                            What dictation is doing now

        Look back
          history                           The latest dictations
          search <words>                    Dictations containing every word
          read <id|latest>                  One dictation (--raw: before clean-up and rewriting)
          export [id|latest]                All dictations, or one
          stats                             Words, speed and time saved

        Set up
          modes                             List the modes
          switch <mode>                     Use another mode
          vocab [list|add|remove] <word>    Words to recognise
          vocab import|export               As CSV, from standard input and to standard output
          snippets [list|add|remove]        What you say, and what to write instead
          settings [get|set] <name> <value> Dictation's options
          doctor                            Check permissions, models and connections

        Coding agents
          agents [list|install|remove] <agent>
          mcp                               Run as an MCP server over standard input and output

        Options
          --json                Print JSON
          --limit <number>      How many dictations to list
          --mode <mode>         The mode for record, dictate and transcribe
          --format <format>     text, markdown, csv, json, srt or vtt, for export and transcribe

        """
}
