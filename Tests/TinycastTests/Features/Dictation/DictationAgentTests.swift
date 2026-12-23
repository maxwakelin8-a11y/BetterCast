import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Coding agent hooks")
    struct AgentHookTests {
        private func files() throws -> (DictationAgentFiles, ScratchDirectory) {
            let scratch = try ScratchDirectory("dictation-agents")
            return (DictationAgentFiles(home: scratch.url, executable: "/A B/it's"), scratch)
        }

        @Test(
            "Hooks go in beside the person's own and come out without a trace",
            arguments: DictationAgent.allCases)
        func roundTrip(_ agent: DictationAgent) throws {
            let (files, scratch) = try files()
            let url = scratch.url.appending(path: agent.configuration)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let own =
                #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]},"model":"x","version":1}"#
            try Data(own.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let before = JSONValue(data: try Data(contentsOf: url))

            try files.install(agent)
            try files.install(agent)
            #expect(files.isInstalled(agent))
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(text.contains("mine"))
            let events = agent == .claude ? 3 : agent == .codex ? 2 : 1
            #expect(text.components(separatedBy: "agents hook \(agent.rawValue)").count - 1 == events)
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)

            try files.remove(agent)
            #expect(!files.isInstalled(agent))
            #expect(JSONValue(data: try Data(contentsOf: url)) == before)
        }

        @Test("A file that can't be read is left alone")
        func keepsUnreadable() throws {
            let (files, scratch) = try files()
            let url = scratch.url.appending(path: ".claude/settings.json")
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{ // mine".utf8).write(to: url)
            #expect(throws: DictationCommandError.self) { try files.install(.claude) }
            #expect(try String(contentsOf: url, encoding: .utf8) == "{ // mine")
        }

        @Test("A leftover hook succeeds quietly once the app is gone")
        func leftover() throws {
            let shell = Process()
            shell.executableURL = URL(filePath: "/bin/sh")
            shell.arguments = ["-c", DictationAgent.claude.hookCommand(executable: "/no/it's here")]
            try shell.run()
            shell.waitUntilExit()
            #expect(shell.terminationStatus == 0)
        }

        private let approval = """
            {"hook_event_name":"PermissionRequest","tool_name":"Bash","cwd":"/x/app",\
            "tool_input":{"command":"rm -rf build"},"permission_suggestions":[{"type":"addRules"}]}
            """

        @Test("An approval shows the whole command and answers in the agent's own form")
        func approvals() throws {
            let hook = try #require(DictationAgentHook(agent: .claude, payload: approval))
            #expect(
                hook.prompt.kind == .approval(tool: "Bash", detail: "rm -rf build", canAlwaysAllow: true))
            #expect(hook.output(for: nil).isEmpty)
            #expect(
                hook.output(for: .alwaysAllow).contains(#""updatedPermissions":[{"type":"addRules"}]"#))
            #expect(hook.output(for: .deny("")).contains(#""behavior":"deny""#))
            let codex = try #require(DictationAgentHook(agent: .codex, payload: approval))
            #expect(
                codex.prompt.kind == .approval(tool: "Bash", detail: "rm -rf build", canAlwaysAllow: false))
            #expect(!codex.output(for: .alwaysAllow).contains("updatedPermissions"))
        }

        @Test("Answers go back with the questions they belong to")
        func questions() throws {
            let payload = """
                {"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":\
                [{"question":"Which?","multiSelect":true,"options":[{"label":"Red","description":"r"}]}]}}
                """
            let hook = try #require(DictationAgentHook(agent: .claude, payload: payload))
            let question = DictationAgentPrompt.Question(
                text: "Which?", options: [.init(label: "Red", detail: "r")], allowsSeveral: true)
            #expect(hook.prompt.kind == .questions([question]))
            let output = hook.output(for: .answers(["Which?": "Red"]))
            #expect(output.contains(#""answers":{"Which?":"Red"}"#))
            #expect(output.contains(#""permissionDecision":"allow""#))
        }

        @Test("What isn't a question is let through", arguments: ["", "[]", #"{"hook_event_name":"Other"}"#])
        func ignores(_ payload: String) {
            #expect(DictationAgentHook(agent: .claude, payload: payload) == nil)
        }

        @Test("An agent nobody watches isn't held up")
        func unattended() {
            #expect(DictationCommandTool.isUnattended(["CLAUDE_CODE_ENTRYPOINT": "sdk-cli"]))
            #expect(DictationCommandTool.isUnattended(["CLAUDE_CODE_SESSION_ATTENDED": "0"]))
            #expect(!DictationCommandTool.isUnattended(["CLAUDE_CODE_ENTRYPOINT": "cli"]))
            #expect(!DictationCommandTool.isUnattended([:]))
        }
    }

    @Suite("Spoken answers")
    struct AgentSpeechTests {
        @Test(
            "Only a plain yes allows",
            arguments: [
                ("Yes.", .allow), ("Go ahead!", .allow), ("Always allow", .alwaysAllow), ("No", .deny("")),
                ("Don’t do it.", .deny("")), ("No, use npm instead", .deny("No, use npm instead")),
                ("Yes but not in that folder", nil), ("What does it do?", nil), ("", nil)
            ] as [(String, DictationAgentAnswer?)])
        func approval(_ text: String, _ expected: DictationAgentAnswer?) {
            #expect(DictationAgentSpeech.approval(text, canAlwaysAllow: true) == expected)
        }

        @Test("Always means nothing where it isn't offered")
        func always() {
            #expect(DictationAgentSpeech.approval("always allow", canAlwaysAllow: false) == nil)
        }

        @Test(
            "An option is found by name or by place",
            arguments: [
                ("The second one, please", "Dark blue"), ("dark blue", "Dark blue"), ("Red.", "Red"),
                ("Let's go with red", "Red"), ("Not red", "Not red"),
                ("Something warmer", "Something warmer"),
                ("Red or dark blue", "Red or dark blue")
            ])
        func answer(_ text: String, _ expected: String) {
            let question = DictationAgentPrompt.Question(
                text: "Colour?", options: [.init(label: "Red"), .init(label: "Dark blue")])
            #expect(DictationAgentSpeech.answer(text, to: question) == expected)
        }
    }

    @Suite("Agent pop-up", .timeLimit(.minutes(1)))
    @MainActor
    struct AgentCoordinatorTests {
        @MainActor
        private final class Front { var process: Int32? }

        private let front = Front()
        private let agents: DictationAgentCoordinator

        init() {
            let front = front
            agents = DictationAgentCoordinator(
                panel: nil, frontProcess: { front.process }, dictate: { "yes" })
        }

        private func ask(_ kind: DictationAgentPrompt.Kind) -> Task<DictationAgentAnswer?, Never> {
            Task { await agents.ask(DictationAgentPrompt(agent: .claude, kind: kind), ancestors: [7]) }
        }

        private func waitFor(_ count: Int) async {
            while agents.requests.count != count { await Task.yield() }
        }

        private let approval = DictationAgentPrompt.Kind.approval(
            tool: "Bash", detail: "ls", canAlwaysAllow: false)

        @Test("Someone looking at the agent is asked there")
        func staysAway() async {
            front.process = 7
            #expect(await ask(approval).value == nil)
            front.process = 8
            let asked = ask(approval)
            await waitFor(1)
            front.process = 7
            agents.frontChanged()
            #expect(await asked.value == nil)
            #expect(agents.current == nil)
        }

        @Test("A spoken yes allows")
        func talks() async {
            let asked = ask(approval)
            await waitFor(1)
            agents.talk()
            #expect(agents.isTalking)
            #expect(await asked.value == .allow)
        }

        @Test("Unclear words wait to be confirmed by hand")
        func unclear() async {
            let asked = ask(approval)
            await waitFor(1)
            agents.heard("maybe later")
            #expect(agents.draft == "maybe later")
            agents.deny()
            #expect(await asked.value == .deny("maybe later"))
        }

        @Test("Questions are asked in turn, and each request waits for the one before")
        func inTurn() async {
            let first = ask(
                .questions([
                    .init(text: "One?", options: [.init(label: "A"), .init(label: "B")]),
                    .init(
                        text: "Two?", options: [.init(label: "C"), .init(label: "D")], allowsSeveral: true)
                ]))
            await waitFor(1)
            let second = ask(.finished("Done"))
            await waitFor(2)
            agents.pick("B")
            #expect(agents.question?.text == "Two?")
            agents.pick("D")
            agents.pick("C")
            agents.draft = "and E"
            agents.submit()
            #expect(await first.value == .answers(["One?": "B", "Two?": "C, D, and E"]))
            #expect(agents.draft.isEmpty)
            second.cancel()
            #expect(await second.value == nil)
            #expect(agents.current == nil)
        }
    }
}
