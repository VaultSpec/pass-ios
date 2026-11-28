import AppKit
import Observation
import ServiceManagement
import SwiftUI

/// "Open at login": registers the app itself as a login item. A login launch starts in the
/// background (menu bar and SSH agent only), so the window doesn't appear every time the Mac starts.
@Observable
final class LoginItem {
    private(set) var status: SMAppService.Status = SMAppService.mainApp.status
    private(set) var error: String?

    var isEnabled: Bool { status == .enabled || status == .requiresApproval }
    /// Registered, but switched off in System Settings ▸ General ▸ Login Items.
    var needsApproval: Bool { status == .requiresApproval }

    func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        refresh()
    }

    func refresh() { status = SMAppService.mainApp.status }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// Whether this launch should stay in the background: `-background`, or Pass is a login item
    /// and started within two minutes of this user logging in at the console. Known before any
    /// window is made, unlike the launch's Apple event.
    static let backgroundLaunch: Bool = {
        if ProcessInfo.processInfo.arguments.contains("-background") { return true }
        guard SMAppService.mainApp.status == .enabled, let login = consoleLoginDate() else { return false }
        return Date.now.timeIntervalSince(login) < 120
    }()

    private static func consoleLoginDate() -> Date? {
        let user = NSUserName()
        var latest: Date?
        setutxent()
        defer { endutxent() }
        while let entry = getutxent() {
            var e = entry.pointee
            guard e.ut_type == USER_PROCESS else { continue }
            let name = withUnsafeBytes(of: &e.ut_user) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let line = withUnsafeBytes(of: &e.ut_line) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard name == user, line == "console" else { continue }
            let date = Date(timeIntervalSince1970: TimeInterval(e.ut_tv.tv_sec))
            if latest.map({ date > $0 }) ?? true { latest = date }
        }
        return latest
    }
}

/// Brings the main window forward from anywhere: the menu bar, the SSH agent, the Dock.
enum MainWindowOpener {
    static let id = "main"
    /// Captured from a SwiftUI view, to recreate the window after it was closed.
    static var openWindow: OpenWindowAction?

    static var window: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue == id } }

    static func show() {
        NSApp.activate()
        if let window {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: id)
        }
    }
}

/// Records the openWindow action of whichever view sees it first.
struct CapturesOpenWindow: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear { MainWindowOpener.openWindow = openWindow }
    }
}

