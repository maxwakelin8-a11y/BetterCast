import DictationCore
import Foundation
import ProcessIO
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Command arguments and formats")
    struct CommandFormatTests {
        private func record(_ text: String, segments: [DictationTranscript.Segment] = []) -> DictationRecord {
            var record = DictationRecord()
            record.text = text
            record.transcript = text
            record.segments = segments
            return record
        }

        @Test("Flags, options and words come apart in any order")
        func arguments() throws {
            let parsed = try DictationArguments(["search", "--json", "a", "--limit=3", "--mode", "x", "b"])
            #expect(parsed.words == ["search", "a", "b"])
            #expect(parsed.has("json"))
            #expect(parsed.value("mode") == "x")
            #expect(try parsed.limit(default: 20) == 3)
            #expect(try DictationArguments(["read", "--", "--json"]).words == ["read", "--json"])
        }

        @Test(
            "What can't be meant is refused",
            arguments: [["--wat"], ["--mode"], ["--json=1"]])
        func refuses(_ arguments: [String]) {
            #expect(throws: DictationCommandError.self) { try DictationArguments(arguments) }
        }

        @Test("A limit has to be a whole number above zero", arguments: ["0", "-1", "x"])
        func badLimit(_ limit: String) throws {
            let parsed = try DictationArguments(["history", "--limit=\(limit)"])
            #expect(throws: DictationCommandError.self) { try parsed.limit(default: 20) }
        }

        @Test("CSV quotes what would break a row")
        func csv() throws {
            let lines = try DictationExport(named: "CSV").write([record("say \"hi\", then go")])
            #expect(lines.hasPrefix("id,date,seconds,mode,app,text,transcript\n"))
            #expect(lines.contains("\"say \"\"hi\"\", then go\""))
        }

        @Test("Words join into cues that end with a sentence")
        func subtitles() throws {
            let spoken = record(
                "Hello there. Next",
                segments: [
                    .init(start: 0, end: 0.4, text: "Hello"), .init(start: 0.5, end: 1, text: "there."),
                    .init(start: 1.2, end: 1.75, text: "Next")
                ])
            #expect(
                try DictationExport.srt.write([spoken]) == """
                    1
                    00:00:00,000 --> 00:00:01,000
                    Hello there.

                    2
                    00:00:01,200 --> 00:00:01,750
                    Next

                    """)
            #expect(try DictationExport.vtt.write([spoken]).hasPrefix("WEBVTT\n\n00:00:00.000 --> "))
            #expect(throws: DictationCommandError.self) { try DictationExport.srt.write([record("x")]) }
        }
    }

    @Suite("MCP server")
    struct CommandMCPTests {
        private func call(
            _ line: String, run: ([String]) -> DictationCommandReply = { _ in .init() }
        ) throws -> [String: JSONValue] {
            let answer = DictationMCP.respond(to: Data(line.utf8), version: "1", run: run)
            let reply = try #require(answer)
            #expect(reply.last == 0x0A)
            #expect(reply.dropLast().contains(0x0A) == false)
            let value = try #require(JSONValue(data: reply))
            return try #require(value.objectValue)
        }

        @Test("It introduces itself and lists its tools")
        func introduces() throws {
            let hello = try call(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
            let result = try #require(hello["result"]?.objectValue)
            #expect(result["protocolVersion"]?.stringValue == MCPProtocol.version)
            let list = try call(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#)
            #expect(list["id"] == .string("a"))
            #expect(list["result"]?.objectValue?["tools"]?.arrayValue?.isEmpty == false)
        }

        @Test("A call becomes a command, and its words can't pass for options")
        func calls() throws {
            var asked: [String] = []
            let line = """
                {"id":2,"method":"tools/call","params":{"name":"search_dictations",\
                "arguments":{"query":"--mode x","limit":1e30}}}
                """
            let reply = try call(line) {
                asked = $0
                return DictationCommandReply(output: "[]")
            }
            #expect(asked == ["search", "--json", "--limit=10000", "--", "--mode x"])
            #expect(reply["result"]?.objectValue?["isError"] == .bool(false))
        }

        @Test("Mistakes are answered, and notifications are not")
        func mistakes() throws {
            #expect(try call("nonsense")["error"] != nil)
            #expect(try call(#"{"id":1,"method":"wat"}"#)["error"] != nil)
            let missing = #"{"id":1,"method":"tools/call","params":{"name":"read_dictation"}}"#
            #expect(try call(missing)["error"] != nil)
            let notice = Data(#"{"method":"notifications/initialized"}"#.utf8)
            #expect(DictationMCP.respond(to: notice, version: "1") { _ in .init() } == nil)
        }
    }

    @Suite("Command socket", .timeLimit(.minutes(1)))
    @MainActor
    struct CommandSocketTests {
        private let folder: ScratchDirectory
        private var path: String { folder.url.appending(path: "s").path }

        init() throws {
            // A socket's path has to fit in 104 bytes, which the usual temporary folder nearly fills.
            folder = try ScratchDirectory("s", in: URL(filePath: "/tmp"))
        }

        @concurrent
        private static func send(_ words: [String], to path: String) async throws -> DictationCommandReply? {
            try DictationCommandSocket.send(DictationCommandRequest(arguments: words), path: path)
        }

        @Test("A request is answered until the server stops")
        func answers() async throws {
            let server = DictationCommandServer(path: path) {
                DictationCommandReply(output: $0.arguments.joined(separator: "+"))
            }
            try server.setListening(true)
            #expect(try await Self.send(["a", "b"], to: path)?.output == "a+b")
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
            try server.setListening(false)
            #expect(!FileManager.default.fileExists(atPath: path))
            #expect(try await Self.send(["a"], to: path) == nil)
        }

        @Test("One left behind by a crash is replaced")
        func replacesStale() async throws {
            try Data().write(to: URL(filePath: path))
            let server = DictationCommandServer(path: path) { _ in DictationCommandReply(output: "ok") }
            try server.setListening(true)
            #expect(try await Self.send([], to: path)?.output == "ok")
            try server.setListening(false)
        }

        @Test("A client that goes away cancels its request")
        func hangsUp() async throws {
            let (cancelled, continuation) = AsyncStream<Bool>.makeStream()
            let (started, begin) = AsyncStream<Void>.makeStream()
            let server = DictationCommandServer(path: path) { _ in
                begin.yield()
                try? await Task.sleep(for: .seconds(60))
                continuation.yield(Task.isCancelled)
                return DictationCommandReply()
            }
            try server.setListening(true)
            let client = Process()
            client.executableURL = URL(filePath: "/usr/bin/perl")
            // The length comes first, as `PipeFraming` writes it.
            client.arguments = ["-e", Self.client, path]
            let input = Pipe()
            client.standardInput = input
            try PipeFraming.write(
                DictationCommandRequest(arguments: ["dictate"]), to: input.fileHandleForWriting,
                maximum: DictationCommandRequest.maximumBytes)
            try client.run()
            try input.fileHandleForWriting.close()
            for await _ in started { break }
            client.terminate()
            for await wasCancelled in cancelled {
                #expect(wasCancelled)
                break
            }
            try server.setListening(false)
        }

        private static let client = """
            use Socket; socket(S, PF_UNIX, SOCK_STREAM, 0) or die; connect(S, sockaddr_un($ARGV[0])) or die;
            local $/; syswrite(S, <STDIN>); sleep 60;
            """
    }

    @Suite("Command-line installer")
    struct CommandInstallTests {
        @Test("It takes the first folder it can write to, and leaves with only its own file")
        func installs() throws {
            let scratch = try ScratchDirectory("dictation-command")
            let first = scratch.url.appending(path: "missing")
            let second = scratch.url.appending(path: "bin")
            try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
            let install = DictationCommandInstall(folders: [first, second], executable: "/bin/echo")
            #expect(install.installed == nil)
            let script = try install.install()
            #expect(script.deletingLastPathComponent().lastPathComponent == "bin")
            #expect(FileManager.default.isExecutableFile(atPath: script.path))
            #expect(try install.install() == script)

            let run = Process()
            let output = Pipe()
            run.executableURL = script
            run.arguments = ["a b"]
            run.standardOutput = output
            try run.run()
            let printed = try output.fileHandleForReading.readToEnd()
            #expect(printed.map { String(decoding: $0, as: UTF8.self) } == "--role=cli a b\n")

            try install.remove()
            #expect(install.installed == nil)
        }

        @Test("Someone else's command of the same name is left alone")
        func keepsOthers() throws {
            let scratch = try ScratchDirectory("dictation-command")
            let theirs = scratch.url.appending(path: DictationCommandHelp.name)
            try Data("theirs".utf8).write(to: theirs)
            let install = DictationCommandInstall(folders: [scratch.url], executable: "/bin/echo")
            #expect(throws: DictationCommandError.self) { try install.install() }
            try install.remove()
            #expect(try String(contentsOf: theirs, encoding: .utf8) == "theirs")
        }
    }

    @Suite("Command runner", .timeLimit(.minutes(1)))
    @MainActor
    struct CommandRunnerTests {
        private let recording: DictationRecording
        private let scratch: ScratchDirectory
        private let store: DictationHistoryStore
        private let agents: DictationAgentCoordinator
        private let runner: DictationCommandRunner

        init() throws {
            recording = try DictationRecording(preset: .voiceToText)
            recording.library.update { $0.options.allowsCommandLine = true }
            scratch = try ScratchDirectory("dictation-runner")
            store = DictationHistoryStore(directory: scratch.url.appending(path: "entries"))
            agents = DictationAgentCoordinator(panel: nil, frontProcess: { 1 }, dictate: { nil })
            let history = DictationHistoryCoordinator(
                store: store, dictation: recording.coordinator, activation: nil, copyText: { _ in },
                showMessage: { _, _ in })
            runner = DictationCommandRunner(
                dictation: recording.coordinator, history: history, agents: agents,
                files: DictationAgentFiles(home: scratch.url, executable: "/bin/echo"))
        }

        private func run(_ words: String..., input: String? = nil) async -> DictationCommandReply {
            await runner.run(
                DictationCommandRequest(arguments: words, directory: scratch.url.path, input: input))
        }

        @Test("Nothing is answered until it is allowed")
        func isOffByDefault() async {
            recording.library.update { $0.options.allowsCommandLine = false }
            #expect(await run("history").error != nil)
            #expect(await run("settings", "set", "allowsCommandLine", "true").error != nil)
            #expect(!recording.library.library.options.allowsCommandLine)
            recording.shutdown()
        }

        @Test("Dictating prints the words instead of delivering them")
        func dictates() async throws {
            async let reply = run("dictate")
            while !recording.capture.isRecording { await Task.yield() }
            #expect(await run("record", "start").error != nil)
            #expect(await run("stop").error == nil)
            try await recording.nextTranscript().finish("printed words")
            #expect(await reply == DictationCommandReply(output: "printed words\n"))
            #expect(recording.output.copies.isEmpty)
            recording.shutdown()
        }

        @Test("Hanging up on a dictation stops the recording")
        func abandons() async {
            let work = Task { await run("dictate") }
            while !recording.capture.isRecording { await Task.yield() }
            work.cancel()
            #expect(await work.value.error != nil)
            #expect(!recording.coordinator.isRunning)
            recording.shutdown()
        }

        @Test("Past dictations are listed, searched and read by the start of their ID")
        func looksBack() async throws {
            var older = DictationRecord()
            older.date = .now.addingTimeInterval(-60)
            older.text = "Buy oat milk"
            older.transcript = "um buy oat milk"
            var newer = DictationRecord()
            newer.text = "Call the bank"
            store.add(older)
            store.add(newer)
            #expect(await run("history", "--limit", "1").output.contains("Call the bank"))
            let found = await run("search", "milk", "oat").output
            #expect(found.contains("Buy oat milk") && !found.contains("bank"))
            let id = String(older.id.uuidString.prefix(8)).lowercased()
            #expect(await run("read", id, "--raw").output == "um buy oat milk\n")
            #expect(await run("read", "latest").output == "Call the bank\n")
            #expect(await run("read", "").error != nil)
            #expect(await run("read", "zz").error != nil)
            let json = await run("history", "--json").output
            #expect(JSONValue(data: Data(json.utf8))?.arrayValue?.count == 2)
            recording.shutdown()
        }

        @Test("Words and snippets come and go")
        func vocabulary() async {
            #expect(await run("vocab", "add", "Cohere", "Labs").output == "Added 1\n")
            #expect(await run("vocab").output == "Cohere Labs\n")
            #expect(await run("snippets", "add", "my address", "1 Main St").error == nil)
            #expect(await run("vocab").output == "Cohere Labs\n")
            #expect(await run("snippets", "remove", "my", "address").error == nil)
            #expect(await run("vocab", "remove", "cohere labs").error == nil)
            #expect(await run("vocab", "remove", "cohere labs").error != nil)
            #expect(recording.library.library.vocabulary.isEmpty)
            recording.shutdown()
        }

        @Test("A setting only takes a value it can hold")
        func settings() async {
            #expect(await run("settings", "set", "typesText", "on").error == nil)
            #expect(await run("settings", "get", "typesText").output == "true\n")
            #expect(await run("settings", "set", "mouseButton", "3").error == nil)
            #expect(recording.library.library.options.mouseButton == 3)
            #expect(await run("settings", "set", "mouseButton", "null").error == nil)
            #expect(recording.library.library.options.mouseButton == nil)
            #expect(await run("settings", "set", "panelStyle", "huge").error != nil)
            #expect(await run("settings", "set", "soundVolume", "4").error != nil)
            #expect(await run("settings", "set", "agents", "claude").error != nil)
            #expect(await run("settings", "wat").error != nil)
            recording.shutdown()
        }

        @Test("Modes are listed and switched by name")
        func modes() async throws {
            let other = DictationProfile(name: "Letters", preset: .voiceToText)
            recording.library.update { $0.profiles.append(other) }
            #expect(await run("switch", "letters").error == nil)
            #expect(recording.library.library.activeProfileID == other.id)
            #expect(await run("modes").output.contains("* Letters\n"))
            #expect(await run("switch", "nope").error != nil)
            #expect(await run("wat").error != nil)
            recording.shutdown()
        }

        @Test("A file is found from where the command was typed")
        func transcribes() async throws {
            try DictationAudioFile.write(
                Speech.tone(seconds: 1), to: scratch.url.appending(path: "talk.m4a"))
            async let answered: Void = recording.nextTranscript().finish("from a file")
            let reply = await run("transcribe", "talk.m4a")
            try await answered
            #expect(reply == DictationCommandReply(output: "from a file\n"))
            #expect(await run("transcribe", "missing.m4a").error != nil)
            recording.shutdown()
        }

        @Test("An agent's hook is answered only once that agent is installed")
        func hooks() async throws {
            let payload = #"{"hook_event_name":"Stop","last_assistant_message":"Done","cwd":"/a/b"}"#
            #expect(await run("agents", "hook", "claude", input: payload) == DictationCommandReply())
            #expect(await run("agents", "install", "claude").error == nil)
            #expect(await run("agents").output.contains("claude  installed"))
            async let reply = run("agents", "hook", "claude", input: payload)
            while agents.current == nil { await Task.yield() }
            #expect(agents.current?.prompt.project == "b")
            agents.draft = "Now test it"
            agents.submit()
            #expect(await reply.output == #"{"decision":"block","reason":"Now test it"}"#)
            #expect(await run("agents", "remove", "claude").error == nil)
            #expect(recording.library.library.options.agents.isEmpty)
            recording.shutdown()
        }

        @Test("The check-up runs")
        func doctor() async {
            #expect(await run("doctor").output.contains("Voice model"))
            recording.shutdown()
        }
    }
}
