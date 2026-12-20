import AppKit
import Observation
import PassCore

/// Light, dark, or whatever macOS is set to. Applied to the whole app, so the menu bar window and panels follow it too.
enum MacAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    @MainActor static func apply(_ raw: String? = Shared.defaults.string(forKey: MacPrefs.appearanceKey)) {
        switch MacAppearance(rawValue: raw ?? "") ?? .system {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Mac preferences, in the shared group so the SSH agent and CLI (M2, M3) follow the same rules.
enum MacPrefs {
    static let autoLockKey = "mac.autoLockMinutes"
    static let lockOnSleepKey = "mac.lockOnSleep"
    static let clipboardKey = "mac.clearClipboardSeconds"
    static let menuBarKey = "mac.showInMenuBar"
    static let appearanceKey = "mac.appearance"

    /// Minutes of inactivity before locking; 0 = never.
    static let autoLockChoices = [1, 5, 10, 30, 60, 240, 0]
    static let clipboardChoices = [30, 60, 90, 180, 0]

    static func autoLockLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: "Never"
        case 60: "1 hour"
        case 240: "4 hours"
        default: "\(minutes) minute\(minutes == 1 ? "" : "s")"
        }
    }

    static func clipboardLabel(_ seconds: Int) -> String {
        switch seconds {
        case 0: "Never"
        case 180: "3 minutes"
        default: "\(seconds) seconds"
        }
    }

    static var defaults: UserDefaults { Shared.defaults }
    static var autoLockMinutes: Int { defaults.object(forKey: autoLockKey) as? Int ?? 10 }
    static var lockOnSleep: Bool { defaults.object(forKey: lockOnSleepKey) as? Bool ?? true }
    /// What organisations ask for, kept by `AutoLocker` while the vault is open.
    @MainActor static var rules = OrgRules()
    @MainActor static var clearClipboardSeconds: Int {
        OrgRules.within(defaults.object(forKey: clipboardKey) as? Int ?? 90, rules.clearClipboard, never: 0)
    }
}

/// Locks the vault after a period without keyboard or mouse input, when the Mac sleeps, the screen locks
/// or the screen saver starts, and on quit.
@Observable
final class AutoLocker {
    @ObservationIgnored private weak var store: PassStore?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    func attach(_ store: PassStore) {
        guard self.store == nil else { return }
        self.store = store
        followRules()
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemEvent() }
            })
        }
        for name in ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"] {
            observers.append(distributed.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemEvent() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.store?.lock() }
        })
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIdle() }
        }
    }

    private func followRules() {
        withObservationTracking { MacPrefs.rules = store?.rules ?? OrgRules() } onChange: { [weak self] in
            Task { @MainActor in self?.followRules() }
        }
    }

    private func systemEvent() {
        if MacPrefs.lockOnSleep { store?.lock() }
    }

    /// Seconds since the last keyboard or mouse event anywhere on the Mac.
    private var idleSeconds: TimeInterval {
        let any = CGEventType(rawValue: ~0)!
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    private func checkIdle() {
        guard let store, store.phase == .unlocked else { return }
        let minutes = OrgRules.within(MacPrefs.autoLockMinutes, store.rules.autoLock, never: 0)
        guard minutes > 0 else { return }
        if idleSeconds >= Double(minutes * 60) { store.lock() }
    }
}
