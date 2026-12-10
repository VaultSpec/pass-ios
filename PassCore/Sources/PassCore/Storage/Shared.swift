import Foundation

/// What the app and its AutoFill extension share: an App Group container and preferences.
public nonisolated enum Shared {
    #if os(macOS)
    /// On the Mac the group is team-prefixed, so the app, its SSH agent and the `vsp` CLI can share it
    /// without a provisioning profile for each.
    public static let appGroup = "K5KR26N33M.com.vaultspec.pass"
    #else
    public static let appGroup = "group.com.vaultspec.pass"
    #endif

    /// The App Group container, or the app's own Application Support when the group isn't available.
    ///
    /// On the Mac, `containerURL` returns a path even when the app isn't entitled to the group (the Catalyst build,
    /// an unsigned build), and a sandboxed app can't create it, so the group is only used if it can be written.
    public static var container: URL { usableContainer }

    private static let usableContainer: URL = {
        let fm = FileManager.default
        if isDemo { return URL.applicationSupportDirectory }
        // Tests never touch the real app's files or locks
        if NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.processName.contains("testing-helper") {
            let dir = fm.temporaryDirectory.appending(path: "PassCoreTests-\(ProcessInfo.processInfo.processIdentifier)")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            // Writing a file is the real test: on an iPhone `isWritableFile` says no for the group's root even
            // though it can be written, which left the AutoFill extension unable to see the account.
            try? fm.createDirectory(at: group, withIntermediateDirectories: true)
            let probe = group.appending(path: ".writable-\(ProcessInfo.processInfo.processIdentifier)")
            if (try? Data().write(to: probe)) != nil {
                try? fm.removeItem(at: probe)
                return group
            }
        }
        return URL.applicationSupportDirectory
    }()

    /// Preferences both processes read: whether biometric unlock is on, the selected vault.
    public nonisolated(unsafe) static let defaults: UserDefaults = isDemo ? .standard : UserDefaults(suiteName: appGroup) ?? .standard

    /// Debug builds run with `-demo` keep out of the group, which a real Pass on this device also uses.
    private static var isDemo: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-demo")
        #else
        false
        #endif
    }

    /// Moves preferences the app kept in its own defaults before it had a group.
    public static func migrateDefaults(_ keys: [String]) {
        guard defaults !== UserDefaults.standard else { return }
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = UserDefaults.standard.object(forKey: key) {
                defaults.set(value, forKey: key)
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    /// Runs `body` holding a lock both processes respect, so they never refresh the session at the same time
    /// (the server ends a session when an old refresh token is reused).
    ///
    /// Callers in the same process wait their turn without touching the file, and the wait for another process
    /// happens on a thread of its own: blocking a Swift concurrency thread could stall the very task that would
    /// release the lock.
    public static func withLock<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
        await InProcessLocks.shared.acquire(name)
        let path = container.appending(path: "\(name).lock").path
        let fd = await withCheckedContinuation { (done: CheckedContinuation<Int32, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let fd = open(path, O_CREAT | O_RDWR, 0o600)
                if fd >= 0 { flock(fd, LOCK_EX) }
                done.resume(returning: fd)
            }
        }
        defer {
            if fd >= 0 { flock(fd, LOCK_UN); close(fd) }
            Task { await InProcessLocks.shared.release(name) }
        }
        return try await body()
    }
}

/// Named locks for tasks in this process, waited for without blocking a thread.
private actor InProcessLocks {
    static let shared = InProcessLocks()
    private var held: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    func acquire(_ name: String) async {
        guard held.contains(name) else { held.insert(name); return }
        await withCheckedContinuation { waiting[name, default: []].append($0) }
    }

    func release(_ name: String) {
        if var queue = waiting[name], !queue.isEmpty {
            let next = queue.removeFirst()   // the lock passes straight to the next in line
            waiting[name] = queue
            next.resume()
        } else {
            held.remove(name)
        }
    }
}
