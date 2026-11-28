import SwiftUI
import PassCore

/// Settings ▸ Developer: the SSH agent and git commit signing now; the vsp CLI and agent access (MCP) next.
struct DeveloperPane: View {
    @Environment(PassStore.self) private var store
    @Environment(SSHAgentService.self) private var agent
    @Environment(LoginItem.self) private var loginItem
    @State private var configured = SSHAgentService.configured
    @State private var configError: String?
    @State private var signingKeyID: String?
    @State private var copied: String?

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

            if agent.enabled {
                Section("Set Up SSH") {
                    if configured {
                        Label("~/.ssh/config uses the VaultSpec agent.", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Text("Add this to the top of ~/.ssh/config so every ssh connection uses the agent:")
                            .foregroundStyle(.secondary)
                        snippet(SSHAgentService.configBlock, id: "config")
                        HStack {
                            Button("Add to ~/.ssh/config") {
                                do { try SSHAgentService.addToSSHConfig(); configured = true; configError = nil }
                                catch { configError = error.localizedDescription }
                            }
                            Text("A copy of the current file is kept as config.before-vaultspec.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let configError { Text(configError).foregroundStyle(.red).font(.callout) }
                    }
                    Text("Or for one terminal session:").foregroundStyle(.secondary)
                    snippet("export SSH_AUTH_SOCK=\(SSHAgentService.displayPath)", id: "env")
                }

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

                gitSigning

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
        .onAppear { configured = SSHAgentService.configured }
    }

    /// Git commit signing with one of the vault's SSH keys, through the agent.
    @ViewBuilder
    private var gitSigning: some View {
        let usable = agent.keyStatuses.filter { $0.problem == nil }
        if !usable.isEmpty {
            Section("Sign Git Commits") {
                Picker("Key", selection: Binding(get: { signingKeyID ?? usable.first?.id }, set: { signingKeyID = $0 })) {
                    ForEach(usable) { Text($0.title).tag(Optional($0.id)) }
                }
                if let id = signingKeyID ?? usable.first?.id,
                   let item = store.items.first(where: { $0.id == id }) {
                    let publicKey = item.payload.text("public_key").trimmingCharacters(in: .whitespacesAndNewlines)
                    snippet("""
                    git config --global gpg.format ssh
                    git config --global user.signingkey "key::\(publicKey)"
                    git config --global commit.gpgsign true
                    """, id: "git")
                    Text("Run these in Terminal. Each commit then asks for approval, and GitHub shows it as Verified once the same key is added as a signing key there.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func snippet(_ text: String, id: String) -> some View {
        HStack(alignment: .top) {
            Text(text)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied == id ? "Copied" : "Copy") {
                Clipboard.copy(text, secret: false)
                copied = id
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }
}
