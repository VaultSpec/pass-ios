import SwiftUI
import UniformTypeIdentifiers
import PassCore

private func countLabel(_ n: Int) -> String { "\(n) item\(n == 1 ? "" : "s")" }

struct VaultBadge: View {
    let vault: VaultInfo?
    var size: CGFloat = 44
    var selected = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        (vault.map { VaultIcon.glyph($0.icon) } ?? .icon(.squaresFour)).view(size: size * 0.4)
            .foregroundStyle(selected ? p.onInk : p.text)
            .frame(width: size, height: size)
            .background(selected ? p.ink : p.well, in: Circle())
    }
}

// MARK: - Switching vaults

/// The title at the top of the list: which vault is showing. Tap to switch.
struct VaultSwitcher: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let action: () -> Void

    var body: some View {
        let p = PassColors.current(scheme)
        let selected = store.vaults.first { $0.id == store.selectedVaultID }
        Button(action: action) {
            HStack(spacing: 10) {
                VaultBadge(vault: selected, size: 36)
                Text(selected?.name ?? "All Vaults")
                    .font(.passTitle(.title3))
                    .foregroundStyle(p.text)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(p.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Vault: \(selected?.name ?? "All Vaults"). Switch vault")
    }
}

struct VaultPickerSheet: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    var onManage: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.xs) {
                    row(nil, subtitle: countLabel(store.items.count))
                    let groups = store.vaultGroups
                    ForEach(groups) { group in
                        if groups.count > 1 { VaultGroupHeader(group: group).padding(.top, Space.md) }
                        ForEach(group.vaults) { v in
                            row(v, subtitle: "\(v.roleLabel) · \(countLabel(store.items.filter { $0.vaultID == v.id }.count))")
                        }
                    }
                    Button {
                        dismiss()
                        onManage()
                    } label: {
                        HStack(spacing: Space.md) {
                            Image(systemName: "gearshape")
                                .foregroundStyle(PassColors.current(scheme).text)
                                .frame(width: 44, height: 44)
                                .background(PassColors.current(scheme).well, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Manage Vaults").font(.pass(.body, weight: .semibold)).foregroundStyle(PassColors.current(scheme).text)
                                Text("Create, rename or delete vaults").font(.pass(.caption)).foregroundStyle(PassColors.current(scheme).muted)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, Space.lg)
                        .padding(.vertical, Space.md)
                    }
                    .buttonStyle(.plain)
                }
                .padding(Space.lg)
            }
            .background { Backdrop() }
            .navigationTitle("Vaults")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ vault: VaultInfo?, subtitle: String) -> some View {
        let p = PassColors.current(scheme)
        let selected = store.selectedVaultID == vault?.id
        return Button {
            store.selectVault(vault?.id)
            dismiss()
        } label: {
            HStack(spacing: Space.md) {
                VaultBadge(vault: vault)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vault?.name ?? "All Vaults").font(.pass(.body, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(subtitle).font(.pass(.caption)).foregroundStyle(p.muted)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(p.text) }
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.md)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "Personal" or the organisation's name, and who can open the vaults under it.
struct VaultGroupHeader: View {
    let group: VaultGroup
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(alignment: .leading, spacing: 2) {
            Text(group.title).font(.pass(.subheadline, weight: .semibold)).foregroundStyle(p.muted)
            Text(group.access).font(.pass(.caption)).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, Space.lg)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Managing vaults

/// A vault being created: personal, or in an organisation.
private struct NewVault: Identifiable {
    let org: OrgInfo?
    var id: String { org?.id ?? "personal" }
}

struct VaultsView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var editing: VaultInfo?
    @State private var sharing: VaultInfo?
    @State private var creating: NewVault?
    @State private var usage: APIClient.StorageUsage?

    var body: some View {
        let p = PassColors.current(scheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    Text("Each vault has its own key. Items in one vault can't be read with another's.")
                        .font(.pass(.subheadline))
                        .foregroundStyle(p.muted)

                    let groups = store.vaultGroups
                    ForEach(groups) { group in
                        if groups.count > 1 { VaultGroupHeader(group: group) }
                        else { Text("Your vaults").font(.pass(.subheadline, weight: .semibold)).foregroundStyle(p.muted).padding(.leading, Space.lg) }
                        FormCard {
                            ForEach(Array(group.vaults.enumerated()), id: \.element.id) { index, v in
                                if index > 0 { Divider().padding(.leading, Space.lg) }
                                Button {
                                    if v.canRename { editing = v }
                                } label: {
                                    HStack(spacing: Space.md) {
                                        VaultBadge(vault: v)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(v.name).font(.pass(.body, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                                            Text("\(v.roleLabel) · \(countLabel(store.items.filter { $0.vaultID == v.id }.count))")
                                                .font(.pass(.caption)).foregroundStyle(p.muted)
                                        }
                                        Spacer()
                                        if v.canRename { Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(p.faint) }
                                    }
                                    .padding(.horizontal, Space.lg)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .overlay(alignment: .trailing) {
                                    if !v.isPrivateWork { Button { sharing = v } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "person.2.fill")
                                            if v.invitesReady > 0 { Text("\(v.invitesReady)").font(.pass(.caption, weight: .bold)) }
                                        }
                                        .font(.pass(.subheadline))
                                        .foregroundStyle(v.invitesReady > 0 ? p.link : p.muted)
                                        .padding(.horizontal, Space.md)
                                        .frame(minWidth: 44, minHeight: 44)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.trailing, v.canRename ? 28 : Space.sm)
                                    .accessibilityLabel(v.canShare ? "Share \(v.name)" : "People in \(v.name)") }
                                }
                            }
                            if group.org?.canCreateVaults != false {
                                Divider()
                                FormAddRow(label: group.org == nil ? "New Vault" : "New Work Vault") { creating = NewVault(org: group.org) }
                            }
                        }
                    }

                    if let usage {
                        Text("File storage").font(.pass(.subheadline, weight: .semibold)).foregroundStyle(p.muted).padding(.leading, Space.lg)
                        FormCard {
                            VStack(alignment: .leading, spacing: Space.sm) {
                                HStack {
                                    Text("\(formatBytes(usage.used)) of \(formatBytes(usage.limit))").foregroundStyle(p.text)
                                    Spacer()
                                    Text("Up to \(formatBytes(usage.max_file_size)) a file").font(.pass(.caption)).foregroundStyle(p.muted)
                                }
                                ProgressView(value: min(1, Double(usage.used) / Double(max(usage.limit, 1))))
                                    .tint(p.ink)
                                Text("Files in the vaults you own. They're encrypted on your device before upload.")
                                    .font(.pass(.caption)).foregroundStyle(p.muted)
                            }
                            .padding(Space.lg)
                        }
                    }
                }
                .padding(Space.lg)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background { Backdrop() }
            .navigationTitle("Vaults")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: store.vaults.count) { usage = try? await store.storageUsage() }
        }
        .sheet(item: $creating) { VaultEditSheet(vault: nil, org: $0.org) }
        .sheet(item: $editing) { VaultEditSheet(vault: $0) }
        .sheet(item: $sharing) { SharingView(vault: $0) }
    }
}

/// New vault (`vault` nil), or rename / change icon / delete an existing one.
struct VaultEditSheet: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let vault: VaultInfo?
    /// The organisation a new vault belongs to; nil for a personal one.
    let org: OrgInfo?
    @State private var name: String
    @State private var icon: String
    @State private var working = false
    @State private var error: String?
    @State private var confirmingDelete = false

    init(vault: VaultInfo?, org: OrgInfo? = nil) {
        self.vault = vault
        self.org = org
        _name = State(initialValue: vault?.name ?? "")
        _icon = State(initialValue: vault.map { $0.icon.isEmpty ? "folder" : $0.icon } ?? "vault")
    }

    var body: some View {
        let p = PassColors.current(scheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    PassField(title: "Name", text: $name)
                    Text("Icon").font(.pass(.caption, weight: .semibold)).foregroundStyle(p.muted).padding(.leading, Space.lg)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(52), spacing: Space.sm), count: 6), spacing: Space.sm) {
                        ForEach(VaultIcon.all, id: \.name) { option in
                            let on = option.name == icon
                            Button { icon = option.name } label: {
                                PassGlyph.icon(option.icon).view(size: 18)
                                    .foregroundStyle(on ? p.onInk : p.text)
                                    .frame(width: 48, height: 48)
                                    .background(on ? p.ink : p.well, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(option.name)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    if let org {
                        Text("It belongs to \(org.name): its owners can open it, and only people in the organisation can be added.")
                            .font(.pass(.footnote)).foregroundStyle(p.muted)
                    }
                    ErrorText(message: error)
                    PrimaryButton(title: vault == nil ? "Create Vault" : "Save", working: working,
                                  enabled: !name.trimmingCharacters(in: .whitespaces).isEmpty, action: save)
                    if vault?.canDelete == true {
                        Button(role: .destructive) { confirmingDelete = true } label: {
                            Label("Delete Vault", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, Space.md)
                        }
                        .passCard(radius: Radius.medium)
                    }
                }
                .padding(Space.lg)
            }
            .background { Backdrop() }
            .navigationTitle(vault != nil ? "Edit Vault" : org.map { "New Vault at \($0.name)" } ?? "New Vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .confirmationDialog("Delete \(vault?.name ?? "vault")?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
            } message: {
                let count = vault.map { v in store.items.filter { $0.vaultID == v.id }.count } ?? 0
                Text("Its \(countLabel(count)) and their files are deleted for everyone who can see this vault. This can't be undone.")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                if let vault { try await store.updateVault(vault, name: name, icon: icon) }
                else { try await store.createVault(named: name, icon: icon, org: org) }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func delete() {
        guard let vault else { return }
        working = true
        Task {
            defer { working = false }
            do { try await store.deleteVault(vault); dismiss() } catch { self.error = error.localizedDescription }
        }
    }
}

/// Moves an item to another vault you can edit.
struct MoveItemSheet: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let item: Item
    var onMoved: (Item) -> Void
    @State private var working: String?
    @State private var error: String?

    var body: some View {
        let p = PassColors.current(scheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("It's re-encrypted with the other vault's key. Its files go with it.")
                        .font(.pass(.footnote)).foregroundStyle(p.muted).padding(.horizontal, Space.lg).padding(.bottom, Space.sm)
                    ForEach(store.vaults.filter { $0.canEdit && $0.id != item.vaultID }) { v in
                        Button { move(to: v) } label: {
                            HStack(spacing: Space.md) {
                                VaultBadge(vault: v)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.name).font(.pass(.body, weight: .semibold)).foregroundStyle(p.text)
                                    Text(store.org(of: v).map { "\($0.name) · \(v.roleLabel)" } ?? v.roleLabel).font(.pass(.caption)).foregroundStyle(p.muted)
                                }
                                Spacer()
                                if working == v.id { ProgressView() }
                            }
                            .padding(.horizontal, Space.lg)
                            .padding(.vertical, Space.md)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(working != nil)
                    }
                    ErrorText(message: error).padding(.horizontal, Space.lg)
                }
                .padding(.vertical, Space.lg)
            }
            .background { Backdrop() }
            .navigationTitle("Move to Vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working != nil) } }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(working != nil)
    }

    private func move(to vault: VaultInfo) {
        working = vault.id
        error = nil
        Task {
            defer { working = nil }
            do {
                let moved = try await store.move(item, to: vault.id)
                dismiss()
                onMoved(moved)
            } catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - Files

func fileSymbol(_ mime: String, name: String = "") -> String {
    if mime.hasPrefix("image/") { return "photo" }
    if mime == "application/pdf" || name.lowercased().hasSuffix(".pdf") { return "doc.richtext" }
    if mime.hasPrefix("video/") { return "film" }
    if mime.hasPrefix("audio/") { return "waveform" }
    if mime.hasPrefix("text/") || mime.contains("document") || mime.contains("msword") { return "doc.text" }
    if mime.contains("zip") || mime.contains("compressed") || mime.contains("tar") { return "doc.zipper" }
    return "doc"
}

/// One attached file: icon, name, size, and trailing actions.
struct AttachmentRow<Trailing: View>: View {
    let name: String
    let mime: String
    let detail: String
    var busy = false
    var onTap: (() -> Void)?
    @ViewBuilder var trailing: Trailing
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        HStack(spacing: Space.md) {
            Group {
                if busy { ProgressView() } else { Image(systemName: fileSymbol(mime, name: name)).foregroundStyle(p.text) }
            }
            .frame(width: 40, height: 40)
            .background(p.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(p.text).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.pass(.caption)).foregroundStyle(p.muted)
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
    }
}

/// Reads files picked with the document picker, refusing anything over the 25 MB limit before loading it.
func readPickedFile(_ url: URL) throws -> PassStore.NewFile {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let name = url.lastPathComponent
    let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
    if let size = values?.fileSize, size > VSP.attachmentMaxBytes {
        throw PassStore.Failure.message("“\(name)” is over 25 MB.")
    }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    guard data.count <= VSP.attachmentMaxBytes else { throw PassStore.Failure.message("“\(name)” is over 25 MB.") }
    let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension)
    return PassStore.NewFile(name: name, mime: type?.preferredMIMEType ?? "application/octet-stream", data: Data(data))
}
