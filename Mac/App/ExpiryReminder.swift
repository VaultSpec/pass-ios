import Foundation
import Observation
import PassCore
import UserNotifications

/// A daily notification when credentials are about to expire: off until you turn it on, and it says how many,
/// never which, since it shows on the lock screen.
@Observable
final class ExpiryReminder {
    static let enabledKey = "mac.expiryReminders"
    private static let lastKey = "mac.expiryReminders.last"
    private(set) var error: String?
    @ObservationIgnored private weak var store: PassStore?
    @ObservationIgnored private var timer: Timer?

    func attach(_ store: PassStore) {
        self.store = store
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    var enabled: Bool {
        access(keyPath: \.enabled)
        return Shared.defaults.bool(forKey: Self.enabledKey)
    }

    func set(_ on: Bool) async {
        error = nil
        if on {
            let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
            guard allowed else { error = "Allow notifications for VaultSpec Pass in System Settings first."; return }
        }
        withMutation(keyPath: \.enabled) { Shared.defaults.set(on, forKey: Self.enabledKey) }
        if on { check() }
    }

    private func check() {
        guard enabled, let store, store.phase == .unlocked, !store.isDemo else { return }
        if let last = Shared.defaults.object(forKey: Self.lastKey) as? Date, Calendar.current.isDateInToday(last) { return }
        let count = VaultHealth(store.items, within: 14).expiring.count
        guard count > 0 else { return }
        Shared.defaults.set(Date.now, forKey: Self.lastKey)
        let content = UNMutableNotificationContent()
        content.title = "Credentials need renewing"
        content.body = count == 1 ? "1 credential has expired or will within 14 days." : "\(count) credentials have expired or will within 14 days."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "expiry", content: content, trigger: nil))
    }
}
