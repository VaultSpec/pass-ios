import SwiftUI
import PassCore

/// How long an approval lasts. `inherit` adds "as for other keys".
struct ApprovalPicker: View {
    let label: String
    let choice: SSHApproval?
    var inherit = false
    let set: (SSHApproval?) -> Void

    static func text(_ approval: SSHApproval) -> String {
        switch approval {
        case .everyTime: "Every time a key is used"
        case .minutes(let n): "Once per app, then again after \(duration(n))"
        case .untilAppQuits: "Once per app, until it quits or Pass locks"
        case .untilLocked: "Once per app, until Pass locks"
        }
    }

    static func duration(_ minutes: Int) -> String {
        minutes % 60 == 0 ? (minutes == 60 ? "1 hour" : "\(minutes / 60) hours") : "\(minutes) minutes"
    }

    /// Until Pass locks and until the app quits are the same while the app runs, so only one is offered.
    /// The prompt offers the same choices, starting from this one.
    static let choices: [SSHApproval] = [.everyTime, .minutes(5), .minutes(15), .minutes(30), .minutes(60), .untilAppQuits]

    var body: some View {
        Picker(label, selection: Binding(get: { choice == .untilLocked ? .untilAppQuits : choice }, set: { set($0) })) {
            if inherit { Text("As for other keys").tag(SSHApproval?.none) }
            ForEach(Self.choices, id: \.self) { Text(Self.text($0)).tag(SSHApproval?.some($0)) }
        }
    }
}

/// Settings ▸ Developer: which keys the SSH agent offers, and what they were used for.
struct SSHKeySections: View {
    @Environment(PassStore.self) private var store
    @Environment(SSHAgentService.self) private var agent
    @State private var showingLog = false
    @State private var expanded: Set<String> = []
    @State private var hostSetup: SSHAgentService.KeyStatus?

    var body: some View {
        Section {
            let keys = agent.keyStatuses
            if store.phase != .unlocked {
                Text("Unlock Pass to see your keys.").foregroundStyle(.secondary)
            } else if keys.isEmpty {
                Text("No SSH keys yet. Add an SSH Key item, or import one, and it's offered automatically.")
                    .foregroundStyle(.secondary)
            }
            if let error = agent.storageError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            ForEach(keys) { row($0) }
        } header: {
            Text("Keys")
        }
        .sheet(item: $hostSetup) { SSHHostSheet(key: $0) }

        if store.phase == .unlocked, store.vaults.count > 1 {
            Section {
                ForEach(store.vaults) { vault in
                    Toggle(vault.name, isOn: Binding(get: { !agent.settings.hiddenVaults.contains(vault.id) }, set: { on in
                        Task {
                            await agent.change("offer SSH keys from “\(AgentPlan.clean(vault.name, 60))”", stricter: !on) {
                                if on { $0.hiddenVaults.remove(vault.id) } else { $0.hiddenVaults.insert(vault.id) }
                            }
                        }
                    }))
                }
            } header: {
                Text("Vaults with keys for ssh")
            }
        }

        if store.phase == .unlocked, !agent.events.isEmpty {
            Section("SSH Activity") {
                ForEach(agent.events.prefix(showingLog ? SSHAgentService.maxEvents : 8)) { event in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: event.allowed ? "checkmark.circle" : "xmark.circle")
                            .foregroundStyle(event.allowed ? .green : .red)
                            .accessibilityLabel(event.allowed ? "Allowed" : "Denied")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(event.client) · \(event.keyName)")
                            Text("\(event.purpose) · \(event.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.pass(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    if agent.events.count > 8 {
                        Button(showingLog ? "Show Less" : "Show All \(agent.events.count)") { showingLog.toggle() }
                    }
                    Spacer()
                    Button("Clear") { agent.clearLog() }
                }
            }
        }
    }

    @ViewBuilder private func row(_ key: SSHAgentService.KeyStatus) -> some View {
        let rule = agent.settings.keys[key.id] ?? .init()
        let open = expanded.contains(key.id)
        Button {
            if open { expanded.remove(key.id) } else { expanded.insert(key.id) }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).font(.caption).foregroundStyle(.secondary)
                Image(systemName: key.problem == nil ? "key.fill" : "exclamationmark.triangle")
                    .foregroundStyle(key.problem == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                VStack(alignment: .leading, spacing: 2) {
                    Text(key.title)
                    Text(key.problem ?? "\(key.type) · \(key.fingerprint)")
                        .font(.pass(.caption)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if !agent.settings.offers(item: key.id, vault: key.vaultID) { Text("Off").foregroundStyle(.secondary) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(open ? "Hides its options" : "Shows its options")
        if open {
            Toggle("Use with the SSH agent", isOn: Binding(get: { !rule.off }, set: { on in
                Task {
                    await agent.change("let ssh use “\(AgentPlan.clean(key.title, 60))”", stricter: !on) { $0.keys[key.id, default: .init()].off = !on }
                }
            }))
            ApprovalPicker(label: "Ask for approval", choice: rule.approval, inherit: true) { new in
                Task {
                    await agent.change("change how often “\(AgentPlan.clean(key.title, 60))” asks", stricter: new == .everyTime) {
                        $0.keys[key.id, default: .init()].approval = new
                    }
                }
            }
            HStack {
                Button("Copy Public Key") { Clipboard.copy(key.publicKey, secret: false) }
                Button("Use for a Host…") { hostSetup = key }
                Button("Add to GitHub") {
                    Clipboard.copy(key.publicKey, secret: false)
                    NSWorkspace.shared.open(URL(string: "https://github.com/settings/ssh/new")!)
                }
                .help("Copies the public key and opens GitHub's New SSH key page")
            }
            .disabled(key.problem != nil)
        }
    }
}

/// Saves the public key and shows the lines that make ssh offer only this key to a host.
private struct SSHHostSheet: View {
    let key: SSHAgentService.KeyStatus
    @Environment(\.dismiss) private var dismiss
    @State private var host = "github.com"
    @State private var message: String?

    var body: some View {
        let file = SSHPublicKeyFile.name(title: key.title, publicKey: key.publicKey)
        let snippet = SSHPublicKeyFile.snippet(host: host, file: file, socket: SSHAgentService.displayPath)
        VStack(alignment: .leading, spacing: 14) {
            Text("Use “\(key.title)” for a host").font(.pass(.headline, weight: .semibold))
            TextField("Host", text: $host)
            Text(snippet ?? "Enter a host name.")
                .font(.passMono(.callout)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            Text("Saves the public key to ~/.ssh/vaultspec and copies these lines. Paste them above “Host *” in ~/.ssh/config.")
                .font(.pass(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let message { Text(message).font(.pass(.callout)) }
            HStack {
                Spacer()
                Button("Done", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save and Copy") {
                    do {
                        _ = try SSHPublicKeyFile.save(title: key.title, publicKey: key.publicKey, in: URL.homeDirectory.appending(path: ".ssh/vaultspec"))
                        Clipboard.copy(snippet ?? "", secret: false)
                        message = "Saved, and the lines are copied."
                    } catch { message = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(snippet == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
