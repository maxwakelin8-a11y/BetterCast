import SwiftUI

struct DictationIntegrationsSection: View {
    @Environment(DictationLibraryStore.self) private var store
    @State private var tool: URL?
    @State private var present: [DictationAgent] = []
    @State private var failure: String?

    private let command = DictationCommandInstall()
    private let files = DictationAgentFiles()

    var body: some View {
        Section {
            Toggle(isOn: commandLine) {
                SettingsRowTitle(.dictationIntegrations, "Command-line tool")
                Text(
                    """
                    Installs the \(DictationCommandHelp.name) command. Any program you run can then record, \
                    read your history and change these settings.
                    """)
                if store.library.options.allowsCommandLine, let tool {
                    Text(verbatim: tool.path)
                        .textSelection(.enabled)
                }
            }
            ForEach(DictationAgent.allCases) { agent in
                Toggle(isOn: hooks(agent)) {
                    Text(verbatim: agent.title)
                    if agent == .codex, isOn(agent) {
                        Text("Type /hooks in Codex once to approve them.")
                    } else if !present.contains(agent) {
                        Text("Not found on this Mac")
                    }
                }
                .disabled(!present.contains(agent) && !isOn(agent))
            }
        } header: {
            SettingsSectionHeader(.dictationIntegrations)
        } footer: {
            Text(
                """
                When a coding agent finishes or needs a decision, a pop-up lets you answer by voice. \
                It stays away while you're looking at the agent.
                """)
        }
        .task { refresh() }
        .alert(
            "Couldn't change this",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
            presenting: failure
        ) { _ in
            Button("OK") {}
        } message: {
            Text(verbatim: $0)
        }
    }

    private func refresh() {
        tool = command.installed
        present = DictationAgent.allCases.filter(files.isPresent)
    }

    private func isOn(_ agent: DictationAgent) -> Bool {
        store.library.options.agents.contains(agent)
    }

    private var commandLine: Binding<Bool> {
        Binding(
            get: { store.library.options.allowsCommandLine },
            set: { allows in
                attempt {
                    if allows { _ = try command.install() } else { try command.remove() }
                    store.update { $0.options.allowsCommandLine = allows }
                }
            })
    }

    private func hooks(_ agent: DictationAgent) -> Binding<Bool> {
        Binding(
            get: { isOn(agent) },
            set: { installs in
                attempt {
                    if installs { try files.install(agent) } else { try files.remove(agent) }
                    store.update {
                        $0.options.agents.removeAll { $0 == agent }
                        if installs { $0.options.agents.append(agent) }
                    }
                }
            })
    }

    private func attempt(_ change: () throws -> Void) {
        do { try change() } catch { failure = error.localizedDescription }
        refresh()
    }
}
