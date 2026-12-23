import AVFoundation
import DictationCore
import Foundation

/// Carries out what the command-line tool asks. Its answers stay in English, for scripts to read.
@MainActor
final class DictationCommandRunner {
    private struct ModeLine: Encodable {
        let id: UUID
        let name: String
        let isActive: Bool
    }

    private struct Check: Encodable {
        let name: String
        let isOK: Bool
        let detail: String
    }

    /// Changed by their own command, or by the person in Settings.
    private static let guarded: Set<String> = ["agents", "allowsCommandLine"]

    private let dictation: DictationCoordinator
    private let history: DictationHistoryCoordinator
    private let agents: DictationAgentCoordinator
    private let files: DictationAgentFiles

    init(
        dictation: DictationCoordinator, history: DictationHistoryCoordinator,
        agents: DictationAgentCoordinator, files: DictationAgentFiles = DictationAgentFiles()
    ) {
        self.dictation = dictation
        self.history = history
        self.agents = agents
        self.files = files
    }

    private var library: DictationLibrary { dictation.library.library }

    func run(_ request: DictationCommandRequest) async -> DictationCommandReply {
        if request.arguments.prefix(2) == ["agents", "hook"] { return await hook(request) }
        guard library.options.allowsCommandLine else {
            return DictationCommandReply(
                error: "Turn on the command-line tool in Settings > Dictation > Integrations first")
        }
        do {
            let arguments = try DictationArguments(request.arguments)
            if arguments.has("help") { return DictationCommandReply(output: DictationCommandHelp.text) }
            return DictationCommandReply(output: try await output(of: arguments, request))
        } catch {
            return DictationCommandReply(error: error.localizedDescription)
        }
    }

    /// Always succeeds, since an agent takes a failing hook as something going wrong in its own work.
    private func hook(_ request: DictationCommandRequest) async -> DictationCommandReply {
        guard let agent = request.arguments.dropFirst(2).first.flatMap(DictationAgent.init),
            library.options.agents.contains(agent),
            let hook = DictationAgentHook(agent: agent, payload: request.input ?? "")
        else { return DictationCommandReply() }
        let answer = await agents.ask(hook.prompt, ancestors: request.ancestors)
        return DictationCommandReply(output: hook.output(for: answer))
    }

    private func output(
        of arguments: DictationArguments, _ request: DictationCommandRequest
    ) async throws -> String {
        let rest = Array(arguments.words.dropFirst())
        switch arguments.words.first ?? "" {
        case "record": return try record(rest.first ?? "", arguments)
        case "start", "stop": return try record(arguments.words[0], arguments)
        case "dictate": return try await dictate(arguments)
        case "transcribe": return try await transcribe(rest, arguments, in: request.directory)
        case "status":
            let status = "\(dictation.status)"
            return arguments.has("json") ? try DictationExport.json(["status": status]) : status + "\n"
        case "history": return try list(history.store.records, arguments)
        case "search":
            guard !rest.isEmpty else { throw DictationCommandError("What should be searched for?") }
            let query = rest.joined(separator: " ")
            return try list(history.store.records.filter { $0.matches(query) }, arguments)
        case "read": return try read(rest.first, arguments)
        case "export":
            let records = try rest.first.map { [try find($0)] } ?? history.store.records
            return try DictationExport(named: arguments.value("format") ?? "text").write(records)
        case "stats": return try statistics(arguments)
        case "modes": return try modes(arguments)
        case "switch":
            let mode = try mode(named: rest.joined(separator: " "))
            dictation.selectMode(mode.id)
            return try done("Now using \(mode.title)", arguments)
        case "vocab": return try vocabulary(rest, arguments, input: request.input)
        case "snippets": return try snippets(rest, arguments)
        case "settings": return try settings(rest, arguments)
        case "doctor": return try doctor(arguments)
        case "agents": return try agents(rest, arguments)
        case let name: throw DictationCommandError("Unknown command \(name). Try: bettercast help")
        }
    }

    private func done(_ message: String, _ arguments: DictationArguments) throws -> String {
        arguments.has("json") ? try DictationExport.json(["message": message]) : message + "\n"
    }

    // MARK: Recording

    private func requireModel() throws {
        guard dictation.hasModel else {
            throw DictationCommandError("Download a voice model in Settings > Dictation first")
        }
    }

    private func requestedMode(_ arguments: DictationArguments) throws -> DictationProfile? {
        try arguments.value("mode").map(mode)
    }

    private func record(_ action: String, _ arguments: DictationArguments) throws -> String {
        switch action {
        case "toggle" where !dictation.isRunning, "start":
            guard !dictation.isRunning else { throw DictationCommandError("Already recording") }
            try requireModel()
            if let mode = try requestedMode(arguments) {
                dictation.toggle(mode: mode.id)
            } else {
                dictation.startHandsFree()
            }
            guard dictation.isRunning else { throw DictationCommandError("Recording couldn't start") }
            return try done("Recording", arguments)
        case "toggle", "stop":
            guard dictation.isRunning else { throw DictationCommandError("Nothing is being recorded") }
            dictation.finish()
            return try done("Stopped", arguments)
        case "cancel":
            guard dictation.isRunning else { throw DictationCommandError("Nothing is being recorded") }
            dictation.cancel()
            return try done("Cancelled", arguments)
        default: throw DictationCommandError("Use: record start, stop, toggle or cancel")
        }
    }

    private func dictate(_ arguments: DictationArguments) async throws -> String {
        try requireModel()
        guard !dictation.isRunning else { throw DictationCommandError("Already recording") }
        guard let text = await dictation.words(in: try requestedMode(arguments)) else {
            throw DictationCommandError("Nothing was dictated")
        }
        return arguments.has("json") ? try DictationExport.json(["text": text]) : text + "\n"
    }

    private func transcribe(
        _ words: [String], _ arguments: DictationArguments, in directory: String
    ) async throws -> String {
        guard words.count == 1 else {
            throw DictationCommandError("Name one file, in quotes if it has spaces")
        }
        try requireModel()
        let url = URL(filePath: words[0], relativeTo: URL(filePath: directory, directoryHint: .isDirectory))
            .absoluteURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw DictationCommandError("There is no file at \(url.path)")
        }
        guard DictationHistoryCoordinator.canTranscribe(url) else {
            throw DictationCommandError("\(url.lastPathComponent) isn't an audio or video file")
        }
        let format = try DictationExport(named: arguments.value("format") ?? "text")
        let record = try await history.transcribe(url, mode: try requestedMode(arguments))
        return arguments.has("json") ? try DictationExport.json(record) : try format.write([record])
    }

    // MARK: Looking back

    private func list(_ records: [DictationRecord], _ arguments: DictationArguments) throws -> String {
        let shown = Array(records.prefix(try arguments.limit(default: 20)))
        guard !arguments.has("json") else { return try DictationExport.json(shown) }
        return shown.map { record in
            let line = record.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let preview = line.count > 100 ? line.prefix(99) + "…" : line[...]
            return "\(record.id.uuidString.prefix(8))  \(DictationExport.stamp(record.date))  \(preview)\n"
        }.joined()
    }

    private func read(_ key: String?, _ arguments: DictationArguments) throws -> String {
        let record = try find(key ?? "latest")
        guard !arguments.has("json") else { return try DictationExport.json(record) }
        return (arguments.has("raw") ? record.transcript : record.text) + "\n"
    }

    /// By its whole ID or as much of it as `history` prints.
    private func find(_ key: String) throws -> DictationRecord {
        let records = history.store.records
        if key == "latest" {
            guard let latest = records.first else {
                throw DictationCommandError("There are no dictations yet")
            }
            return latest
        }
        let matches = records.filter { $0.id.uuidString.hasPrefix(key.uppercased()) }
        guard let match = matches.first, !key.isEmpty else {
            throw DictationCommandError("There is no dictation \(key)")
        }
        guard matches.count == 1 else {
            throw DictationCommandError("More than one dictation starts with \(key)")
        }
        return match
    }

    private func statistics(_ arguments: DictationArguments) throws -> String {
        let statistics = DictationStatistics(history.store.records)
        guard !arguments.has("json") else { return try DictationExport.json(statistics) }
        return """
            Dictations: \(statistics.dictations)
            Words: \(statistics.words)
            Words per minute: \(statistics.wordsPerMinute)
            Minutes saved: \(statistics.minutesSaved)

            """
    }

    // MARK: Setting up

    private func change(_ change: (inout DictationLibrary) -> Void) throws {
        guard dictation.library.update(change) else {
            throw DictationCommandError("Dictation's settings file couldn't be changed")
        }
    }

    private func mode(named name: String) throws -> DictationProfile {
        guard let mode = library.profile(key: name) else {
            let names = library.profiles.map(\.title).joined(separator: ", ")
            throw DictationCommandError("There is no mode \(name). Use one of: \(names)")
        }
        return mode
    }

    private func modes(_ arguments: DictationArguments) throws -> String {
        let lines = library.profiles.map {
            ModeLine(id: $0.id, name: $0.title, isActive: $0.id == library.activeProfileID)
        }
        guard !arguments.has("json") else { return try DictationExport.json(lines) }
        return lines.map { ($0.isActive ? "* " : "  ") + $0.name + "\n" }.joined()
    }

    private func vocabulary(
        _ words: [String], _ arguments: DictationArguments, input: String?
    ) throws -> String {
        let word = words.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        switch words.first ?? "list" {
        case "list":
            let known = library.vocabulary.filter { !$0.isReplacement }.map(\.written)
            return arguments.has("json")
                ? try DictationExport.json(known) : known.map { $0 + "\n" }.joined()
        case "add":
            guard !word.isEmpty else { throw DictationCommandError("Which word?") }
            return try add([DictationVocabularyEntry(written: word)], arguments)
        case "remove":
            return try remove(word, arguments) { $0.isReplacement ? nil : $0.written }
        case "import": return try add(DictationVocabulary.entries(csv: input ?? ""), arguments)
        case "export": return DictationVocabulary.csv(library.vocabulary)
        default: throw DictationCommandError("Use: vocab list, add, remove, import or export")
        }
    }

    private func snippets(_ words: [String], _ arguments: DictationArguments) throws -> String {
        switch words.first ?? "list" {
        case "list":
            let snippets = library.vocabulary.filter(\.isReplacement)
            guard !arguments.has("json") else {
                return try DictationExport.json(
                    snippets.map { ["spoken": $0.spoken, "written": $0.written] })
            }
            return DictationVocabulary.csv(snippets).trimmingCharacters(in: .newlines) + "\n"
        case "add":
            guard words.count == 3, !words[1].isBlank else {
                throw DictationCommandError("Use: snippets add \"what you say\" \"what to write\"")
            }
            return try add([DictationVocabularyEntry(spoken: words[1], written: words[2])], arguments)
        case "remove":
            return try remove(words.dropFirst().joined(separator: " "), arguments) {
                $0.isReplacement ? $0.spoken : nil
            }
        default: throw DictationCommandError("Use: snippets list, add or remove")
        }
    }

    private func add(_ entries: [DictationVocabularyEntry], _ arguments: DictationArguments) throws -> String
    {
        let before = library.vocabulary.count
        try change { $0.vocabulary = DictationVocabulary.merging(entries, into: $0.vocabulary) }
        return try done("Added \(library.vocabulary.count - before)", arguments)
    }

    private func remove(
        _ word: String, _ arguments: DictationArguments, by key: (DictationVocabularyEntry) -> String?
    ) throws -> String {
        let before = library.vocabulary.count
        try change {
            $0.vocabulary.removeAll { key($0)?.caseInsensitiveCompare(word) == .orderedSame }
        }
        guard library.vocabulary.count < before else { throw DictationCommandError("There is no \(word)") }
        return try done("Removed \(word)", arguments)
    }

    private func settings(_ words: [String], _ arguments: DictationArguments) throws -> String {
        var values = try Self.values(library.options)
        let isSetting = words.first == "set"
        let words = ["get", "set", "list"].contains(words.first) ? Array(words.dropFirst()) : words
        guard let name = words.first else {
            guard !isSetting else { throw DictationCommandError("Use: settings set <name> <value>") }
            return arguments.has("json")
                ? try DictationExport.json(values)
                : values.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value.commandText)\n" }.joined()
        }
        guard let old = values[name] else { throw DictationCommandError("There is no setting \(name)") }
        guard isSetting else {
            return arguments.has("json")
                ? try DictationExport.json([name: old]) : old.commandText + "\n"
        }
        guard !Self.guarded.contains(name) else {
            throw DictationCommandError("\(name) can only be changed in Settings")
        }
        guard words.count == 2 else { throw DictationCommandError("Use: settings set <name> <value>") }
        values[name] = Self.value(words[1])
        let options = try JSONDecoder().decode(DictationOptions.self, from: JSONEncoder().encode(values))
        // Reading is forgiving, so a value it didn't take shows up as a different one.
        guard try Self.values(options)[name] == values[name] else {
            throw DictationCommandError("\(name) can't be \(words[1])")
        }
        try change { $0.options = options }
        return try done("\(name) = \(words[1])", arguments)
    }

    private static func values(_ options: DictationOptions) throws -> [String: JSONValue] {
        var values = JSONValue(data: try JSONEncoder().encode(options))?.objectValue ?? [:]
        // An unset optional isn't written, yet it is still a setting.
        if values["mouseButton"] == nil { values["mouseButton"] = .null }
        return values
    }

    private static func value(_ text: String) -> JSONValue {
        switch text {
        case "true", "on", "yes": .bool(true)
        case "false", "off", "no": .bool(false)
        case "null": .null
        default: Double(text).map(JSONValue.number) ?? .string(text)
        }
    }

    // MARK: Agents and health

    private func agents(_ words: [String], _ arguments: DictationArguments) throws -> String {
        let action = words.first ?? "list"
        guard action != "list" else {
            let installed = DictationAgent.allCases.map { agent in
                (agent, library.options.agents.contains(agent) && files.isInstalled(agent))
            }
            guard !arguments.has("json") else {
                return try DictationExport.json(
                    Dictionary(uniqueKeysWithValues: installed.map { ($0.0.rawValue, $0.1) }))
            }
            return installed.map { "\($0.0.rawValue)  \($0.1 ? "installed" : "not installed")\n" }.joined()
        }
        let names = DictationAgent.allCases.map(\.rawValue).joined(separator: ", ")
        guard ["install", "remove"].contains(action), words.count == 2,
            let agent = DictationAgent(rawValue: words[1].lowercased())
        else { throw DictationCommandError("Use: agents install or remove, then one of: \(names)") }
        if action == "install" { try files.install(agent) } else { try files.remove(agent) }
        try change {
            $0.options.agents.removeAll { $0 == agent }
            if action == "install" { $0.options.agents.append(agent) }
        }
        return try done("\(agent.title) \(action == "install" ? "installed" : "removed")", arguments)
    }

    private func doctor(_ arguments: DictationArguments) throws -> String {
        let microphone = Permissions.microphoneAccess() == .authorized
        let accessibility = Permissions.isAccessibilityTrusted()
        let screen = Permissions.hasScreenRecording()
        let model = dictation.installedModel(for: nil)
        let rewriting = AppleIntelligenceProvider.status().message
        let globe = Permissions.globeKeyOpensSomething
        let checks = [
            Check(name: "Microphone", isOK: microphone, detail: microphone ? "allowed" : "not allowed"),
            Check(
                name: "Accessibility", isOK: accessibility,
                detail: accessibility ? "allowed" : "not allowed, so text can only be copied"),
            Check(
                name: "Screen Recording", isOK: screen,
                detail: screen ? "allowed" : "not allowed, so drawings have no screenshot"),
            Check(name: "Voice model", isOK: model != nil, detail: model?.title ?? "none downloaded"),
            Check(name: "Apple Intelligence", isOK: rewriting == nil, detail: rewriting ?? "ready"),
            Check(
                name: "Globe key", isOK: !globe,
                detail: globe ? "also opens something in macOS" : "free"),
            Check(
                name: "Settings file", isOK: dictation.library.isAvailable,
                detail: dictation.library.isAvailable ? "readable" : "couldn't be read")
        ]
        guard !arguments.has("json") else { return try DictationExport.json(checks) }
        return checks.map { "\($0.isOK ? "ok " : "!! ") \($0.name): \($0.detail)\n" }.joined()
    }
}

extension JSONValue {
    fileprivate var commandText: String {
        switch self {
        case .string(let text): text
        case .null: "null"
        case .array(let items): items.isEmpty ? "none" : items.map(\.commandText).joined(separator: ", ")
        default: (try? DictationExport.json(self).trimmingCharacters(in: .newlines)) ?? ""
        }
    }
}
