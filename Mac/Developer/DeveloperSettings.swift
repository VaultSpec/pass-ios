import SwiftUI
import PassCore

/// Settings ▸ Developer: the SSH agent, git commit signing and the vsp command line, and agent access (MCP).
struct DeveloperPane: View {
    @Environment(PassStore.self) private var store
    @Environment(SSHAgentService.self) private var agent
    @Environment(LoginItem.self) private var loginItem
    @Environment(DeveloperSetup.self) private var setup
    @Environment(ControlService.self) private var control
    @State private var showingAssistant = false
    @State private var installMessage: String?
    @State private var installedLink = ControlService.installedLink

    var body: some View {
        @Bindable var agent = agent
        Form {
            Section {
                Toggle(isOn: $agent.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use the SSH agent")
                        Text("ssh, git and other tools use the SSH keys in your vault. Private keys never leave Pass.")
                            .font(.pass(.callout)).foregroundStyle(.secondary)
                    }
                }
                if agent.enabled {
                    LabeledContent("Status") {
                        if let error = agent.error {
                            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        } else if agent.isRunning {
                            Label("Running", systemImage: "circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
                        }
                    }
                    LabeledContent("Socket") {
                        Text(SSHAgentService.displayPath).font(.passMono(.body)).textSelection(.enabled)
                    }
                    ApprovalPicker(label: "Ask for approval", choice: agent.settings.approval) { new in
                        Task { await agent.change("change how often SSH keys ask", stricter: new == .everyTime) { if let new { $0.approval = new } } }
                    }
                    .disabled(store.phase != .unlocked)
                    Toggle(isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.set($0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Open at login")
                            Text("Keeps the agent available after a restart. Pass opens in the background.")
                                .font(.pass(.callout)).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("SSH Agent")
            } footer: {
                Text("Approvals use Touch ID, or your Mac password. If Pass is locked when a key is needed, it asks for Touch ID to unlock, or comes forward so you can.")
                    .font(.pass(.callout)).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("ssh") {
                    status(setup.usesPass, on: "Uses Pass", off: setup.otherAgentName.map { "Uses \($0)" } ?? "Not set up")
                }
                LabeledContent("Git commit signing") {
                    status(setup.git.enabled, on: setup.git.signsTags ? "Commits and tags" : "Commits",
                           off: setup.git.otherSetup.map { _ in "Another setup" } ?? "Off")
                }
                LabeledContent("Open at login") { status(loginItem.isEnabled, on: "On", off: "Off") }
                HStack {
                    Spacer()
                    Button("Set Up SSH and Git Signing…") { showingAssistant = true }
                }
            } header: {
                Text("Setup")
            } footer: {
                Text("For one terminal session instead: export SSH_AUTH_SOCK=\(SSHAgentService.displayPath)")
                    .font(.passMono(.callout)).foregroundStyle(.secondary).textSelection(.enabled)
            }

            if agent.enabled {
                SSHKeySections()
            }

            commandLineSection

            AgentAccessSections()
        }
        .formStyle(.grouped)
        .onAppear { setup.refresh() }
        .sheet(isPresented: $showingAssistant, onDismiss: { setup.refresh() }) {
            SSHSetupAssistant()
                .environment(store).environment(agent).environment(loginItem).environment(setup)
        }
        .onChange(of: agent.enabled) {
            // The first time the agent is turned on, walk through the rest.
            if agent.enabled, !Shared.defaults.bool(forKey: SSHAgentService.setupShownKey) { showingAssistant = true }
        }
    }

    @AppStorage(ExtraAgents.key, store: Shared.defaults) private var extraAgents = ""

    @ViewBuilder private var commandLineSection: some View {
        @Bindable var control = control
        Section {
            Toggle(isOn: $control.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow the vsp command line")
                    Text("Run commands with secrets from Pass: vsp run --env-file .env.vsp -- npm start")
                        .font(.pass(.callout)).foregroundStyle(.secondary)
                }
            }
            if control.enabled {
                LabeledContent("Status") {
                    if let error = control.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    } else if control.isRunning {
                        Label("Running", systemImage: "circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
                    }
                }
                LabeledContent("vsp") {
                    if let installedLink {
                        Text(installedLink).font(.passMono(.body)).textSelection(.enabled)
                    } else {
                        Button("Install vsp") {
                            switch ControlService.install() {
                            case .installed(let link), .alreadyThere(let link):
                                installedLink = link
                                installMessage = nil
                            case .failed(let message):
                                installMessage = message
                            }
                        }
                    }
                }
                if let installMessage {
                    Text(installMessage).font(.pass(.callout)).foregroundStyle(.orange).textSelection(.enabled)
                }
                TextField(text: $extraAgents, prompt: Text("e.g. my-agent, devin")) {
                    Text("Also coding agents")
                    Text("Program names that ask for every command, like the built-in ones.")
                }
                .onSubmit { ExtraAgents.apply() }
                .onChange(of: extraAgents) { ExtraAgents.apply() }
                let sessions = control.activeSessions
                if !sessions.isEmpty {
                    ForEach(sessions, id: \.session) { entry in
                        LabeledContent(entry.session.terminalName ?? "Outside a terminal") {
                            Text("Approved until \(entry.until.formatted(date: .omitted, time: .shortened))")
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("End All Approvals") { control.endAllSessions() }
                    }
                }
                ForEach(control.events.prefix(8)) { event in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: event.allowed ? "checkmark.circle" : "xmark.circle")
                            .foregroundStyle(event.allowed ? .green : .red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.command).font(.passMono(.body)).lineLimit(1).truncationMode(.middle)
                            Text("\(event.terminal) · \(event.date.formatted(date: .omitted, time: .shortened))")
                                .font(.pass(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("Command Line")
        } footer: {
            Text("Each terminal window is approved with Touch ID for 10 minutes. Coding agents ask for every command, even in a window you approved: Claude Code, Codex, Gemini and other known ones, anything an editor's extensions run (VS Code, Cursor, Windsurf), and the names above. Locking Pass ends every approval. Only the vsp that comes with Pass can connect. Run vsp help to see the commands.")
                .font(.pass(.callout)).foregroundStyle(.secondary)
        }
    }

    private func status(_ on: Bool, on onText: String, off offText: String) -> some View {
        Label(on ? onText : offText, systemImage: on ? "checkmark.circle.fill" : "circle.dashed")
            .foregroundStyle(on ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
    }

}

/// Program names you add in Settings ▸ Developer to treat as coding agents, on top of the built-in ones.
enum ExtraAgents {
    static let key = "developer.extraAgents"

    static func names(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init))
    }

    /// Called at launch and whenever the list changes.
    static func apply() {
        ControlPeer.extraAgentNames = names(Shared.defaults.string(forKey: key) ?? "")
    }
}
