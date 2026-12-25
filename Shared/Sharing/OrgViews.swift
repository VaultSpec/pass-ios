import SwiftUI
import PassCore

// Organisations in the apps (business plan B2): invitations, what you're waiting for, and vaults split into personal
// and work. Creating an organisation and managing its people is in the admin panel on the web.

/// The organisation's logo, or its first letter.
struct OrgLogo: View {
    let name: String
    let logo: String?
    var size: CGFloat = 32

    /// Logos are small data: URLs (api.md "Organisations").
    private var image: Image? {
        guard let logo, let comma = logo.firstIndex(of: ","), let data = Data(base64Encoded: String(logo[logo.index(after: comma)...])) else { return nil }
        #if os(macOS)
        return NSImage(data: data).map(Image.init(nsImage:))
        #else
        return UIImage(data: data).map(Image.init(uiImage:))
        #endif
    }

    var body: some View {
        Group {
            if let image { image.resizable().scaledToFit() } else {
                Text(name.prefix(1).uppercased()).font(.pass(size: size * 0.45, weight: .bold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.26, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// An invitation to answer, or why an organisation's vaults aren't here. Nothing when there's neither.
struct OrgNotices: View {
    @Environment(PassStore.self) private var store
    let onView: (APIClient.OrgInvite) -> Void

    static func isEmpty(_ store: PassStore) -> Bool {
        store.orgInvites.isEmpty && store.orgs.allSatisfy { $0.isActive && $0.problem == nil && $0.withheld.isEmpty && !$0.isReadOnly && $0.deletionNotice == nil }
    }

    var body: some View {
        ForEach(store.orgInvites) { invite in
            HStack(spacing: 10) {
                OrgLogo(name: invite.org_name, logo: invite.logo, size: 28)
                Text("**\(Text(verbatim: invite.org_name))** invited you").font(.pass(.callout)).lineLimit(2)
                Spacer(minLength: 4)
                Button("View") { onView(invite) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .accessibilityLabel("View \(invite.org_name)'s invitation")
            }
        }
        ForEach(store.orgs.filter { !$0.isActive || $0.problem != nil || !$0.withheld.isEmpty || $0.isReadOnly || $0.deletionNotice != nil }) { org in
            Label {
                Text(text(org)).font(.pass(.callout)).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: org.problem == nil ? "building.2" : "exclamationmark.triangle.fill")
                    .foregroundStyle(org.problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            }
        }
    }

    private func text(_ org: OrgInfo) -> String {
        if let problem = org.problem { return "\(org.name): \(problem)" }
        if let notice = org.deletionNotice { return notice }
        if !org.withheld.isEmpty { return "To open \(org.name)'s vaults, \(OrgRules.fix(org.withheld))." }
        if org.isReadOnly { return "\(org.readOnlyReason) You can still open and copy everything." }
        return org.remote.status == "waiting" ? "Waiting for \(org.name) to confirm you."
            : "\(org.name) suspended your access, so its vaults aren't shown."
    }
}

/// What joining means, then accept or decline; afterwards, the fingerprint to read out.
struct JoinOrgView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let invite: APIClient.OrgInvite

    @State private var accepted = false
    @State private var working = false
    @State private var declining = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        OrgLogo(name: invite.org_name, logo: invite.logo, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(invite.org_name).font(.pass(.headline, weight: .semibold))
                            Text("Invited by \(invite.invited_by) as \(Orgs.roleName(invite.role))").font(.pass(.caption)).foregroundStyle(.secondary)
                        }
                    }
                }
                if accepted {
                    Section {
                        Text("Someone at \(invite.org_name) now confirms you. They may ask you to read out your fingerprint:")
                        Text(store.myFingerprint).font(.passMono(.callout)).textSelection(.enabled)
                    } footer: {
                        Text("Your work vaults appear here once they have. We'll email you too.")
                    }
                } else {
                    Section {
                        Label("You get a private work vault. Colleagues can't see it, but \(invite.org_name)'s owners can open it with the recovery key, for example if you leave.", systemImage: "building.2")
                        Label("Your personal vaults stay yours. \(invite.org_name) can't open or see them unless you share them.", systemImage: "eye.slash")
                        Label("Its admins can sign you out of VaultSpec Pass on all your devices, for example if one is lost.", systemImage: "key")
                        Label("Its owners, admins and auditors can see when you sign in, and when you open, copy, use or export something from a work vault.", systemImage: "clock.arrow.circlepath")
                    }
                    if let error { Section { Text(error).foregroundStyle(.red) } }
                    Section {
                        Button(action: accept) { HStack { Text("Accept"); if working { Spacer(); ProgressView().controlSize(.small) } } }
                        Button("Decline", role: .destructive) { declining = true }
                    }
                    .disabled(working)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(accepted ? "You've accepted" : "Join \(invite.org_name)?")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: accepted ? .confirmationAction : .cancellationAction) {
                    Button(accepted ? "Done" : "Later") { dismiss() }.disabled(working)
                }
            }
            .confirmationDialog("Decline \(invite.org_name)'s invitation?", isPresented: $declining, titleVisibility: .visible) {
                Button("Decline", role: .destructive) { run { try await store.decline(invite); dismiss() } }
            } message: { Text("To join later, you'll need a new one.") }
        }
        .interactiveDismissDisabled(working)
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 460)
        #endif
    }

    private func accept() { run { try await store.accept(invite); accepted = true } }

    private func run(_ action: @escaping () async throws -> Void) {
        working = true; error = nil
        Task {
            defer { working = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }
}

/// Vaults inside a Picker: under "Personal" and each organisation's name once you have work vaults.
struct VaultOptions: View {
    @Environment(PassStore.self) private var store
    var include: (VaultInfo) -> Bool = \.canEdit

    var body: some View {
        let groups = store.vaultGroups.map { ($0, $0.vaults.filter(include)) }.filter { !$0.1.isEmpty }
        ForEach(groups, id: \.0.id) { group, vaults in
            if groups.count > 1 { Section(group.title) { options(vaults) } } else { options(vaults) }
        }
    }

    private func options(_ vaults: [VaultInfo]) -> some View { ForEach(vaults) { Text($0.name).tag($0.id) } }
}

/// In the editor: who else can open the chosen vault, and the work vault for a login that looks like work.
/// Suggested, never moved without asking.
struct WorkVaultHint: View {
    @Environment(PassStore.self) private var store
    @Binding var vaultID: String
    let isNewLogin: Bool
    let urls: [String]
    let username: String

    private var chosen: OrgInfo? { store.org(of: store.vaults.first { $0.id == vaultID }) }
    private var suggestion: (org: OrgInfo, vault: VaultInfo)? {
        guard isNewLogin, let found = store.workVault(urls: urls, username: username), found.org.id != chosen?.id else { return nil }
        return found
    }

    var body: some View {
        if let suggestion {
            HStack(spacing: 12) {
                Image(systemName: "building.2").foregroundStyle(.secondary)
                Text("This looks like a work login for \(suggestion.org.name).").font(.pass(.callout))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("Use “\(suggestion.vault.name)”") { vaultID = suggestion.vault.id }.buttonStyle(.bordered).controlSize(.small)
            }
        } else if let chosen {
            Text("\(chosen.name)'s owners can open this vault.").font(.pass(.caption)).foregroundStyle(.secondary)
        }
    }
}
