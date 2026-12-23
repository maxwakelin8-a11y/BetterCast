import Foundation

/// Adds the app's hooks to a coding agent's own settings, and takes them out again.
struct DictationAgentFiles {
    var home = FileManager.default.homeDirectoryForCurrentUser
    var executable = Bundle.main.executablePath ?? ""

    /// Whether the agent has ever run on this Mac.
    func isPresent(_ agent: DictationAgent) -> Bool {
        FileManager.default.fileExists(atPath: home.appending(path: agent.folder).path)
    }

    func isInstalled(_ agent: DictationAgent) -> Bool {
        guard let configuration = try? read(agent) else { return false }
        return agent.isInstalled(in: configuration)
    }

    func install(_ agent: DictationAgent) throws {
        try write(try agent.installing(executable: executable, in: read(agent)), for: agent)
    }

    func remove(_ agent: DictationAgent) throws {
        guard FileManager.default.fileExists(atPath: url(agent).path) else { return }
        try write(try agent.removing(from: read(agent)), for: agent)
    }

    /// Follows a link, so a dotfiles folder keeps the real file.
    private func url(_ agent: DictationAgent) -> URL {
        home.appending(path: agent.configuration, directoryHint: .notDirectory).resolvingSymlinksInPath()
    }

    private func read(_ agent: DictationAgent) throws -> [String: Any] {
        let url = url(agent)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        guard !String(decoding: data, as: UTF8.self).isBlank else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DictationCommandError(
                String(localized: "\(url.path) couldn't be read, so it was left alone"))
        }
        return object
    }

    private func write(_ configuration: [String: Any], for agent: DictationAgent) throws {
        let url = url(agent)
        let files = FileManager.default
        let permissions = try? files.attributesOfItem(atPath: url.path)[.posixPermissions]
        let data = try JSONSerialization.data(
            withJSONObject: configuration, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (data + Data([0x0A])).write(to: url, options: .atomic)
        if let permissions {
            try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }
}
