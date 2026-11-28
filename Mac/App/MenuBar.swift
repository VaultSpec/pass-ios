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
        case .unlocked: Text(store.email.isEmpty ? "Unlocked" : "Unlocked · \(store.email)")
        case .locked: Text("Locked")
        default: Text("Not signed in")
        }
        if agent.enabled {
            Text(agent.isRunning ? "SSH agent running" : "SSH agent stopped")
        }
        Divider()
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
