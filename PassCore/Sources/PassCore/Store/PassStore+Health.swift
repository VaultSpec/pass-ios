import Foundation
import VaultSpecPassCore

/// Password Health (protocol §10), worked out by pass-core: `health` holds the report.
extension PassStore {
    /// How many credentials end within `days` (or already have), for the menu bar and the reminder.
    public func expiringCount(within days: Int) -> Int {
        _ = items.count  // so a view that shows this redraws when the items change
        guard !isDemo, phase == .unlocked, let n = try? app.expiringCount(withinDays: UInt32(max(days, 0))) else { return 0 }
        return Int(n)
    }

    /// Asks Have I Been Pwned, for this session only. Only the first five characters of each password's SHA-1 leave
    /// the device. `progress` gets 0–1, off the main thread; cancelling the task stops the check.
    public func checkBreaches(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard !isDemo else { return }
        let app = app, relay = BreachRelay(progress)
        _ = try await withTaskCancellationHandler {
            try await core { try app.checkBreaches(progress: relay) }
        } onCancel: {
            relay.stop()
        }
        guard phase == .unlocked else { return }
        health = try? app.passwordHealth(withinDays: 30)
    }
}

/// Passes the core's progress on, and tells it to stop once the task is cancelled.
private final class BreachRelay: BreachProgress, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var stopped = false

    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func stop() { lock.withLock { stopped = true } }

    func progress(done: Double) -> Bool {
        report(done)
        return !lock.withLock { stopped }
    }
}
