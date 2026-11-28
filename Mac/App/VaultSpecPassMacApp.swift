import SwiftUI
import PassCore

/// The native Mac app: one main window with three columns, a Settings window, and menus with shortcuts.
@main
struct VaultSpecPassMacApp: App {
    @NSApplicationDelegateAdaptor private var delegate: MacAppDelegate
    @State private var store: PassStore = {
        let store = PassStore()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { store.loadDemo() }
        #endif
        return store
    }()
    @State private var locker = AutoLocker()
    @State private var agent = SSHAgentService()

    var body: some Scene {
        Window("VaultSpec Pass", id: "main") {
            MacRootView()
                .environment(store)
                .environment(locker)
                .environment(agent)
                .frame(minWidth: 880, minHeight: 560)
                .onAppear {
                    locker.attach(store)
                    agent.attach(store)
                }
                .onOpenURL { url in
                    if url.scheme?.lowercased() == "otpauth" { store.pendingCodeSetup = url.absoluteString }
                }
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands { PassCommands(store: store) }

        Settings {
            MacSettingsView()
                .environment(store)
                .environment(locker)
                .environment(agent)
        }
    }
}

/// Keeps the app running from the Dock while the window is closed, like other password managers, and locks on quit.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            for window in sender.windows where window.identifier?.rawValue == "main" { window.makeKeyAndOrderFront(nil) }
        }
        return true
    }
}

/// Routes between sign-in, the lock screen and the vault.
struct MacRootView: View {
    @Environment(PassStore.self) private var store
    @Environment(SSHAgentService.self) private var agent

    var body: some View {
        Group {
            switch store.phase {
            case .welcome: MacWelcomeView()
            case .verifyEmail(let email): MacVerifyEmailView(email: email)
            case .recoveryKit: MacRecoveryKitView()
            case .unlockPassword(let previous): MacUnlockPasswordView(previous: previous)
            case .locked: MacLockView()
            case .unlocked: MainWindow()
            }
        }
        .animation(.smooth(duration: 0.3), value: store.phase)
        .task(id: store.phase) {
            if store.phase == .unlocked { await store.sync() } else { agent.forgetApprovals() }
        }
    }
}
