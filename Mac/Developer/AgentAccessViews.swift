import SwiftUI
import PassCore

/// Settings ▸ Developer ▸ Agent Access: what agents may see, connecting them, and what they've done.
struct AgentAccessSections: View {
    @Environment(PassStore.self) private var store
    @Environment(ControlService.self) private var control
    @State private var editing: AgentGrant?
    @State private var connecting: AgentClientSetup.App?
    @State private var showingLog = false
    @State private var statuses: [AgentClientSetup.App: AgentClientSetup.Status] = [:]

    private var agents: AgentAccess { control.agents }

    var body: some View {
        Section {
            if let error = agents.storageError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if store.phase != .unlocked {
                Text("Unlock Pass to see and change what agents can use.").foregroundStyle(.secondary)
            } else {
                if agents.state.grants.isEmpty {
                    Text("Agents can't see anything in your vault.").foregroundStyle(.secondary)
                }
                ForEach(agents.state.grants) { grant in row(grant) }
                HStack {
                    if !agents.state.grants.isEmpty { Button("End Approvals") { agents.endApprovals() } }
                    Spacer()
                    Button("Share with Agents…") { newGrant() }.disabled(store.vaults.isEmpty)
                }
            }
        } header: {
            Text("Agent Access")
        } footer: {
            Text("Claude Code, Cursor and other coding agents can use only what you share here. Values an agent reads are sent to that agent's model provider, so keep production secrets in vaults you don't share. Locking Pass ends every approval.")
                .font(.pass(.callout)).foregroundStyle(.secondary)
        }
        .sheet(item: $editing) { AgentGrantEditor(grant: $0).environment(store).environment(control) }

        Section("Connect an Agent") {
            ForEach(AgentClientSetup.App.allCases) { app in
                LabeledContent(app.rawValue) {
                    switch statuses[app] ?? .notInstalled {
                    case .connected: Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .notInstalled: Text("Not found").foregroundStyle(.secondary)
                    case .notConnected, .other, .unreadable: Button("Connect…") { connecting = app }
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .sheet(item: $connecting, onDismiss: refresh) { AgentConnectSheet(app: $0) }

        if store.phase == .unlocked, !agents.events.isEmpty {
            Section("Agent Activity") {
                ForEach(agents.events.prefix(6)) { AgentEventRow(event: $0) }
                HStack {
                    Spacer()
                    Button("Show All…") { showingLog = true }
                }
            }
            .sheet(isPresented: $showingLog) { AgentLogSheet(agents: agents) }
        }
    }

    private func row(_ grant: AgentGrant) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: grant.itemID == nil ? "folder" : "doc.text").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(AgentText.name(grant, store))
                Text("\(grant.write ? "Read and change" : "Read") · \(AgentText.clients(grant, agents.state)) · \(AgentText.approval(agents.state.approval(grant)))")
                    .font(.pass(.caption)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Edit…") { editing = grant }
            Button("Remove", role: .destructive) { Task { await agents.remove(grant) } }
        }
    }

    private func newGrant() {
        guard let vault = store.vaults.first else { return }
        editing = AgentGrant(vaultID: vault.id)
    }

    private func refresh() {
        for app in AgentClientSetup.App.allCases {
            statuses[app] = AgentClientSetup.status(app, home: .homeDirectory, vsp: ControlService.bundledCLI.path)
        }
    }
}

enum AgentText {
    static func name(_ grant: AgentGrant, _ store: PassStore) -> String {
        let vault = store.vaults.first { $0.id == grant.vaultID }?.name ?? "A vault you no longer have"
        guard let id = grant.itemID else { return "All of \(vault)" }
        let item = store.items.first { $0.id == id }?.payload.displayTitle ?? "A deleted item"
        return "\(item) in \(vault)"
    }

    static func clients(_ grant: AgentGrant, _ state: AgentState) -> String {
        guard let keys = grant.clients else { return "any agent" }
        return keys.map { key in state.clients.first { $0.key == key }?.name ?? key }.sorted().joined(separator: ", ")
    }

    static func approval(_ approval: AgentApproval) -> String {
        switch approval {
        case .each: "asks every time"
        case .session: "asks once per session"
        case .hours(let n): "asks every \(n == 1 ? "hour" : "\(n) hours")"
        case .whileUnlocked: "doesn't ask while unlocked"
        }
    }
}

/// Sharing a vault or an item with agents, or changing how.
struct AgentGrantEditor: View {
    @Environment(PassStore.self) private var store
    @Environment(ControlService.self) private var control
    @Environment(\.dismiss) private var dismiss
    @State var grant: AgentGrant
    @State private var working = false

    private var agents: AgentAccess { control.agents }
    private var vault: VaultInfo? { store.vaults.first { $0.id == grant.vaultID } }
    private var items: [Item] { store.items.filter { $0.vaultID == grant.vaultID } }
    private var isDevelopment: Bool { agents.state.developmentVaults.contains(grant.vaultID) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Vault", selection: $grant.vaultID) {
                        ForEach(store.vaults) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: grant.vaultID) { old, new in
                        if old != new, !items.contains(where: { $0.id == grant.itemID }) { grant.itemID = nil }
                        if !isDevelopment, grant.approval == .whileUnlocked { grant.approval = .session }
                    }
                    Picker("Share", selection: $grant.itemID) {
                        Text("Everything in this vault").tag(String?.none)
                        ForEach(items) { Text($0.payload.displayTitle).tag(Optional($0.id)) }
                    }
                    Picker("Agents can", selection: $grant.write) {
                        Text("Read").tag(false)
                        Text("Read and change").tag(true)
                    }
                } footer: {
                    Text(grant.itemID == nil
                         ? "Includes items you add to this vault later. SSH private keys and one-time code setups are never given to agents."
                         : "A rule for one item replaces its vault's rule for that item. Deleting keys, one-time codes and running commands always ask.")
                        .font(.pass(.callout)).foregroundStyle(.secondary)
                }
                Section {
                    Picker("Ask for approval", selection: $grant.approval) {
                        Text("Every time").tag(AgentApproval.each)
                        Text("Once per agent session").tag(AgentApproval.session)
                        Text("Every hour").tag(AgentApproval.hours(1))
                        Text("Every 8 hours").tag(AgentApproval.hours(8))
                        if isDevelopment { Text("Never while unlocked").tag(AgentApproval.whileUnlocked) }
                    }
                    Toggle(isOn: Binding(get: { isDevelopment }, set: { on in
                        let vault = vault
                        Task {
                            guard let vault else { return }
                            await agents.setDevelopment(vault.id, on, name: vault.name)
                            if !on, grant.approval == .whileUnlocked { grant.approval = .session }
                        }
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("This is a development vault")
                            Text("Allows “Never while unlocked”. Only for values that don't matter if they leak.")
                                .font(.pass(.callout)).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Toggle("Any agent", isOn: Binding(get: { grant.clients == nil }, set: { grant.clients = $0 ? nil : [] }))
                    if grant.clients != nil {
                        if agents.state.clients.isEmpty {
                            Text("No agent has connected yet. Connect one and start it, then choose it here.").foregroundStyle(.secondary)
                        }
                        ForEach(agents.state.clients) { client in
                            Toggle(isOn: Binding(get: { grant.clients?.contains(client.key) == true }, set: { on in
                                if on { grant.clients?.insert(client.key) } else { grant.clients?.remove(client.key) }
                            })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(client.name)
                                    Text(client.verified ? client.detail : "Not a verified app: \(client.detail)")
                                        .font(.pass(.caption)).foregroundStyle(client.verified ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                                        .lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Which Agents")
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    working = true
                    Task {
                        let saved = await agents.saveGrant(grant, name: AgentText.name(grant, store))
                        working = false
                        if saved { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(working || vault == nil || grant.clients?.isEmpty == true)
            }
            .padding()
        }
        .frame(width: 520, height: 560)
    }
}

/// Shows the exact change to an agent's configuration, and writes it only when you say so.
private struct AgentConnectSheet: View {
    @Environment(\.dismiss) private var dismiss
    let app: AgentClientSetup.App
    @State private var error: String?
    @State private var done = false

    private var vsp: String { ControlService.bundledCLI.path }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect \(app.rawValue)").font(.pass(.headline, weight: .semibold))
            switch Result(catching: { () throws(AgentClientSetup.Failure) in try AgentClientSetup.plan(app, home: .homeDirectory, vsp: vsp) }) {
            case _ where done:
                Label("Connected. Restart \(app.rawValue) to use it.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .success(let change):
                Text("Pass will add this to \((change.file.path as NSString).abbreviatingWithTildeInPath), and change nothing else:")
                code(change.added)
                buttons {
                    Button("Add") {
                        do { try AgentClientSetup.apply(change); done = true } catch { self.error = error.localizedDescription }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            case .failure(let failure):
                Text(failure.message)
                code(AgentClientSetup.snippet(app, vsp: vsp))
                buttons { EmptyView() }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            if done { buttons { EmptyView() } }
        }
        .padding(20)
        .frame(width: 540)
    }

    private func code(_ text: String) -> some View {
        Text(text).font(.passMono(.callout)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10).background(.quaternary, in: .rect(cornerRadius: 8))
    }

    private func buttons(@ViewBuilder _ extra: () -> some View) -> some View {
        HStack {
            Spacer()
            Button(done ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            extra()
        }
    }
}

private struct AgentEventRow: View {
    let event: AgentEvent
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: event.allowed ? "checkmark.circle" : "xmark.circle").foregroundStyle(event.allowed ? .green : .red)
                .accessibilityLabel(event.allowed ? "Allowed" : "Refused")
            VStack(alignment: .leading, spacing: 2) {
                Text("\(event.client): \(event.action) \(event.item)").lineLimit(1).truncationMode(.middle)
                Text("\(event.fields.isEmpty ? "" : event.fields.joined(separator: ", ") + " · ")\(event.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.pass(.caption)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

private struct AgentLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    let agents: AgentAccess
    var body: some View {
        VStack(spacing: 0) {
            List(agents.events) { AgentEventRow(event: $0) }
            HStack {
                Button("Clear", role: .destructive) { agents.clearLog() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 560, height: 480)
    }
}
