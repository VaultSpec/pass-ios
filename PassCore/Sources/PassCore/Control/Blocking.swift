import Foundation

/// Blocking work (a socket read, waiting on a process) on a thread of its own, awaited without holding one of
/// Swift concurrency's few shared threads. Blocking those can stall everything else, including the agent or control
/// server that the blocked call is waiting for: the pool has about one thread per core.
public nonisolated enum Blocking {
    public static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread { continuation.resume(with: Result { try work() }) }
            thread.name = "VaultSpec blocking call"
            thread.start()
        }
    }
}
