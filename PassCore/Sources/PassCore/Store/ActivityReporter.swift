import Foundation

/// What only the app sees happen to a work vault's item (business plan B5; api.md "Activity").
public nonisolated enum Reported: String, Sendable {
    case viewed = "item.viewed", copied = "item.copied"
    /// Filled into an app or website, used to sign in, or handed to a program you allowed.
    case used = "item.filled"
}

/// Tells organisations about them, at once: the app is often left right after copying. Doing the same thing to an item
/// again within five minutes counts once. It never holds anything up: what can't be sent goes with the next report, and
/// is lost if the app closes first. The same as the web app's lib/activity.ts.
@MainActor
final class ActivityReporter {
    private static let quiet: TimeInterval = 5 * 60, most = 200
    /// Set by the store, which has the connection.
    var send: (String, [APIClient.ReportedEvent]) async throws -> Void = { _, _ in }
    /// Replaced in tests.
    var clock: () -> Date = { Date() }
    private var waiting: [String: [APIClient.ReportedEvent]] = [:]
    private var last: [String: Date] = [:]
    private var sending: Task<Void, Never>?

    func add(_ event: APIClient.ReportedEvent, org: String) {
        if let item = event.item_id {
            let key = "\(event.type):\(item)", now = clock()
            if let before = last[key], now.timeIntervalSince(before) < Self.quiet { return }
            last[key] = now
        }
        waiting[org, default: []].append(event)
        Self.stayAwake { [weak self] in await self?.flush() }
    }

    func flush() async {
        while let sending { await sending.value }
        guard !waiting.isEmpty else { return }
        // Cleared by the task itself: whoever waits for it would otherwise find it still there, and wait for ever
        let task = Task { await sendAll(); sending = nil }
        sending = task
        await task.value
    }

    private func sendAll() async {
        let all = waiting
        waiting = [:]
        for (org, events) in all {
            do { try await send(org, Array(events.prefix(Self.most))) } catch {
                // Refused for good (no longer in the organisation, say) is dropped; anything else waits for the next one
                let status = (error as? APIClient.Failure)?.status ?? 0
                if status != 0, status < 500, status != 429 { continue }
                waiting[org] = Array((events + (waiting[org] ?? [])).suffix(Self.most))
            }
        }
    }

    func clear() {
        waiting = [:]
        last = [:]
    }

    /// Asks for a few seconds more when the app, or the AutoFill extension, is about to be put to sleep.
    private static func stayAwake(_ work: @escaping @MainActor () async -> Void) {
        #if os(iOS)
        let done = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Reporting activity") { expired in
            if expired { done.signal() } else { _ = done.wait(timeout: .now() + 10) }
        }
        Task { @MainActor in await work(); done.signal() }
        #else
        let activity = ProcessInfo.processInfo.beginActivity(options: .background, reason: "Reporting activity")
        Task { @MainActor in await work(); ProcessInfo.processInfo.endActivity(activity) }
        #endif
    }
}
