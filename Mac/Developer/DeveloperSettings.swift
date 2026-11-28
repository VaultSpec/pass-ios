import SwiftUI
import PassCore

/// Settings ▸ Developer: the SSH agent and git commit signing now; the vsp CLI and agent access (MCP) next.
struct DeveloperPane: View {
    @Environment(PassStore.self) private var store
    @Environment(SSHAgentService.self) private var agent
    @Environment(LoginItem.self) private var loginItem
    @Environment(DeveloperSetup.self) private var setup
    @State private var showingAssistant = false

    var body: some View {
        @Bindable var agent = agent
        Form {
            Section {
                Toggle(isOn: $agent.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use the SSH agent")
                        Text("ssh, git and other tools use the SSH keys in your vault. Private keys never leave Pass.")
                            .font(.callout).foregroundStyle(.secondary)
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
                        Text(SSHAgentService.displayPath).font(.body.monospaced()).textSelection(.enabled)
                    }
                    Picker("Ask for approval", selection: $agent.approval) {
                        ForEach(SSHAgentService.Approval.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle(isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.set($0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Open at login")
                            Text("Keeps the agent available after a restart. Pass opens in the background.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("SSH Agent")
            } footer: {
                Text("Approvals use Touch ID, or your Mac password. If Pass is locked when a key is needed, it asks for Touch ID to unlock, or comes forward so you can.")
                    .font(.callout).foregroundStyle(.secondary)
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
                    .font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }

            if agent.enabled {
                Section("Keys") {
                    let keys = agent.keyStatuses
                    if store.phase != .unlocked {
                        Text("Unlock Pass to see your keys.").foregroundStyle(.secondary)
                    } else if keys.isEmpty {
                        Text("No SSH keys yet. Add an SSH Key item, or import one, and it's offered automatically.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(keys) { key in
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: key.problem == nil ? "key.fill" : "exclamationmark.triangle")
                                .foregroundStyle(key.problem == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(key.title)
                                Text(key.problem ?? "\(key.type) · \(key.fingerprint)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                }

                if !agent.events.isEmpty {
                    Section("Recent Activity") {
                        ForEach(agent.events.prefix(12)) { event in
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: event.allowed ? "checkmark.circle" : "xmark.circle")
                                    .foregroundStyle(event.allowed ? .green : .red)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(event.client) · \(event.keyName)")
                                    Text("\(event.purpose) · \(event.date.formatted(date: .omitted, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                LabeledContent("Command-line tool (vsp)") { Text("In development").foregroundStyle(.secondary) }
                LabeledContent("Agent access for Claude Code, Cursor and others") {
                    Text("In development").foregroundStyle(.secondary)
                }
            } header: {
                Text("Coming Next")
            } footer: {
                Text("Run commands with secrets from Pass, and let coding agents read and generate a project's environment values once you've given them access.")
                    .font(.callout).foregroundStyle(.secondary)
            }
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

    private func status(_ on: Bool, on onText: String, off offText: String) -> some View {
        Label(on ? onText : offText, systemImage: on ? "checkmark.circle.fill" : "circle.dashed")
            .foregroundStyle(on ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
    }

}
