import SwiftUI
import PassCore

/// What the sidebar shows: everything, favourites, one type, or one vault.
enum SidebarSelection: Hashable {
    case all, favorites, codes, shared, health
    case type(ItemType)
    case vault(String)

    func matches(_ item: Item) -> Bool {
        switch self {
        case .all: true
        case .favorites: item.payload.favorite
        case .codes: item.payload.oneTimeSetup != nil
        case .type(let type): item.payload.type == type
        case .vault(let id): item.vaultID == id
        case .shared, .health: false
        }
    }
}

/// The main window's state, shared with the menu bar commands through a focused value.
@Observable
final class Browser {
    var sidebar: SidebarSelection = .all
    var search = ""
    var selection: Item.ID?
    /// The item open in the editor sheet; a new item has no `existing`.
    var editing: EditRequest?
    var confirmingDelete: Item?
    var newItemPicker = false
    var vaultEditor: VaultEditRequest?
    /// The vault whose sharing sheet is open.
    var sharing: VaultInfo?
    /// The item being shared with a link.
    var sharingItem: Item?
    /// The organisation invitation being answered.
    var joining: APIClient.OrgInvite?
    /// File ▸ Import, or a file dropped on the window.
    var importing: ImportRequest?
    var exporting = false
    var toast: String?
    var revealAll = false
    /// Tells a work vault's organisation that a secret was copied.
    @ObservationIgnored var copiedSecret: (Item) -> Void = { _ in }
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    struct VaultEditRequest: Identifiable {
        let id = UUID()
        /// nil: a new vault.
        var vault: VaultInfo?
        /// The organisation a new vault belongs to.
        var org: OrgInfo?
    }

    struct ImportRequest: Identifiable {
        let id = UUID()
        var file: ImportFile?
    }

    struct EditRequest: Identifiable {
        let id = UUID()
        var existing: Item?
        var type: ItemType
        var vaultID: String?
    }

    func show(_ message: String) {
        withAnimation(.snappy) { toast = message }
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) { toast = nil }
        }
    }

    func copy(_ value: String, label: String, secret: Bool = true) {
        guard !value.isEmpty else { return }
        Clipboard.copy(value, secret: secret)
        show(secret && MacPrefs.clearClipboardSeconds > 0
             ? "\(label) copied · clears in \(MacPrefs.clearClipboardSeconds)s" : "\(label) copied")
    }

    func copyPassword(_ item: Item) {
        if let (spec, value) = item.payload.primarySecret { copy(value, label: spec.label); copiedSecret(item) }
    }

    func copyUsername(_ item: Item) {
        let p = item.payload
        let value = p.username.isEmpty ? p.text("email") : p.username
        copy(value, label: "Username", secret: false)
    }

    func copyCode(_ item: Item) {
        if let setup = item.payload.oneTimeSetup, let code = OneTimeCode(setup) {
            copy(code.code(), label: "One-time code")
            copiedSecret(item)
        }
    }

    func newItem(_ type: ItemType, in store: PassStore) {
        let vault: String? = switch sidebar {
        case .vault(let id): id
        default: store.selectedVaultID
        }
        editing = EditRequest(existing: nil, type: type, vaultID: vault)
    }
}

extension FocusedValues {
    @Entry var browser: Browser?
    @Entry var selectedItem: Item?
}

/// Menus and shortcuts. Item commands act on the item selected in the main window.
struct PassCommands: Commands {
    let store: PassStore
    @FocusedValue(\.browser) private var browser
    @FocusedValue(\.selectedItem) private var item

    private var unlocked: Bool { store.phase == .unlocked }
    private var editable: Bool {
        guard let item else { return false }
        return store.vaults.first { $0.id == item.vaultID }?.canEdit == true
    }

    var body: some Commands {
        SidebarCommands()
        CommandGroup(replacing: .newItem) {
            Button("New Login") { browser?.newItem(.login, in: store) }
                .keyboardShortcut("n")
                .disabled(!unlocked || browser == nil)
            Button("New Item…") { browser?.newItemPicker = true }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!unlocked || browser == nil)
        }
        CommandGroup(replacing: .importExport) {
            Button("Import…") { browser?.importing = .init() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!unlocked || browser == nil)
            Button("Export…") { browser?.exporting = true }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!unlocked || browser == nil || store.items.isEmpty)
        }
        CommandMenu("Item") {
            Button("Copy Password") { if let item { browser?.copyPassword(item) } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(item?.payload.primarySecret == nil)
            Button("Copy Username") { if let item { browser?.copyUsername(item) } }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(item.map { $0.payload.username.isEmpty && $0.payload.text("email").isEmpty } ?? true)
            Button("Copy One-Time Code") { if let item { browser?.copyCode(item) } }
                .keyboardShortcut("c", modifiers: [.command, .control])
                .disabled(item?.payload.oneTimeSetup == nil)
            Divider()
            Button("Open Website") {
                if let url = item?.payload.urls.first.flatMap(websiteURL) { NSWorkspace.shared.open(url) }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(item?.payload.urls.first.flatMap(websiteURL) == nil)
            Button(browser?.revealAll == true ? "Conceal Fields" : "Reveal Fields") { browser?.revealAll.toggle() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(item == nil)
            Divider()
            Button("Open in New Window") { if let item { ItemWindow.open(item.id) } }
                .keyboardShortcut("o", modifiers: [.command, .option])
                .disabled(item == nil)
            Button("Edit") { if let item { browser?.editing = .init(existing: item, type: item.payload.type) } }
                .keyboardShortcut("e")
                .disabled(!editable)
            Button("Delete…") { browser?.confirmingDelete = item }
                .keyboardShortcut(.delete)
                .disabled(!editable)
            if let item, let browser, editable {
                MoveToVaultMenu(item: item, browser: browser).environment(store)
            }
        }
        CommandGroup(replacing: .help) {
            Button("Tour of Pass") { AppServices.shared.showTour() }
                .disabled(!unlocked)
            Link("VaultSpec Pass Help", destination: URL(string: "https://vaultspec.me/docs/")!)
        }
        CommandMenu("Vault") {
            Button("New Vault…") { browser?.vaultEditor = .init(vault: nil) }
                .disabled(!unlocked || browser == nil)
            Divider()
            Button("Quick Access") { AppServices.shared.quickAccess.show() }
                .disabled(!unlocked)
            Button("Password Health…") { AppServices.shared.showPasswordHealth() }
                .disabled(!unlocked)
            Divider()
            Button("Sync Now") { Task { await store.sync() } }
                .keyboardShortcut("r")
                .disabled(!unlocked || store.isSyncing)
            Divider()
            Button("Lock") { store.lock() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!unlocked)
        }
    }
}

func websiteURL(_ text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    return URL(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)")
}
