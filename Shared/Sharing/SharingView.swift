import SwiftUI
import PassCore

fileprivate enum SharingStep: Hashable { case add, team, confirm(Person, role: String) }

/// A vault's sharing screen, on iPhone and Mac (business plan B1): members, roles, invitations, fingerprints,
/// leaving. The crypto and calls are in PassCore's PassStore+Sharing.swift.
struct SharingView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    private let opened: VaultInfo
    /// Its key can change while this is open, so always the current one.
    private var vault: VaultInfo { store.vaults.first { $0.id == opened.id } ?? opened }

    init(vault: VaultInfo) { opened = vault }

    @State private var data: VaultMembers?
    @State private var mine: (by: Person?, status: GrantStatus)?
    @State private var path: [SharingStep] = []
    @State private var error: String?
    @State private var busy: String?
    @State private var removing: MemberView?
    @State private var removingTeam: VaultTeamView?
    @State private var removed: String?
    @State private var leaving = false

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle("Sharing")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .navigationDestination(for: SharingStep.self) { step in
                    switch step {
                    case .add:
                        if vault.orgID == nil { AddPersonView(vault: vault, path: $path, onDone: done) }
                        else { AddColleagueView(vault: vault, onDone: done) }
                    case .team: AddTeamView(vault: vault, onDone: done)
                    case .confirm(let person, let role): ConfirmPersonView(vault: vault, person: person, role: role, onDone: done)
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 620)
        #endif
        .task(id: vault.epoch) { await load() }
        .task(id: vault.epoch) { if !vault.isOwner { mine = await store.myGrant(vault) } }
        // Removed from the vault meanwhile (another device, or an admin)
        .onChange(of: store.vaults.contains { $0.id == vault.id }) { _, present in if !present { dismiss() } }
    }

    private func done() {
        path = []
        Task { await load() }
    }

    private func load() async {
        do { data = try await store.members(of: vault); error = nil } catch { self.error = error.localizedDescription }
    }

    // MARK: List

    private var list: some View {
        Form {
            Section {
                LabeledContent(vault.name, value: vault.isOwner ? "You're the owner" : "You're “\(Sharing.roleName(vault.role))”")
                if !vault.isDirect {
                    Text("Through \(vault.through.formatted(.list(type: .and))).").font(.pass(.callout)).foregroundStyle(.secondary)
                }
                if vault.role == "viewer" {
                    Text("You can view and copy, not change anything.").font(.pass(.callout)).foregroundStyle(.secondary)
                }
                if let org = store.org(of: vault) {
                    Text("Belongs to \(org.name). Its owners can open it.").font(.pass(.callout)).foregroundStyle(.secondary)
                }
                if let mine, let by = mine.by, by.fingerprint != store.myFingerprint {
                    if mine.status == .failed {
                        Label {
                            Text("The signature on your access doesn't match. Don't trust what's in this vault until you've checked with \(by.email).")
                        } icon: { Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.red) }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mine.status == .verified ? "Shared with you by \(by.email), signed with their key."
                                 : "Shared with you by \(by.email). Their app didn't sign it, so it can't be checked yet.")
                            Text(by.fingerprint).font(.passMono(.callout)).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }

            if let problem = vault.keyProblem {
                Section { Label("This vault still needs a new key. \(problem)", systemImage: "key") }
            } else if vault.needsNewKey {
                Section { Label("Someone lost access, so this vault is getting a new key. Keep Pass open for a moment.", systemImage: "key") }
            }

            if let removed {
                Section {
                    Label {
                        Text("\(removed) no longer has access. Change the passwords in this vault that they knew, starting with the most important.")
                    } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Button("OK") { self.removed = nil }
                }
            }

            Section("People") {
                if let data {
                    ForEach(data.members) { member in memberRow(member) }
                } else if error == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if vault.canShare {
                    Button { path.append(.add) } label: { Label("Add a Person", systemImage: "person.badge.plus") }
                }
            }

            if vault.orgID != nil, vault.canShare || data?.teams.isEmpty == false {
                Section("Teams") {
                    ForEach(data?.teams ?? []) { team in teamRow(team) }
                    if vault.canShare {
                        Button { path.append(.team) } label: { Label("Add a Team", systemImage: "person.2.badge.plus") }
                    }
                }
            }

            if vault.canShare, let invites = data?.invites, !invites.isEmpty {
                Section("Invitations") {
                    ForEach(invites) { invite in inviteRow(invite) }
                }
            }

            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }

            if vault.canLeave {
                Section {
                    Button("Leave Vault", role: .destructive) { leaving = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove \(removing?.email ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { member in
            Button("Remove", role: .destructive) { remove(member) }
        } message: { _ in
            Text("They lose access straight away, and their apps delete their copy of “\(vault.name)” the next time they sync. They may have copied passwords they could see, so change the ones that matter.")
        }
        .confirmationDialog("Remove \(removingTeam?.name ?? "")?", isPresented: Binding(get: { removingTeam != nil }, set: { if !$0 { removingTeam = nil } }),
                            titleVisibility: .visible, presenting: removingTeam) { team in
            Button("Remove", role: .destructive) { remove(team) }
        } message: { _ in
            Text("Its people lose “\(vault.name)” the next time they sync, unless it's shared with them another way. They may have copied passwords they could see, so change the ones that matter.")
        }
        .confirmationDialog("Leave “\(vault.name)”?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Leave Vault", role: .destructive, action: leave)
        } message: {
            Text("It's removed from all your devices. To get it back, someone who manages it has to share it with you again.")
        }
    }

    private func teamRow(_ t: VaultTeamView) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Label(t.name, systemImage: "person.2").fontWeight(.semibold).lineLimit(1)
                grantLine(t.grant, by: t.addedByEmail)
            }
            Spacer(minLength: 8)
            if vault.canShare {
                Menu {
                    Picker("Role", selection: Binding(get: { t.role }, set: { changeRole(t, to: $0) })) {
                        ForEach(Sharing.roles, id: \.self) { Text(Sharing.roleName($0)).tag($0) }
                    }
                    Divider()
                    Button("Remove…", role: .destructive) { removingTeam = t }
                } label: {
                    if busy == t.id { ProgressView().controlSize(.small) } else { Text(Sharing.roleName(t.role)) }
                }
                .fixedSize()
                .disabled(busy != nil)
            } else {
                Text(Sharing.roleName(t.role)).foregroundStyle(.secondary)
            }
        }
    }

    private func memberRow(_ m: MemberView) -> some View {
        let manageable = vault.canShare && !m.isMe && m.role != "owner"
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(m.isMe ? "\(m.email) (you)" : m.email).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                grantLine(m.grant, by: m.addedByEmail)
                if m.person?.keyStatus == .changed {
                    Text("Key changed since you last shared with them").font(.pass(.caption)).foregroundStyle(.orange)
                }
                if let person = m.person, !m.isMe {
                    Text(person.fingerprint).font(.passMono(.caption)).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            if manageable {
                Menu {
                    Picker("Role", selection: Binding(get: { m.role }, set: { changeRole(m, to: $0) })) {
                        ForEach(Sharing.roles, id: \.self) { Text(Sharing.roleName($0)).tag($0) }
                    }
                    Divider()
                    Button("Remove…", role: .destructive) { removing = m }
                } label: {
                    if busy == m.userID { ProgressView().controlSize(.small) } else { Text(Sharing.roleName(m.role)) }
                }
                .fixedSize()
                .disabled(busy != nil)
            } else {
                Text(Sharing.roleName(m.role)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func grantLine(_ grant: GrantStatus, by email: String?) -> some View {
        let by = email.map { " by \($0)" } ?? ""
        switch grant {
        case .owner: EmptyView()
        case .verified: Label("Added\(by) · signed", systemImage: "checkmark.seal.fill").font(.pass(.caption)).foregroundStyle(.secondary)
        case .failed: Label("Added\(by) · signature doesn't match", systemImage: "exclamationmark.shield.fill").font(.pass(.caption)).foregroundStyle(.red)
        case .unverified: Text("Added\(by) · not signed").font(.pass(.caption)).foregroundStyle(.secondary)
        }
    }

    private func inviteRow(_ invite: APIClient.RemoteInvite) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(invite.email).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Text("\(Sharing.roleName(invite.role)) · \(invite.user_id != nil ? "Has set up Pass, ready to share" : "Waiting for them to set up Pass")")
                    .font(.pass(.caption)).foregroundStyle(.secondary)
            }
            Spacer()
            if busy == invite.id { ProgressView().controlSize(.small) }
            if invite.user_id != nil {
                Button("Share") { shareInvited(invite) }.buttonStyle(.borderedProminent).disabled(busy != nil)
            }
            Button(role: .destructive) { cancel(invite) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cancel invitation for \(invite.email)")
                .disabled(busy != nil)
        }
    }

    // MARK: Actions

    private func run(_ id: String, _ action: @escaping () async throws -> Void) {
        busy = id
        Task {
            defer { busy = nil }
            do { try await action(); error = nil } catch { self.error = error.localizedDescription }
        }
    }

    private func changeRole(_ m: MemberView, to role: String) {
        guard role != m.role else { return }
        run(m.userID) { try await store.changeRole(vault, member: m, to: role); await load() }
    }

    private func remove(_ m: MemberView) {
        run(m.userID) {
            try await store.remove(m, from: vault)
            removed = m.email
            await load()
        }
    }

    private func changeRole(_ t: VaultTeamView, to role: String) {
        guard role != t.role else { return }
        run(t.id) { try await store.share(vault, withTeam: t.id, role: role); await load() }
    }

    private func remove(_ t: VaultTeamView) {
        run(t.id) {
            try await store.remove(team: t.id, from: vault)
            removed = t.name
            await load()
        }
    }

    private func cancel(_ invite: APIClient.RemoteInvite) {
        run(invite.id) { try await store.cancel(invite, in: vault); await load() }
    }

    private func shareInvited(_ invite: APIClient.RemoteInvite) {
        run(invite.id) { path.append(.confirm(try await store.invitedPerson(invite, in: vault), role: invite.role)) }
    }

    private func leave() {
        run("leave") { try await store.leave(vault); dismiss() }
    }
}

// MARK: - Adding someone

/// Organisation vaults are shared only inside it, and its signed record already says whose key is whose.
private struct AddColleagueView: View {
    @Environment(PassStore.self) private var store
    let vault: VaultInfo
    let onDone: () -> Void

    @State private var people: [APIClient.OrgPerson]?
    @State private var chosen = ""
    @State private var role = "editor"
    @State private var working = false
    @State private var error: String?

    private var org: String { store.org(of: vault)?.name ?? "your organisation" }

    var body: some View {
        Form {
            Section {
                if let people {
                    if people.isEmpty {
                        Text("Everyone at \(org) already has this vault. Invite more people in the admin panel on the web.")
                    } else {
                        Picker("Person", selection: $chosen) {
                            Text("Choose").tag("")
                            ForEach(people) { Text($0.email).tag($0.id) }
                        }
                    }
                } else if error == nil { ProgressView().frame(maxWidth: .infinity) }
                RolePicker(role: $role)
            } header: { Text("Someone at \(org)") } footer: { Text(Sharing.roleHint(role)) }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            Section {
                Button(action: share) { HStack { Text("Share"); if working { Spacer(); ProgressView() } } }
                    .disabled(chosen.isEmpty || working)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Add a Person")
        .task { do { people = try await store.colleagues(for: vault) } catch { self.error = error.localizedDescription } }
    }

    private func share() {
        working = true; error = nil
        Task {
            defer { working = false }
            do { try await store.share(vault, withColleague: chosen, role: role); onDone() } catch { self.error = error.localizedDescription }
        }
    }
}

/// Everyone in the team, now and later, can open the vault.
private struct AddTeamView: View {
    @Environment(PassStore.self) private var store
    let vault: VaultInfo
    let onDone: () -> Void

    @State private var teams: [APIClient.RemoteTeam]?
    @State private var chosen = ""
    @State private var role = "editor"
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                if let teams {
                    if teams.isEmpty {
                        Text("There are no other teams to add. Owners and admins make them in the admin panel on the web.")
                    } else {
                        Picker("Team", selection: $chosen) {
                            Text("Choose").tag("")
                            ForEach(teams) { Text($0.name).tag($0.id) }
                        }
                    }
                } else if error == nil { ProgressView().frame(maxWidth: .infinity) }
                RolePicker(role: $role)
            } footer: {
                Text("\(Sharing.roleHint(role)). People who join the team later can open the vault too.")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            Section {
                Button(action: share) { HStack { Text("Share"); if working { Spacer(); ProgressView() } } }
                    .disabled(chosen.isEmpty || working)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Add a Team")
        .task { do { teams = try await store.teams(for: vault) } catch { self.error = error.localizedDescription } }
    }

    private func share() {
        working = true; error = nil
        Task {
            defer { working = false }
            do { try await store.share(vault, withTeam: chosen, role: role); onDone() } catch { self.error = error.localizedDescription }
        }
    }
}

private struct AddPersonView: View {
    @Environment(PassStore.self) private var store
    let vault: VaultInfo
    @Binding var path: [SharingStep]
    let onDone: () -> Void

    @State private var email = ""
    @State private var role = "editor"
    @State private var noAccount = false
    @State private var working = false
    @State private var error: String?

    private var valid: Bool { email.wholeMatch(of: /\s*[^\s@]+@[^\s@]+\.[^\s@]+\s*/) != nil }

    var body: some View {
        Form {
            Section {
                TextField("Email", text: $email, prompt: Text("name@example.com"))
                    .textContentType(.emailAddress)
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: email) { noAccount = false }
                    .onSubmit { if valid, !noAccount { find() } }
                RolePicker(role: $role)
            } footer: {
                Text(Sharing.roleHint(role))
            }
            if noAccount {
                Section {
                    Label("\(email.trimmingCharacters(in: .whitespaces)) doesn't use VaultSpec Pass yet. We'll email them an invitation. Once they set up Pass, this vault shows them here, ready for you to compare fingerprints and share.",
                          systemImage: "envelope")
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            Section {
                if noAccount {
                    Button(action: invite) { HStack { Text("Send Invitation"); if working { Spacer(); ProgressView() } } }
                        .disabled(working)
                } else {
                    Button(action: find) { HStack { Text("Continue"); if working { Spacer(); ProgressView() } } }
                        .disabled(!valid || working)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Add a Person")
    }

    private func find() {
        working = true; error = nil
        Task {
            defer { working = false }
            do {
                if let person = try await store.findPerson(email: email, in: vault) { path.append(.confirm(person, role: role)) }
                else { noAccount = true }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func invite() {
        working = true; error = nil
        Task {
            defer { working = false }
            do { try await store.invite(email, to: vault, role: role); onDone() } catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - Confirming someone: fingerprints, and what to do if their key changed

private struct ConfirmPersonView: View {
    @Environment(PassStore.self) private var store
    let vault: VaultInfo
    let person: Person
    @State var role: String
    let onDone: () -> Void

    @State private var checked = false
    @State private var working = false
    @State private var error: String?

    init(vault: VaultInfo, person: Person, role: String, onDone: @escaping () -> Void) {
        self.vault = vault; self.person = person; self.onDone = onDone
        _role = State(initialValue: role)
    }

    private var changed: Bool { person.keyStatus == .changed }

    private var keyNote: String {
        switch person.keyStatus {
        case .same: "Same key as last time"
        case .new: "First share from this device"
        case .changed: "Their key has changed"
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent(person.email, value: keyNote)
                if changed {
                    Label {
                        Text("**Their key is different from the one this device saw before.** That happens when someone resets their account, but it's also what an attack would look like. Call them, or meet, and compare the fingerprint below before you share.")
                    } icon: { Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.red) }
                } else if person.keyStatus == .new {
                    Label("For vaults that matter, compare fingerprints with them on a call or in person. If they match, nobody in between, VaultSpec included, can read what you share.",
                          systemImage: "info.circle")
                }
            }
            Section("Fingerprints") {
                LabeledContent("Theirs") { Text(person.fingerprint).font(.passMono(.body)).textSelection(.enabled) }
                LabeledContent("Yours") { Text(store.myFingerprint).font(.passMono(.body)).textSelection(.enabled) }
            }
            Section {
                RolePicker(role: $role)
            } footer: { Text(Sharing.roleHint(role)) }
            if changed {
                Section { Toggle("I compared fingerprints with them and they match", isOn: $checked) }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            Section {
                Button(role: changed ? .destructive : nil, action: share) {
                    HStack { Text("Share “\(vault.name)”"); if working { Spacer(); ProgressView() } }
                }
                .disabled(working || (changed && !checked))
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Share")
    }

    private func share() {
        working = true; error = nil
        Task {
            defer { working = false }
            do { try await store.share(vault, with: person, role: role, keyChecked: checked); onDone() }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct RolePicker: View {
    @Binding var role: String
    var body: some View {
        Picker("Role", selection: $role) {
            ForEach(Sharing.roles, id: \.self) { Text(Sharing.roleName($0)).tag($0) }
        }
    }
}
