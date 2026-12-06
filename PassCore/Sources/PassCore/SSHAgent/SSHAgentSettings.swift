#if os(macOS)
import Foundation

/// How long approving a key for an app lasts.
public nonisolated enum SSHApproval: Codable, Sendable, Hashable {
    case everyTime
    case minutes(Int)
    /// Until the app that asked quits.
    case untilAppQuits
    case untilLocked
}

/// What you've decided about the SSH agent's keys.
public nonisolated struct SSHAgentSettings: Codable, Sendable, Equatable {
    public struct Key: Codable, Sendable, Equatable {
        public var off = false
        /// nil: as for every other key.
        public var approval: SSHApproval?
        public init(off: Bool = false, approval: SSHApproval? = nil) { self.off = off; self.approval = approval }
    }

    public var approval: SSHApproval = .untilLocked
    public var keys: [String: Key] = [:]
    /// Vaults whose keys the agent doesn't offer.
    public var hiddenVaults: Set<String> = []
    public init() {}

    public func offers(item id: String, vault: String) -> Bool { !hiddenVaults.contains(vault) && keys[id]?.off != true }
    public func approval(for id: String) -> SSHApproval { keys[id]?.approval ?? approval }
}

/// Approvals you've given, per key and app. Locking forgets them.
public nonisolated struct SSHApprovals: Sendable {
    /// The app that asked: a name alone could be another program's.
    public struct App: Hashable, Sendable {
        public let name: String
        public let pid: pid_t
        /// When it started: PIDs are reused.
        public let started: UInt64
        public init(name: String, pid: pid_t, started: UInt64) { self.name = name; self.pid = pid; self.started = started }
    }
    private struct Entry: Hashable { let item: String; let app: App }
    /// When each approval was given, and for how long: chosen in the prompt each time.
    private var given: [Entry: (date: Date, lasts: SSHApproval)] = [:]
    public init() {}

    /// Forwarded connections always ask: what's asking is on another computer.
    public func covers(_ item: String, _ app: App, forwarded: Bool, now: Date = .now, running: (App) -> Bool) -> Bool {
        guard !forwarded, let grant = given[Entry(item: item, app: app)], grant.lasts != .everyTime, running(app) else { return false }
        if case .minutes(let n) = grant.lasts { return now >= grant.date && now < grant.date.addingTimeInterval(Double(n) * 60) }
        return true
    }

    public mutating func record(_ item: String, _ app: App, lasting: SSHApproval, now: Date = .now) {
        if lasting == .everyTime { given[Entry(item: item, app: app)] = nil; return }
        given[Entry(item: item, app: app)] = (now, lasting)
    }
    public mutating func endAll() { given = [:] }
}

public nonisolated extension SSHAgentServer {
    /// The app behind a client: the coding agent if one is above it, or else the outermost program, like Terminal.
    /// An agent's approvals are its own, not those of the terminal it runs in.
    static func app(of pid: pid_t) -> SSHApprovals.App {
        app(in: ControlPeer.chain(from: pid), responsible: responsiblePath)
    }

    /// `responsible` gives the path of the app macOS holds responsible for a process (the app that launched a
    /// helper or a background program), so a bare program like node is named with the app it runs for.
    static func app(in chain: [ControlPeer.Ancestor], responsible: (pid_t) -> String? = { _ in nil }) -> SSHApprovals.App {
        let plumbing: Set<String> = ["login", "launchd", "sshd", "tmux", "screen"]
        let chosen = chain.last { ControlPeer.agent(in: [$0]) != nil } ?? chain.last { !plumbing.contains($0.name) }
        guard let chosen else { return SSHApprovals.App(name: "Unknown app", pid: 0, started: 0) }
        var name = ControlPeer.agent(in: [chosen]) ?? chosen.name
        if ControlPeer.agent(in: [chosen]) == nil, appName(chosen.path) == nil,
           let owner = appName(responsible(chosen.pid)), owner != name {
            name = "\(name) (\(owner))"
        }
        return SSHApprovals.App(name: name, pid: chosen.pid, started: started(chosen.pid))
    }

    /// The outermost app bundle in a path: "Visual Studio Code" for …/Visual Studio Code.app/…/Code Helper.app/….
    static func appName(_ path: String?) -> String? {
        guard let path else { return nil }
        return path.split(separator: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
    }

    /// The executable of the process macOS holds responsible for `pid`, if it's another one.
    static func responsiblePath(_ pid: pid_t) -> String? {
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        let owner = unsafeBitCast(symbol, to: Responsible.self)(pid)
        guard owner > 0, owner != pid else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(owner, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Microseconds since 1970, or 0.
    static func started(_ pid: pid_t) -> UInt64 {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        let t = info.kp_proc.p_un.__p_starttime
        return UInt64(t.tv_sec) * 1_000_000 + UInt64(t.tv_usec)
    }

    static func isRunning(_ app: SSHApprovals.App) -> Bool { app.started != 0 && started(app.pid) == app.started }
}
#endif
