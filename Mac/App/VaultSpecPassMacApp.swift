import SwiftUI
import PassCore

/// The native Mac app: one main window with three columns, a Settings window, and menus with shortcuts.
@main
struct VaultSpecPassMacApp: App {
    @NSApplicationDelegateAdaptor private var delegate: MacAppDelegate
    @AppStorage(MacPrefs.menuBarKey, store: Shared.defaults) private var showInMenuBar = true
    private let services = AppServices.shared

    var body: some Scene {
        Window("VaultSpec Pass", id: MainWindowOpener.id) {
            MacRootView()
                .font(.pass(.body))
                .environment(services.store)
                .environment(services.locker)
                .environment(services.agent)
                .environment(services.loginItem)
                .frame(minWidth: 880, minHeight: 560)
                .modifier(CapturesOpenWindow())
                .onOpenURL { url in
                    if url.scheme?.lowercased() == "otpauth" { services.store.pendingCodeSetup = url.absoluteString }
                }
        }
        .defaultSize(width: 1180, height: 760)
        // A login launch stays in the background: menu bar and SSH agent, no window.
        .defaultLaunchBehavior(LoginItem.backgroundLaunch ? .suppressed : .automatic)
        .windowToolbarStyle(.unified)
        .commands {
            PassCommands(store: services.store)
            UpdateCommands(updates: services.updates)
        }

        WindowGroup("Item", id: ItemWindow.id, for: String.self) { $id in
            ItemWindow(itemID: id)
                .font(.pass(.body))
                .environment(services.store)
                .environment(services.agent)
        }
        .defaultSize(width: 520, height: 620)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            MacSettingsView()
                .font(.pass(.body))
                .environment(services.store)
                .environment(services.locker)
                .environment(services.agent)
                .environment(services.loginItem)
                .environment(services.developer)
                .environment(services.control)
                .environment(services.reminder)
                .environment(services.quickAccess)
                .environment(services.updates)
        }

        // SwiftUI sets this again on every update. Writing the same value would update the scenes again, without end.
        MenuBarExtra(isInserted: Binding(get: { showInMenuBar }, set: { if $0 != showInMenuBar { showInMenuBar = $0 } })) {
            MenuBarContent()
                .environment(services.store)
                .environment(services.agent)
        } label: {
            MenuBarLabel().environment(services.store)
        }
    }
}

/// The app's long-lived objects. They start with the app, not the window, so the SSH agent and
/// auto-lock work while Pass runs in the background after a login launch.
final class AppServices {
    static let shared = AppServices()

    let store: PassStore
    let locker = AutoLocker()
    let agent = SSHAgentService()
    let loginItem = LoginItem()
    let developer = DeveloperSetup()
    let control = ControlService()
    let recents = RecentItems()
    let reminder = ExpiryReminder()
    let quickAccess = QuickAccess()
    let updates = Updates()

    /// The main window opens it: set from the menu bar, which has no window of its own.
    let requests = WindowRequests()

    func showPasswordHealth() {
        MainWindowOpener.show()
        requests.passwordHealth = true
    }

    func showTour() {
        MainWindowOpener.show()
        requests.tour = true
    }

    private init() {
        store = PassStore()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { store.loadDemo() }
        #endif
        ExtraAgents.apply()
        locker.attach(store)
        agent.attach(store)
        control.attach(store)
        reminder.attach(store)
        quickAccess.attach(store)
        #if DEBUG
        control.agents.shareDemoForTesting()
        #endif
    }
}

@Observable
final class WindowRequests {
    var passwordHealth = false
    var tour = false
}

/// Keeps the app running from the Dock while the window is closed, like other password managers, and locks on quit.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) { MacAppearance.apply() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { MainWindowOpener.show() }
        return true
    }
}

/// Routes between sign-in, the lock screen and the vault.
struct MacRootView: View {
    @Environment(PassStore.self) private var store

    var body: some View {
        Group {
            if store.phase == .unlocked {
                MainWindow()
            } else {
                // Before the vault opens the screen runs to the window's edges, under a clear title bar.
                Group {
                    switch store.phase {
                    case .welcome: MacWelcomeView()
                    case .verifyEmail(let email): MacVerifyEmailView(email: email)
                    case .verifyAuthenticator(let email): MacVerifyEmailView(email: email, totp: true)
                    case .approveSignIn(let approval): MacApproveSignInView(approval: approval)
                    case .recoveryKit: MacRecoveryKitView()
                    case .unlockPassword(let previous): MacUnlockPasswordView(previous: previous)
                    default: MacLockView()
                    }
                }
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            }
        }
        .animation(.smooth(duration: 0.3), value: store.phase)
        .task(id: store.phase) {
            if store.phase == .unlocked { await store.sync() }
        }
    }
}
