import SwiftUI
import PassCore

/// The menu bar icon: lock state and the SSH agent at a glance, and a way back to the window
/// when Pass opened at login in the background.
struct MenuBarLabel: View {
    @Environment(PassStore.self) private var store

    var body: some View {
        Image(systemName: store.phase == .unlocked ? "lock.open.fill" : "lock.fill")
            .accessibilityLabel(store.phase == .unlocked ? "VaultSpec Pass, unlocked" : "VaultSpec Pass, locked")
            .modifier(CapturesOpenWindow())
    }
}

struct MenuBarContent: View {
    @Environment(PassStore.self) private var store
    @Environment(SSHAgentService.self) private var agent

    var body: some View {
        switch store.phase {
        case .unlocked: Text(store.shownEmail.isEmpty ? "Unlocked" : "Unlocked · \(store.shownEmail)")
        case .locked: Text("Locked")
        default: Text("Not signed in")
        }
        if agent.enabled {
            Text(agent.isRunning ? "SSH agent running" : "SSH agent stopped")
        }
        Divider()
        if store.phase == .unlocked {
            let expiring = VaultHealth(store.items, within: 14).expiring.count
            if expiring > 0 {
                Button(expiring == 1 ? "1 credential needs renewing…" : "\(expiring) credentials need renewing…") {
                    AppServices.shared.showPasswordHealth()
                }
            }
            let recent = AppServices.shared.recents.ids.compactMap { id in store.items.first { $0.id == id } }
            if !recent.isEmpty {
                Section("Recent") {
                    ForEach(recent) { item in
                        Menu(item.payload.displayTitle) {
                            if let (spec, value) = item.payload.primarySecret { Button("Copy \(spec.label)") { Clipboard.copy(value); store.report(.copied, item) } }
                            let username = ItemClipboard.username(item)
                            if !username.isEmpty { Button("Copy Username") { Clipboard.copy(username, secret: false) } }
                            if item.payload.oneTimeSetup != nil {
                                Button("Copy One-Time Code") { if let code = ItemClipboard.code(item) { Clipboard.copy(code); store.report(.copied, item) } }
                            }
                            Divider()
                            Button("Open") { ItemWindow.open(item.id) }
                        }
                    }
                }
            }
        }
        Button("Quick Access  ⌥⌘\\") { AppServices.shared.quickAccess.show() }
        Button("Open VaultSpec Pass") { MainWindowOpener.show() }
        if store.phase == .unlocked {
            Button("Lock") { store.lock() }
        } else if store.phase == .locked {
            if store.biometricsEnabled, let name = store.biometryName {
                Button("Unlock with \(name)") {
                    Task {
                        do { try await store.unlockWithBiometrics() } catch { MainWindowOpener.show() }
                    }
                }
            } else {
                Button("Unlock…") { MainWindowOpener.show() }
            }
        }
        Divider()
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
        Button("Quit VaultSpec Pass") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
