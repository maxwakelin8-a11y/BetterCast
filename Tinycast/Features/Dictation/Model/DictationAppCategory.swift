import Foundation

/// Kinds of app a mode can switch on for, so nobody has to list every messenger they own.
enum DictationAppCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case mail, messaging, assistants, writing, coding, terminal, browsers, social, design

    var id: Self { self }

    var title: String {
        switch self {
        case .mail: String(localized: "Mail")
        case .messaging: String(localized: "Messaging")
        case .assistants: String(localized: "AI chat")
        case .writing: String(localized: "Text editing")
        case .coding: String(localized: "Coding")
        case .terminal: String(localized: "Terminal")
        case .browsers: String(localized: "Browsers")
        case .social: String(localized: "Social media")
        case .design: String(localized: "Design")
        }
    }

    func matches(bundleID: String?, host: String?) -> Bool {
        if let host, sites.contains(where: { DictationSite.matches($0, host: host) }) { return true }
        guard let bundleID = bundleID?.lowercased() else { return false }
        return applications.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }

    private var applications: [String] {
        switch self {
        case .mail:
            [
                "com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail-mac",
                "com.superhuman.electron", "com.mimestream.mimestream", "org.mozilla.thunderbird",
                "it.bloop.airmail2", "com.canarymail.mac", "notion.mail.id"
            ]
        case .messaging:
            [
                "com.apple.mobilesms", "com.tinyspeck.slackmacgap", "com.hnc.discord",
                "net.whatsapp.whatsapp", "ru.keepcoder.telegram", "org.telegram.desktop",
                "org.whispersystems.signal-desktop", "com.microsoft.teams2", "com.facebook.archon",
                "com.automattic.beeper.desktop"
            ]
        case .assistants:
            [
                "com.openai.chat", "com.anthropic.claudefordesktop", "ai.perplexity.mac",
                "com.google.gemini", "com.microsoft.copilot-mac", "com.electron.ollama",
                "ai.elementlabs.lmstudio"
            ]
        case .writing:
            [
                "com.apple.textedit", "com.apple.notes", "com.apple.iwork.pages", "com.microsoft.word",
                "notion.id", "md.obsidian", "net.shinyfrog.bear", "com.ulyssesapp.mac", "com.luki.papers",
                "com.lukilabs.lukiapp", "pro.writer.mac"
            ]
        case .coding:
            [
                "com.apple.dt.xcode", "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92",
                "dev.zed.zed", "com.sublimetext.4", "com.jetbrains", "com.exafunction.windsurf",
                "com.google.antigravity", "com.panic.nova"
            ]
        case .terminal:
            [
                "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
                "dev.warp.warp-stable",
                "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm"
            ]
        case .browsers:
            [
                "com.apple.safari", "com.google.chrome", "org.mozilla.firefox", "company.thebrowser.browser",
                "company.thebrowser.dia", "com.brave.browser", "com.microsoft.edgemac", "com.vivaldi.vivaldi",
                "com.operasoftware.opera", "app.zen-browser.zen", "com.kagi.kagimacos",
                "org.chromium.chromium"
            ]
        case .social: ["com.atebits.tweetie2", "com.burbn.instagram", "maccatalyst.com.burbn.threads"]
        case .design:
            [
                "com.figma.desktop", "com.bohemiancoding.sketch3", "com.canva.canvadesktop",
                "com.framer.desktop"
            ]
        }
    }

    private var sites: [String] {
        switch self {
        case .mail:
            [
                "mail.google.com", "outlook.live.com", "outlook.office.com", "mail.superhuman.com",
                "app.fastmail.com", "mail.proton.me", "icloud.com/mail", "mail.notion.so"
            ]
        case .messaging:
            [
                "app.slack.com", "discord.com", "web.whatsapp.com", "web.telegram.org", "messenger.com",
                "teams.microsoft.com", "messages.google.com"
            ]
        case .assistants:
            [
                "chatgpt.com", "claude.ai", "gemini.google.com", "perplexity.ai", "copilot.microsoft.com",
                "grok.com", "t3.chat"
            ]
        case .writing: ["docs.google.com", "notion.so", "coda.io"]
        case .coding: ["github.com", "gitlab.com", "linear.app", "replit.com"]
        case .social:
            [
                "x.com", "twitter.com", "facebook.com", "instagram.com", "threads.net", "threads.com",
                "linkedin.com", "reddit.com", "bsky.app", "mastodon.social"
            ]
        case .design: ["figma.com", "canva.com", "framer.com"]
        case .terminal, .browsers: []
        }
    }
}

enum DictationSite {
    /// `pattern` is a domain with an optional path; subdomains count as the same site.
    static func matches(_ pattern: String, host address: String) -> Bool {
        let wanted = parts(pattern)
        let actual = parts(address)
        guard !wanted.host.isEmpty else { return false }
        let sameHost = actual.host == wanted.host || actual.host.hasSuffix("." + wanted.host)
        return sameHost && (wanted.path.isEmpty || actual.path.hasPrefix(wanted.path))
    }

    static func normalized(_ value: String) -> String {
        let parts = parts(value)
        return parts.host + parts.path
    }

    /// One site per line or comma, as typed into a text field.
    static func list(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.split { $0.isNewline || $0 == "," }.map { normalized(String($0)) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func parts(_ value: String) -> (host: String, path: String) {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        text = String(text.prefix { $0 != "?" && $0 != "#" })
        while text.hasSuffix("/") { text.removeLast() }
        let slash = text.firstIndex(of: "/") ?? text.endIndex
        return (String(text[..<slash]), String(text[slash...]))
    }
}
