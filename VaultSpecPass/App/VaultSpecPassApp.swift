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

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                #if DEBUG
                .preferredColorScheme(DebugOptions.colorScheme)
                #endif
        }
    }
}

/// Routes between onboarding, lock and the vault; covers the vault in the app switcher; auto-locks.
struct RootView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AutoLock.key) private var autoLock = AutoLock.default
    @State private var backgroundedAt: Date?

    var body: some View {
        ZStack {
            Backdrop()
            switch store.phase {
            case .welcome: WelcomeView().transition(.opacity)
            case .recoveryKit: RecoveryKitView().transition(.opacity)
            case .verifyEmail(let email): VerifyEmailView(email: email).transition(.opacity)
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
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                backgroundedAt = .now
                if autoLock == 0 { store.lock() }
            case .active:
                if let since = backgroundedAt, Date.now.timeIntervalSince(since) >= Double(autoLock) { store.lock() }
                backgroundedAt = nil
                Task { await store.sync() }
            default:
                break
            }
        }
        #if targetEnvironment(macCatalyst)
        .task {
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.sizeRestrictions?.minimumSize = CGSize(width: 720, height: 560)
            }
        }
        #endif
    }

    private var hidesContent: Bool {
        #if targetEnvironment(macCatalyst)
        // A Mac window is inactive whenever another app is in front, which is when people paste passwords
        scenePhase == .background
        #else
        scenePhase != .active
        #endif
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
