import Foundation

/// A coding agent that can ask for the person through its hooks.
enum DictationAgent: String, CaseIterable, Codable, Identifiable, Sendable {
    case claude, codex, cursor

    /// How long a hook may hold its agent up, which has to outlast someone finding the pop-up.
    private static let patience = 600

    var id: Self { self }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        }
    }

    /// Where the agent keeps its own files, so its presence says the agent is used here.
    var folder: String {
        switch self {
        case .claude: ".claude"
        case .codex: ".codex"
        case .cursor: ".cursor"
        }
    }

    var configuration: String {
        switch self {
        case .claude: folder + "/settings.json"
        case .codex, .cursor: folder + "/hooks.json"
        }
    }

    private var events: [(name: String, matcher: String?)] {
        switch self {
        case .claude: [("Stop", nil), ("PermissionRequest", nil), ("PreToolUse", "AskUserQuestion")]
        case .codex: [("Stop", nil), ("PermissionRequest", nil)]
        case .cursor: [("stop", nil)]
        }
    }

    // MARK: Hooks

    /// Quiet when the app has moved or gone, so an agent never trips over a leftover hook.
    func hookCommand(executable: String) -> String {
        let path = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "[ ! -x \(path) ] || \(path) --role=cli agents hook \(rawValue)"
    }

    private var marker: String { "--role=cli agents hook \(rawValue)" }

    func isInstalled(in configuration: [String: Any]) -> Bool {
        let hooks = configuration["hooks"] as? [String: Any] ?? [:]
        return events.allSatisfy { event in
            (hooks[event.name] as? [Any] ?? []).contains(where: isOurs)
        }
    }

    /// Everything else in the file is the person's and comes back as it was.
    func installing(executable: String, in configuration: [String: Any]) throws -> [String: Any] {
        var configuration = try removing(from: configuration)
        var hooks = configuration["hooks"] as? [String: Any] ?? [:]
        let command: [String: Any] = [
            "command": hookCommand(executable: executable), "timeout": Self.patience
        ]
        for event in events {
            var group = command
            if self != .cursor {
                group = ["hooks": [command.merging(["type": "command"]) { $1 }]]
                if let matcher = event.matcher { group["matcher"] = matcher }
            }
            hooks[event.name] = (hooks[event.name] as? [Any] ?? []) + [group]
        }
        configuration["hooks"] = hooks
        if self == .cursor, configuration["version"] == nil { configuration["version"] = 1 }
        return configuration
    }

    func removing(from configuration: [String: Any]) throws -> [String: Any] {
        guard let value = configuration["hooks"] else { return configuration }
        guard var hooks = value as? [String: Any] else {
            throw DictationCommandError("\(title)'s hooks aren't in a form that can be changed")
        }
        for (name, value) in hooks {
            guard let groups = value as? [Any], groups.contains(where: isOurs) else { continue }
            let kept = groups.compactMap(withoutOurs)
            hooks[name] = kept.isEmpty ? nil : kept
        }
        var configuration = configuration
        configuration["hooks"] = hooks.isEmpty ? nil : hooks
        return configuration
    }

    private func isOurs(_ group: Any) -> Bool {
        guard let group = group as? [String: Any] else { return false }
        if (group["command"] as? String)?.contains(marker) == true { return true }
        return (group["hooks"] as? [Any])?.contains(where: isOurs) == true
    }

    private func withoutOurs(_ group: Any) -> Any? {
        guard isOurs(group), var kept = group as? [String: Any], let hooks = kept["hooks"] as? [Any] else {
            return isOurs(group) ? nil : group
        }
        let others = hooks.filter { !isOurs($0) }
        kept["hooks"] = others
        return others.isEmpty ? nil : kept
    }
}

/// Something an agent waits for, as its pop-up shows it.
struct DictationAgentPrompt: Equatable, Sendable {
    struct Question: Equatable, Sendable {
        var text: String
        var options: [Option] = []
        var allowsSeveral = false
    }

    struct Option: Equatable, Sendable {
        var label: String
        var detail = ""
    }

    enum Kind: Equatable, Sendable {
        case finished(String)
        case approval(tool: String, detail: String, canAlwaysAllow: Bool)
        case questions([Question])
    }

    var agent: DictationAgent
    var project = ""
    var kind: Kind
}

enum DictationAgentAnswer: Equatable, Sendable {
    case reply(String)
    case allow
    case alwaysAllow
    case deny(String)
    /// By question.
    case answers([String: String])
}

/// Both halves of one hook call: what the agent said, and the answer in the form it expects.
struct DictationAgentHook: Sendable {
    let prompt: DictationAgentPrompt
    private let agent: DictationAgent
    private let input: [String: JSONValue]

    /// Nil when there is nothing to ask, and the agent then carries on by itself.
    init?(agent: DictationAgent, payload: String) {
        guard case .object(let input)? = JSONValue(data: Data(payload.utf8)),
            let kind = Self.kind(input, agent: agent)
        else { return nil }
        self.agent = agent
        self.input = input
        let folder = input["cwd"]?.stringValue ?? input["workspace_roots"]?.arrayValue?.first?.stringValue
        prompt = DictationAgentPrompt(
            agent: agent, project: folder.map { ($0 as NSString).lastPathComponent } ?? "", kind: kind)
    }

    private static func kind(
        _ input: [String: JSONValue], agent: DictationAgent
    ) -> DictationAgentPrompt.Kind? {
        let tool = input["tool_name"]?.stringValue ?? ""
        let parameters = input["tool_input"]?.objectValue ?? [:]
        switch input["hook_event_name"]?.stringValue {
        case "Stop": return .finished(input["last_assistant_message"]?.stringValue ?? "")
        case "stop":
            guard input["status"]?.stringValue == "completed" else { return nil }
            return .finished("")
        case "PermissionRequest":
            // Its own hook already asked; the agent falls back to this when nobody answered.
            guard tool != "AskUserQuestion" else { return nil }
            let suggestions = input["permission_suggestions"]?.arrayValue ?? []
            return .approval(
                tool: tool, detail: detail(of: parameters),
                canAlwaysAllow: agent == .claude && !suggestions.isEmpty)
        case "PreToolUse" where tool == "AskUserQuestion":
            let questions = (parameters["questions"]?.arrayValue ?? []).compactMap(question)
            return questions.isEmpty ? nil : .questions(questions)
        default: return nil
        }
    }

    private static func question(_ value: JSONValue) -> DictationAgentPrompt.Question? {
        guard let value = value.objectValue, let text = value["question"]?.stringValue else { return nil }
        let options = (value["options"]?.arrayValue ?? []).compactMap { option in
            option.objectValue.flatMap { option in
                option["label"]?.stringValue.map {
                    DictationAgentPrompt.Option(label: $0, detail: option["description"]?.stringValue ?? "")
                }
            }
        }
        return .init(text: text, options: options, allowsSeveral: value["multiSelect"]?.boolValue ?? false)
    }

    /// All of it, since an approval is only worth asking for when what is approved can be seen.
    private static func detail(of parameters: [String: JSONValue]) -> String {
        for name in ["command", "plan", "url"] {
            if let text = parameters[name]?.stringValue { return text }
        }
        return parameters.sorted { $0.key < $1.key }.map { name, value in
            let text = value.stringValue ?? DictationAgentHook.encode(value.jsonObject)
            return "\(name): \(text)"
        }.joined(separator: "\n")
    }

    func output(for answer: DictationAgentAnswer?) -> String {
        guard let answer else { return "" }
        let event = input["hook_event_name"]?.stringValue ?? ""
        switch answer {
        case .reply(let text):
            if agent == .cursor { return Self.encode(["followup_message": text]) }
            return Self.encode(["decision": "block", "reason": text])
        case .allow: return Self.decision(event, ["behavior": "allow"])
        case .alwaysAllow:
            var decision: [String: Any] = ["behavior": "allow"]
            // Codex refuses the whole answer when it holds a field it doesn't know.
            if agent == .claude, let rules = input["permission_suggestions"]?.arrayValue {
                decision["updatedPermissions"] = rules.map(\.jsonObject)
            }
            return Self.decision(event, decision)
        case .deny(let message):
            let message = message.isBlank ? "The person said no." : message
            return Self.decision(event, ["behavior": "deny", "message": message])
        case .answers(let answers):
            var updated = input["tool_input"]?.objectValue?.mapValues(\.jsonObject) ?? [:]
            updated["answers"] = answers
            return Self.encode(
                [
                    "hookSpecificOutput": [
                        "hookEventName": event, "permissionDecision": "allow", "updatedInput": updated
                    ]
                ])
        }
    }

    private static func decision(_ event: String, _ decision: [String: Any]) -> String {
        encode(["hookSpecificOutput": ["hookEventName": event, "decision": decision]])
    }

    private static func encode(_ value: Any) -> String {
        let data = try? JSONSerialization.data(
            withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// Turns spoken words into an answer, and only ever into one that was clearly meant.
enum DictationAgentSpeech {
    private static let yes: Set<String> = [
        "yes", "yeah", "yep", "yup", "sure", "ok", "okay", "allow", "allow it", "approve", "approved",
        "approve it", "accept", "go ahead", "do it", "yes please", "yes go ahead", "yes allow it",
        "yes do it", "yes approve it", "sounds good", "looks good"
    ]
    private static let always: Set<String> = [
        "always", "always allow", "always allow it", "yes always", "yes always allow", "allow always"
    ]
    private static let no: Set<String> = [
        "no", "nope", "deny", "deny it", "denied", "reject", "reject it", "decline", "no thanks",
        "don't", "don't allow", "don't allow it", "don't do it", "do not", "do not allow", "stop",
        "no don't", "no stop", "cancel"
    ]
    private static let ordinals = [
        ["first", "one", "1", "a"], ["second", "two", "2", "b"], ["third", "three", "3", "c"],
        ["fourth", "four", "4", "d"]
    ]

    /// Nil when it isn't plainly a yes or a no, which a person then has to confirm by hand.
    static func approval(_ text: String, canAlwaysAllow: Bool) -> DictationAgentAnswer? {
        let words = normalized(text)
        if canAlwaysAllow, always.contains(words) { return .alwaysAllow }
        if yes.contains(words) { return .allow }
        if no.contains(words) { return .deny("") }
        let first = words.split(separator: " ").first
        return first == "no" || first == "don't" || first == "deny"
            ? .deny(text.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
    }

    /// The options that were named, or the words themselves as an answer of one's own.
    static func answer(_ text: String, to question: DictationAgentPrompt.Question) -> String {
        let words = normalized(text)
        let labels = question.options.map(\.label)
        if let exact = labels.first(where: { normalized($0) == words }) { return exact }
        var bare = words.split(separator: " ").map(String.init)
        bare.removeAll { ["the", "option", "number", "choice", "please", "answer"].contains($0) }
        if bare.count > 1, bare.last == "one" { bare.removeLast() }
        if bare.count == 1, let index = ordinals.firstIndex(where: { $0.contains(bare[0]) }),
            labels.indices.contains(index)
        {
            return labels[index]
        }
        let named = labels.filter { " \(words) ".contains(" \(normalized($0)) ") }
        let isNegated = bare.contains { ["not", "no", "don't", "neither", "except", "without"].contains($0) }
        if !isNegated, named.count == 1 || question.allowsSeveral && !named.isEmpty {
            return named.joined(separator: ", ")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.joined(separator: " ")
    }
}
