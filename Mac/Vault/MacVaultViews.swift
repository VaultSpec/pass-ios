import SwiftUI
import PassCore

/// Create a vault, or rename one and change its icon. Owners can delete it from here too.
struct MacVaultEditor: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// nil: a new vault.
    let vault: VaultInfo?
    /// The organisation a new vault belongs to; nil for a personal one.
    var org: OrgInfo?
    var onCreated: (String) -> Void = { _ in }

    @State private var name: String
    @State private var icon: String
    @State private var working = false
    @State private var error: String?
    @State private var confirmingDelete = false

    init(vault: VaultInfo?, org: OrgInfo? = nil, onCreated: @escaping (String) -> Void = { _ in }) {
        self.vault = vault
        self.org = org
        self.onCreated = onCreated
        _name = State(initialValue: vault?.name ?? "")
        _icon = State(initialValue: vault?.icon.isEmpty == false ? vault!.icon : "vault")
    }

    private var itemCount: Int { vault.map { v in store.items.filter { $0.vaultID == v.id }.count } ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(vault != nil ? "Edit Vault" : org.map { "New Vault at \($0.name)" } ?? "New Vault").font(.passTitle(.title2))
            TextField("Name", text: $name, prompt: Text("e.g. Work"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .onSubmit(save)
            VStack(alignment: .leading, spacing: 8) {
                Text("Icon").foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 8), count: 6), spacing: 8) {
                    ForEach(VaultIcon.all, id: \.name) { choice in
                        Button { icon = choice.name } label: {
                            PassGlyph.icon(choice.icon).view(size: 16)
                                .frame(width: 44, height: 44)
                                .foregroundStyle(icon == choice.name ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                                .background(icon == choice.name ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                                            in: .rect(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .help(choice.name.capitalized)
                        .accessibilityLabel(choice.name.capitalized)
                        .accessibilityAddTraits(icon == choice.name ? .isSelected : [])
                    }
                }
            }
            Text(org.map { "It belongs to \($0.name): its owners can open it, and only people in the organisation can be added." }
                 ?? "Each vault has its own key. Items in one vault can't be read with another's.")
                .font(.pass(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.pass(.callout))
            }
            HStack {
                if let vault, vault.canDelete {
                    Button("Delete Vault…", role: .destructive) { confirmingDelete = true }
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(vault == nil ? "Create" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 420)
        .confirmationDialog("Delete “\(vault?.name ?? "this vault")”?", isPresented: $confirmingDelete) {
            Button("Delete Vault", role: .destructive, action: delete)
        } message: {
            Text("Its \(itemCount) item\(itemCount == 1 ? "" : "s") and their files are deleted for everyone who can see this vault. This can't be undone.")
        }
    }

    private func save() {
        guard !working, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                if let vault {
                    try await store.updateVault(vault, name: name, icon: icon)
                } else {
                    onCreated(try await store.createVault(named: name, icon: icon, org: org))
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func delete() {
        guard let vault else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.deleteVault(vault); dismiss() } catch { self.error = error.localizedDescription }
        }
    }
}

/// "Move to" menu items: every other vault this account can edit.
struct MoveToVaultMenu: View {
    @Environment(PassStore.self) private var store
    let item: Item
    let browser: Browser

    var body: some View {
        let targets = store.vaults.filter { $0.canEdit && $0.id != item.vaultID }
        if !targets.isEmpty, store.vaults.first(where: { $0.id == item.vaultID })?.canEdit == true {
            Menu("Move to Vault") {
                let groups = store.vaultGroups.map { ($0, $0.vaults.filter { v in targets.contains { $0.id == v.id } }) }.filter { !$0.1.isEmpty }
                ForEach(groups, id: \.0.id) { group, vaults in
                    Section(groups.count > 1 ? group.title : "") {
                        ForEach(vaults) { vault in
                            Button { browser.move(item, to: vault, in: store) } label: {
                                Label(vault.name, glyph: VaultIcon.glyph(vault.icon))
                            }
                        }
                    }
                }
            }
        }
    }
}

extension Browser {
    /// Moves an item (it's re-encrypted with the other vault's key and gets a new id) and keeps it selected.
    func move(_ item: Item, to vault: VaultInfo, in store: PassStore) {
        Task {
            do {
                let moved = try await store.move(item, to: vault.id)
                if selection == item.id { selection = moved.id }
                show("Moved to \(vault.name)")
            } catch {
                show(error.localizedDescription)
            }
        }
    }
}
