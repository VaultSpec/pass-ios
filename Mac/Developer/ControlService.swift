import AppKit
import LocalAuthentication
import Observation
import PassCore
import Security

/// The app's end of `vsp`: answers the command line on `~/.vaultspec/control.sock`. Only the vsp inside
/// this app's bundle may connect, and each terminal session is approved with Touch ID (or the Mac password)
/// for 10 minutes.
@Observable
final class ControlService {
    struct Event: Identifiable {
        let id = UUID()
        let date: Date
        let command: String
        let terminal: String
        let allowed: Bool
    }

    static let enabledKey = "mac.control.enabled"
    static let displayPath = "~/.vaultspec/control.sock"
    static let sessionLength: TimeInterval = 10 * 60

    private(set) var isRunning = false
    private(set) var error: String?
    private(set) var events: [Event] = []
    /// Approved terminal sessions and when each ends.
    private(set) var sessions: [ControlPeer.Session: Date] = [:]

    /// What `vsp mcp` may see and do.
    let agents = AgentAccess()
    /// The browser extension, through vsp as its native-messaging host.
    let browser = BrowserService()

    @ObservationIgnored private weak var store: PassStore?
    /// What each connection is (a terminal's, an agent's or a browser's), which decides what it may ask.
    @ObservationIgnored private var connections = Control.Connections()
    @ObservationIgnored private var server: ControlServer?
    /// Approved connections of coding agents and other programs a terminal's approval doesn't cover.
    @ObservationIgnored private var approvedConnections: Set<UUID> = []
    /// Locked since a prompt was shown: the answer doesn't count.
    @ObservationIgnored private var lockCount = 0
    /// One approval prompt per session at a time; other requests from that session wait for it.
    @ObservationIgnored private var pending: [ControlPeer.Session: Task<Bool, Never>] = [:]

    var enabled: Bool {
        get {
            access(keyPath: \.enabled)
            return Shared.defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        }
        set {
            withMutation(keyPath: \.enabled) { Shared.defaults.set(newValue, forKey: Self.enabledKey) }
            if !newValue { endAllSessions(); lockCount += 1 }
            updateServer()
        }
    }

    func attach(_ store: PassStore) {
        guard self.store == nil else { return }
        self.store = store
        agents.attach(store)
        browser.attach(store)
        browser.enabledChanged = { [weak self] in self?.updateServer() }
        watchLock()
        updateServer()
    }

    /// The socket runs for vsp, or for browser extensions, whichever is on.
    private func updateServer() {
        enabled || browser.enabled ? start() : stop()
    }

    /// Locking ends every terminal's approval.
    private func watchLock() {
        let ref = ControlRef(self)
        withObservationTracking { _ = store?.phase } onChange: {
            Task { @MainActor in
                guard let service = ref.value else { return }
                if service.store?.phase != .unlocked { service.endAllSessions(); service.lockCount += 1 }
                service.agents.phaseChanged()
                service.watchLock()
            }
        }
    }

    func start() {
        guard server == nil else { return }
        let ref = ControlRef(self)
        let allowed = Self.allowedClient()
        let server = ControlServer(path: Control.socketPath, accept: { peer in allowed.accepts(peer) }, closed: { peer in
            let id = peer.connection
            Task { @MainActor in ref.value?.closed(id) }
        }) { request, peer in
            await ref.value?.handle(request, peer)
                ?? Control.Response(id: request.id, error: .init(.failed, "VaultSpec Pass is quitting."))
        }
        do {
            try server.start()
            self.server = server
            isRunning = true
            error = nil
        } catch {
            self.error = error.localizedDescription
            isRunning = false
        }
    }

    func stop() {
        server?.stop()
        server = nil
        isRunning = false
        endAllSessions()
        lockCount += 1
    }

    private func closed(_ connection: UUID) {
        connections.remove(connection)
        approvedConnections.remove(connection)
        agents.disconnect(connection)
    }

    func endAllSessions() {
        sessions.removeAll()
        approvedConnections.removeAll()
    }

    var activeSessions: [(session: ControlPeer.Session, until: Date)] {
        sessions.filter { $0.value > .now }.map { ($0.key, $0.value) }.sorted { $0.until > $1.until }
    }

    // MARK: Requests

    private func handle(_ request: Control.Request, _ peer: ControlPeer) async -> Control.Response {
        do {
            return Control.Response(id: request.id, result: try await answer(request, peer))
        } catch let failure as Control.Failure {
            return Control.Response(id: request.id, error: failure)
        } catch {
            return Control.Response(id: request.id, error: .init(.failed, error.localizedDescription))
        }
    }

    private func answer(_ request: Control.Request, _ peer: ControlPeer) async throws -> Control.Result {
        guard let store else { throw Control.Failure(.failed, "VaultSpec Pass isn't ready.") }
        let params = request.params
        try connections.admit(request.method, on: peer.connection)
        if request.method.isBrowser { return try await browser.answer(request) }
        guard enabled else { throw Control.Failure(.notAllowed, "vsp is turned off in VaultSpec Pass ▸ Settings ▸ Developer.") }
        if request.method == .agentHello {
            agents.connect(peer)
            return Control.Result()
        }
        if request.method.isAgent { return try await agents.answer(request, peer) }
        switch request.method {
        case .status:
            return Control.Result(status: status(peer))
        case .signout:
            if mayReuse(peer) { sessions[peer.session] = nil }
            approvedConnections.remove(peer.connection)
            return Control.Result(status: status(peer))
        default:
            break
        }

        try await approve(peer, command: params.command ?? "vsp")
        if request.method == .itemDelete {
            // Deleting asks every time, even in an approved session.
            let item = try ControlData(vaults: store.vaults, items: store.items).itemDelete(params)
            let context = LAContext()
            context.localizedCancelTitle = "Keep It"
            let reason = "delete “\(item.payload.displayTitle)” from your vault"
            let allowed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
            log(params.command ?? "vsp item delete", peer, allowed: allowed)
            guard allowed else { throw Control.Failure(.denied, "Not deleted.") }
            let row = ControlData(vaults: store.vaults, items: store.items).rowOf(item)
            try await store.delete(item)
            return Control.Result(deleted: row)
        }
        let data = ControlData(vaults: store.vaults, items: store.items)
        switch request.method {
        case .status, .signout, .signin:
            return Control.Result(status: status(peer))
        case .vaults:
            return Control.Result(vaults: data.vaultRows)
        case .items:
            return Control.Result(items: try data.itemRows(params))
        case .item, .resolve, .totp:
            let result = switch request.method {
            case .item: Control.Result(item: try data.detail(params))
            case .resolve: Control.Result(resolved: data.resolve(params.refs ?? []))
            default: Control.Result(totp: try data.totp(params))
            }
            for item in data.handedOver(params, result) { store.report(.used, item) }
            return result
        case .envSet:
            let (existing, payload) = try data.envSet(params)
            let saved = try await store.save(payload, existing: existing, vaultID: existing.vaultID)
            return Control.Result(item: try ControlData(vaults: store.vaults, items: store.items).detail(.init(item: saved.id)))
        case .envCreate, .itemCreate:
            let (vaultID, payload) = request.method == .envCreate ? try data.envCreate(params) : try data.itemCreate(params)
            let saved = try await store.save(payload, existing: nil, vaultID: vaultID)
            return Control.Result(item: try ControlData(vaults: store.vaults, items: store.items).detail(.init(item: saved.id)))
        case .itemEdit:
            let (existing, payload) = try data.itemEdit(params)
            let saved = try await store.save(payload, existing: existing, vaultID: existing.vaultID)
            return Control.Result(item: try ControlData(vaults: store.vaults, items: store.items).detail(.init(item: saved.id)))
        case .itemDelete:
            throw Control.Failure(.failed, "Unreachable.")
        case .sshKeys:
            return Control.Result(sshKeys: data.sshKeys)
        default:
            throw Control.Failure(.notAllowed, "That isn't allowed on this connection.")
        }
    }

    private func status(_ peer: ControlPeer) -> Control.Status {
        let signedIn = store.map { $0.phase == .locked || $0.phase == .unlocked } ?? false
        let until = mayReuse(peer) ? sessions[peer.session].flatMap { $0 > .now ? $0 : nil } : nil
        return Control.Status(signedIn: signedIn, unlocked: store?.phase == .unlocked,
                              email: signedIn ? store?.email : nil, sessionExpires: until)
    }

    // MARK: Approval

    /// Approves this terminal session, unlocking first if needed. Unlocking with Touch ID for this request
    /// counts as the approval, so there's one prompt, not two.
    private func approve(_ peer: ControlPeer, command: String) async throws {
        guard let store else { throw Control.Failure(.failed, "VaultSpec Pass isn't ready.") }
        switch store.phase {
        case .locked, .unlocked: break
        default: throw Control.Failure(.signedOut, "Sign in to VaultSpec Pass on this Mac first.")
        }
        guard mayReuse(peer) else {
            if store.phase == .unlocked, approvedConnections.contains(peer.connection) { return }
            let before = lockCount
            let allowed = await ask(peer, command: command, reason: agentReason(peer, command))
            // Unlocking for this request changes the phase but doesn't lock.
            let counts = allowed && store.phase == .unlocked && before == lockCount
            log(command, peer, allowed: counts)
            guard counts else { throw Control.Failure(.denied, "Not approved.") }
            approvedConnections.insert(peer.connection)
            return
        }
        if store.phase == .unlocked, let until = sessions[peer.session], until > .now { return }

        if let running = pending[peer.session] {
            guard await running.value else { throw Control.Failure(.denied, "Not approved.") }
            return
        }
        let before = lockCount
        let terminal = peer.session.terminalName ?? "a process outside a terminal"
        let reason = "allow “\(Self.shorten(command))” in \(terminal) to use your vault for 10 minutes"
        let task = Task { let answer = await self.ask(peer, command: command, reason: reason); return answer && before == self.lockCount }
        pending[peer.session] = task
        let allowed = await task.value
        pending[peer.session] = nil
        log(command, peer, allowed: allowed)
        guard allowed else {
            if store.phase != .unlocked { throw Control.Failure(.locked, "VaultSpec Pass is locked. Unlock it and try again.") }
            throw Control.Failure(.denied, "Not approved.")
        }
        sessions[peer.session] = Date.now.addingTimeInterval(Self.sessionLength)
    }

    /// Whether this is you at your terminal, whose approval lasts 10 minutes, rather than a coding agent.
    private func mayReuse(_ peer: ControlPeer) -> Bool { peer.mayReuseApproval(agentPIDs: Set(agents.processes.values)) }

    private func agentReason(_ peer: ControlPeer, _ command: String) -> String {
        let who = ControlPeer.agent(in: peer.ancestors) ?? agents.name(amongst: peer.ancestors) ?? "a program you may not have started"
        return "let \(AgentPlan.clean(who, 40)) run “\(AgentPlan.clean(Self.shorten(command), 80))” with your vault, this once"
    }

    private func ask(_ peer: ControlPeer, command: String, reason: String) async -> Bool {
        guard let store else { return false }
        if store.phase == .locked {
            if store.biometricsEnabled, (try? await store.unlockWithBiometrics(reason: reason)) != nil,
               store.phase == .unlocked {
                return true
            }
            // No Touch ID: the window comes forward so you can unlock, and vsp waits up to a minute.
            MainWindowOpener.show()
            for _ in 0..<120 where store.phase != .unlocked { try? await Task.sleep(for: .milliseconds(500)) }
            guard store.phase == .unlocked else { return false }
        }
        let context = LAContext()
        context.localizedCancelTitle = "Deny"
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    static func shorten(_ command: String) -> String {
        command.count > 80 ? String(command.prefix(79)) + "…" : command
    }

    private func log(_ command: String, _ peer: ControlPeer, allowed: Bool) {
        events.insert(Event(date: .now, command: Self.shorten(command), terminal: peer.session.terminalName ?? peer.name,
                            allowed: allowed), at: 0)
        if events.count > 50 { events.removeLast(events.count - 50) }
    }

    // MARK: Who may connect

    /// Our own vsp: the one in this app's Contents/MacOS, signed by the same team when the app is signed.
    nonisolated struct AllowedClient: Sendable {
        let paths: Set<String>
        let teamID: String?

        func accepts(_ peer: ControlPeer) -> Bool {
            guard let path = peer.executablePath, paths.contains(Self.real(path)) else { return false }
            guard let teamID else { return true }
            guard let token = peer.auditToken else { return false }
            return Self.signedByTeam(auditToken: token, teamID: teamID)
        }

        static func real(_ path: String) -> String {
            guard let resolved = realpath(path, nil) else { return path }
            defer { free(resolved) }
            return String(cString: resolved)
        }

        static func signedByTeam(auditToken: Data, teamID: String) -> Bool {
            signed(auditToken: auditToken, requirement: "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\"")
        }

        /// Whether the process meets a code requirement, as it is now.
        static func signed(auditToken: Data, requirement text: String) -> Bool {
            var code: SecCode?
            let attributes = [kSecGuestAttributeAudit: auditToken] as CFDictionary
            guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
            return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        }
    }

    static var bundledCLI: URL { Bundle.main.bundleURL.appending(path: "Contents/MacOS/vsp") }

    static func allowedClient() -> AllowedClient {
        var paths: Set<String> = [AllowedClient.real(bundledCLI.path)]
        #if DEBUG
        // Debug builds: a vsp built with `swift build` can be allowed with -allowVSP <path>.
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-allowVSP"), index + 1 < args.count { paths.insert(AllowedClient.real(args[index + 1])) }
        #endif
        return AllowedClient(paths: paths, teamID: ownTeamID())
    }

    private static func ownTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    // MARK: Installing vsp

    enum InstallResult: Equatable { case installed(String), alreadyThere(String), failed(String) }

    /// Where `vsp` is linked from, if it's on the PATH a terminal would use.
    static var installedLink: String? {
        candidates.first { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0)) == bundledCLI.path }
    }

    private static var candidates: [String] {
        ["/opt/homebrew/bin/vsp", "/usr/local/bin/vsp", URL.homeDirectory.appending(path: ".local/bin/vsp").path]
    }

    /// Links vsp into the first folder that's writable without an administrator password.
    static func install() -> InstallResult {
        if let link = installedLink { return .alreadyThere(link) }
        guard FileManager.default.isExecutableFile(atPath: bundledCLI.path) else {
            return .failed("This copy of VaultSpec Pass doesn't include vsp.")
        }
        for link in candidates {
            let dir = (link as NSString).deletingLastPathComponent
            if link.hasPrefix(URL.homeDirectory.path) { try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
            guard FileManager.default.isWritableFile(atPath: dir) else { continue }
            if FileManager.default.fileExists(atPath: link) || (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != nil {
                continue // Something else called vsp; leave it alone.
            }
            do {
                try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: bundledCLI.path)
                return .installed(link)
            } catch { continue }
        }
        return .failed("No folder on your PATH could be written without an administrator password. Run: sudo ln -s \"\(bundledCLI.path)\" /usr/local/bin/vsp")
    }
}

private nonisolated struct ControlRef: @unchecked Sendable {
    weak var value: ControlService?
    init(_ value: ControlService) { self.value = value }
}
