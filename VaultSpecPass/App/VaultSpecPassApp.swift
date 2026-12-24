import SwiftUI
import PassCore

@main
struct VaultSpecPassApp: App {
    @State private var store: PassStore = {
        let store = PassStore()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { store.loadDemo() }
        #endif
        return store
    }()

    init() {
        // Screen titles in Source Serif 4, as in Mail and the web app
        PassFont.register()
        let bar = UINavigationBar.appearance()
        if let large = UIFont(name: "SourceSerif4Roman-SemiBold", size: 34) ?? UIFont(name: PassFont.serif, size: 34) {
            bar.largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: large)]
        }
        if let inline = UIFont(name: "SourceSerif4Roman-SemiBold", size: 18) ?? UIFont(name: PassFont.serif, size: 18) {
            bar.titleTextAttributes = [.font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: inline)]
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(colorScheme)
        }
    }

    @AppStorage(Appearance.key) private var appearance = Appearance.system

    private var colorScheme: ColorScheme? {
        #if DEBUG
        if let forced = DebugOptions.colorScheme { return forced }
        #endif
        return appearance.colorScheme
    }
}

/// Routes between onboarding, lock and the vault; covers the vault in the app switcher; auto-locks.
struct RootView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AutoLock.key) private var autoLock = AutoLock.default
    @State private var backgroundedAt: Date?
    /// Their choice, or sooner if an organisation asks.
    private var lockSeconds: Int { OrgRules.within(autoLock, store.rules.autoLock.map { $0 * 60 }) }

    var body: some View {
        ZStack {
            Backdrop()
            switch store.phase {
            case .welcome: WelcomeView().transition(.opacity)
            case .recoveryKit: RecoveryKitView().transition(.opacity)
            case .verifyEmail(let email): VerifyEmailView(email: email).transition(.opacity)
            case .verifyAuthenticator(let email): VerifyEmailView(email: email, totp: true).transition(.opacity)
            case .approveSignIn(let approval): ApproveSignInView(approval: approval).transition(.opacity)
            case .unlockPassword(let previous): UnlockPasswordView(previous: previous).transition(.opacity)
            case .locked: LockView().transition(.opacity)
            case .unlocked: HomeView().transition(.opacity)
            }
            if hidesContent {
                PrivacyCover().transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.35), value: store.phase)
        .onOpenURL { url in
            // "Set Up Codes In": a site's otpauth:// link or QR code opens here; it's added after unlocking
            if url.scheme?.lowercased() == "otpauth" { store.pendingCodeSetup = url.absoluteString }
        }
        .animation(.easeInOut(duration: 0.2), value: scenePhase)
        .onChange(of: store.rules, initial: true) { _, rules in Clipboard.limit = rules.clearClipboard }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                backgroundedAt = .now
                if lockSeconds == 0 { store.lock() }
            case .active:
                if let since = backgroundedAt, Date.now.timeIntervalSince(since) >= Double(lockSeconds) { store.lock() }
                backgroundedAt = nil
                Task { await store.sync() }
            default:
                break
            }
        }
    }

    private var hidesContent: Bool {
        scenePhase != .active
    }
}

private struct PrivacyCover: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        ZStack {
            p.background.ignoresSafeArea()
            LogoBadge(size: 88)
        }
    }
}

#if DEBUG
/// Launch arguments for screenshots: `-colorScheme dark|light`, `-apiBaseURL http://…`.
private enum DebugOptions {
    static var colorScheme: ColorScheme? {
        switch UserDefaults.standard.string(forKey: "colorScheme") {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }
}
#endif
