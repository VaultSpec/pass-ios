import Foundation
import Testing
@testable import PassCore

/// The app and its AutoFill extension take turns with what they share. pass-core tests the session itself
/// (refresh tokens swapped once, under the lock both processes take).
struct SharedLockTests {
    nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.withLock { n } }
        func add() { lock.withLock { n += 1 } }
    }

    @Test func theSharedLockLetsSeveralWaitersThroughInTurn() async throws {
        let entered = Counter(), left = Counter(), overlaps = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    try await Shared.withLock("test-lock") {
                        entered.add()
                        if entered.value - left.value > 1 { overlaps.add() }
                        try await Task.sleep(for: .milliseconds(5))
                        left.add()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(overlaps.value == 0)
        #expect(entered.value == 32)
    }
}
