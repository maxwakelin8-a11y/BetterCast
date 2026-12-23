import AppKit

/// The app's executable run as `bettercast`: it passes the words on and prints what comes back.
enum DictationCommandTool {
    private static let launchPatience = 20.0

    static func run() -> Never {
        let arguments = Array(CommandLine.arguments.dropFirst()).filter {
            $0 != ProcessRole.commandLine.argument
        }
        switch arguments.first {
        case nil, "help", "--help", "-h": finish(DictationCommandReply(output: DictationCommandHelp.text))
        case "version", "--version": finish(DictationCommandReply(output: version + "\n"))
        case "mcp": serveMCP()
        case "agents" where arguments.dropFirst().first == "hook": answerHook(arguments)
        default:
            let readsInput = arguments.prefix(2) == ["vocab", "import"]
            finish(ask(arguments, input: readsInput ? readInput() : nil))
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    private static func finish(_ reply: DictationCommandReply) -> Never {
        try? FileHandle.standardOutput.write(contentsOf: Data(reply.output.utf8))
        if let error = reply.error {
            try? FileHandle.standardError.write(
                contentsOf: Data("\(DictationCommandHelp.name): \(error)\n".utf8))
        }
        exit(reply.exitCode)
    }

    private static func readInput() -> String {
        String(decoding: (try? FileHandle.standardInput.readToEnd()) ?? Data(), as: UTF8.self)
    }

    private static func serveMCP() -> Never {
        while let line = readLine() {
            guard !line.isBlank else { continue }
            let answer = DictationMCP.respond(to: Data(line.utf8), version: version) { ask($0, input: nil) }
            if let answer { try? FileHandle.standardOutput.write(contentsOf: answer) }
        }
        exit(0)
    }

    /// Never fails and never launches the app: an agent has to carry on as if this weren't here.
    private static func answerHook(_ arguments: [String]) -> Never {
        guard !isUnattended(ProcessInfo.processInfo.environment) else { exit(0) }
        var request = DictationCommandRequest(arguments: arguments, input: readInput())
        request.ancestors = ancestors()
        let reply = try? DictationCommandSocket.send(request)
        try? FileHandle.standardOutput.write(contentsOf: Data((reply?.output ?? "").utf8))
        exit(0)
    }

    /// A script's agent has nobody to wait for, and would only be held up.
    static func isUnattended(_ environment: [String: String]) -> Bool {
        environment["CLAUDE_CODE_SESSION_ATTENDED"] == "0"
            || environment["CLAUDE_CODE_ENTRYPOINT"]?.hasPrefix("sdk") == true
    }

    private static func ask(_ arguments: [String], input: String?) -> DictationCommandReply {
        let request = DictationCommandRequest(
            arguments: arguments, directory: FileManager.default.currentDirectoryPath, input: input)
        do {
            if let reply = try DictationCommandSocket.send(request) { return reply }
            guard launch() else { return DictationCommandReply(error: turnedOff) }
            let deadline = Date.now.addingTimeInterval(launchPatience)
            while Date.now < deadline {
                Thread.sleep(forTimeInterval: 0.25)
                if let reply = try DictationCommandSocket.send(request) { return reply }
            }
            return DictationCommandReply(error: turnedOff)
        } catch {
            return DictationCommandReply(error: error.localizedDescription)
        }
    }

    private static let turnedOff =
        "The app isn't answering. Turn on dictation and its command-line tool in Settings."

    /// False when it already runs, and so chose not to listen.
    private static func launch() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
            return false
        }
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-g", Bundle.main.bundlePath]
        guard (try? open.run()) != nil else { return false }
        open.waitUntilExit()
        return open.terminationStatus == 0
    }

    /// The processes above this one, among which is the app the agent is running in.
    private static func ancestors() -> [Int32] {
        var found: [Int32] = []
        var process = getppid()
        while process > 1, found.count < 32 {
            found.append(process)
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
            guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { break }
            process = info.kp_eproc.e_ppid
        }
        return found
    }
}

/// The small script on the PATH that starts the app's executable as the tool.
struct DictationCommandInstall {
    private static let marker = "# Installed by the app's dictation settings."

    var folders = [
        URL(filePath: "/opt/homebrew/bin"), URL(filePath: "/usr/local/bin"),
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin")
    ]
    var executable = Bundle.main.executablePath ?? ""

    /// Where it is now, whichever folder it went to.
    var installed: URL? {
        folders.map(script).first(where: isOurs)
    }

    func install() throws -> URL {
        let files = FileManager.default
        if let installed {
            try write(to: installed)
            return installed
        }
        let free = folders.first {
            files.isWritableFile(atPath: $0.path) && !files.fileExists(atPath: script(in: $0).path)
        }
        guard let folder = free ?? folders.last else { throw CocoaError(.fileNoSuchFile) }
        let script = script(in: folder)
        guard !files.fileExists(atPath: script.path) else {
            throw DictationCommandError(String(localized: "\(script.path) already exists"))
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(to: script)
        return script
    }

    func remove() throws {
        if let installed { try FileManager.default.removeItem(at: installed) }
    }

    private func script(in folder: URL) -> URL {
        folder.appending(path: DictationCommandHelp.name, directoryHint: .notDirectory)
    }

    private func isOurs(_ script: URL) -> Bool {
        (try? String(contentsOf: script, encoding: .utf8))?.contains(Self.marker) == true
    }

    private func write(to script: URL) throws {
        let path = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let text = "#!/bin/sh\n\(Self.marker)\nexec \(path) \(ProcessRole.commandLine.argument) \"$@\"\n"
        try Data(text.utf8).write(to: script, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }
}
