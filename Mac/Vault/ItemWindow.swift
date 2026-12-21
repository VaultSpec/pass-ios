import SwiftUI
import PassCore

/// One item in a window of its own. Empty while Pass is locked.
struct ItemWindow: View {
    static let id = "item"
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let itemID: String?
    @State private var browser = Browser()

    static func open(_ id: String) {
        NSApp.activate()
        AppServices.shared.recents.add(id)
        MainWindowOpener.openWindow?(id: Self.id, value: id)
    }

    private var item: Item? { store.phase == .unlocked ? store.items.first { $0.id == itemID } : nil }

    var body: some View {
        Group {
            if let item {
                MacItemDetail(item: item, browser: browser)
                    .navigationTitle(item.payload.displayTitle)
                    .sheet(item: $browser.editing) { MacItemEditor(request: $0) { _ in } }
                    .sheet(item: $browser.sharingItem) { ShareItemView(item: $0) }
                    .overlay(alignment: .bottom) {
                        if let toast = browser.toast {
                            Label(toast, systemImage: "checkmark.circle.fill")
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .glassEffect(.regular, in: .capsule).padding(.bottom, 18)
                        }
                    }
            } else {
                ContentUnavailableView {
                    Label(store.phase == .unlocked ? "Item Not Found" : "Locked", systemImage: "lock")
                } actions: {
                    if store.phase != .unlocked { Button("Unlock…") { MainWindowOpener.show() } }
                }
                .navigationTitle("VaultSpec Pass")
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .onChange(of: store.phase) { if store.phase != .unlocked { browser = Browser() } }
        .onChange(of: ObjectIdentifier(browser), initial: true) { browser.copiedSecret = { [store] in store.report(.copied, $0) } }
        .focusedSceneValue(\.browser, browser)
        .focusedSceneValue(\.selectedItem, item)
        .confirmationDialog("Delete this item?", isPresented: Binding(get: { browser.confirmingDelete != nil },
                                                                     set: { if !$0 { browser.confirmingDelete = nil } }),
                            presenting: browser.confirmingDelete) { item in
            Button("Delete", role: .destructive) {
                Task {
                    do { try await store.delete(item); dismiss() } catch { browser.show(error.localizedDescription) }
                }
            }
        }
        .sheet(item: $browser.vaultEditor) { MacVaultEditor(vault: $0.vault) { _ in } }
    }
}
