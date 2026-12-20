import AppKit
import LocalAuthentication
import Observation
import PassCore

/// The SSH agent in the Mac app: serves the SSH key items of the unlocked vault on
/// `~/.vaultspec/agent.sock`, and asks for Touch ID (or the Mac password) before a key is used.
@Observable
final class SSHAgentService {
    struct Event: Identifiable, Codable {
        var id = UUID()
        let date: Date
        let keyName: String
        let client: String
        let purpose: String
        let allowed: Bool
    }

    /// An SSH key item and whether the agent can use it.
    struct KeyStatus: Identifiable {
        let id: String
        let vaultID: String
        let title: String
        let fingerprint: String
        let type: String
        let problem: String?
        /// The authorized_keys line, as the agent offers it.
        let publicKey: String
    }

    static let enabledKey = "mac.sshAgent.enabled"
    static let maxEvents = 500
    private static let logName = "ssh-activity"

    /// Short, so it fits a Unix socket path, and the same on every Mac.
    static let socketPath = URL.homeDirectory.appending(path: ".vaultspec/agent.sock").path
    static let displayPath = "~/.vaultspec/agent.sock"

    private(set) var isRunning = false
    private(set) var error: String?
    private(set) var events: [Event] = []

    @ObservationIgnored private weak var store: PassStore?
    @ObservationIgnored private var server: SSHAgentServer?
    @ObservationIgnored private var approvals = SSHApprovals()
    /// Locked since a prompt was shown: the answer doesn't count.
    @ObservationIgnored private var lockCount = 0
    /// Prompts show one at a time.
    @ObservationIgnored private var lastPrompt: Task<Void, Never>?
    /// In the Keychain, which only apps signed by this team can write: a preference could be changed by any program.
    private(set) var settings = SSHAgentSettings()
    private(set) var storageError: String?
    /// A Touch ID unlock is on screen; other connections wait for it instead of asking again.
    @ObservationIgnored private var unlocking = false

    var enabled: Bool {
        get { access(keyPath: \.enabled); return Shared.defaults.bool(forKey: Self.enabledKey) }
        set {
            withMutation(keyPath: \.enabled) { Shared.defaults.set(newValue, forKey: Self.enabledKey) }
            newValue ? start() : stop()
        }
    }

    /// A demo vault never touches your real settings or log.
    private var persists: Bool { store?.isDemo == false }
    @ObservationIgnored private var loaded = false

    private func load() {
        guard persists else { return }
        if let data = Keychain.read(.sshAgentSettings), let saved = try? JSONDecoder().decode(SSHAgentSettings.self, from: data) {
            settings = saved
            loaded = true
        }
        events = EncryptedLog.read(Self.logName) ?? []
    }

    private func phaseChanged() {
        guard let store else { return }
        if store.phase != .unlocked {
            approvals.endAll()
            lockCount += 1
        } else if !loaded {
            // The Keychain can be unreadable at launch; by now it isn't.
            load()
        }
        if case .welcome = store.phase {
            settings = SSHAgentSettings()
            events = []
            loaded = false
        }
    }

    /// Changes the settings. Anything but a stricter choice needs Touch ID or your password.
    func change(_ reason: String, stricter: Bool = false, _ edit: (inout SSHAgentSettings) -> Void) async {
        guard store?.phase == .unlocked else { return }
        if !stricter {
            let context = LAContext()
            guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true,
                  store?.phase == .unlocked else { return }
        }
        edit(&settings)
        approvals.endAll()
        lockCount += 1
        guard persists else { return }
        do {
            try Keychain.save(try JSONEncoder().encode(settings), as: .sshAgentSettings)
            loaded = true
            storageError = nil
        } catch {
            storageError = "These choices can't be saved, so they last until Pass quits: \(error.localizedDescription)"
        }
    }

    func clearLog() {
        events = []
        if persists { EncryptedLog.write(events, Self.logName) }
    }

    func attach(_ store: PassStore) {
        guard self.store == nil else { return }
        self.store = store
        load()
        watchLock()
        if enabled { start() }
    }

    /// When Pass locks, every key needs approving again. Watched here rather than in a view,
    /// because the window may be closed or hidden while the agent runs.
    private func watchLock() {
        let ref = WeakRef(self)
        withObservationTracking { _ = store?.phase } onChange: {
            Task { @MainActor in
                guard let agent = ref.value else { return }
                agent.phaseChanged()
                agent.watchLock()
            }
        }
    }

    func start() {
        guard server == nil else { return }
        // The server calls in from its own threads; requests hop to the main actor here.
        let ref = WeakRef(self)
        let server = SSHAgentServer(path: Self.socketPath) { request, client in
            await SSHAgentProtocol.respond(to: request, client: client,
                                           identities: { await ref.value?.identities() ?? [] },
                                           approve: { identity, purpose, client in
                                               await ref.value?.approve(identity, purpose, client) ?? false
                                           })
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
    }

    // MARK: Keys

    var keyStatuses: [KeyStatus] {
        guard let store else { return [] }
        return store.items.filter { $0.payload.type == .sshKey }.map { item in
            let p = item.payload
            let publicKey = p.text("public_key")
            do {
                let key = try SSHSigningKey(privateKey: p.text("private_key"), comment: p.displayTitle)
                return KeyStatus(id: item.id, vaultID: item.vaultID, title: p.displayTitle, fingerprint: key.fingerprint,
                                 type: SSHKeys.describe(key.publicKeyLine) ?? key.keyType, problem: nil,
                                 publicKey: key.publicKeyLine)
            } catch {
                return KeyStatus(id: item.id, vaultID: item.vaultID, title: p.displayTitle, fingerprint: SSHKeys.fingerprint(publicKey) ?? "",
                                 type: SSHKeys.describe(publicKey) ?? "", problem: error.localizedDescription,
                                 publicKey: publicKey)
            }
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The usable keys. If Pass is locked it asks for Touch ID; failing that, the window comes
    /// forward (even after a login launch in the background) and the agent waits up to a minute.
    private func identities() async -> [SSHAgentProtocol.Identity] {
        guard let store else { return [] }
        if store.phase != .unlocked {
            while unlocking { try? await Task.sleep(for: .milliseconds(200)) }
            if store.phase == .locked, store.biometricsEnabled {
                unlocking = true
                defer { unlocking = false }
                try? await store.unlockWithBiometrics(reason: "unlock VaultSpec Pass to use your SSH keys")
            }
            if store.phase != .unlocked {
                MainWindowOpener.show()
                for _ in 0..<120 where store.phase != .unlocked { try? await Task.sleep(for: .milliseconds(500)) }
            }
            guard store.phase == .unlocked else { return [] }
        }
        return store.items.filter { $0.payload.type == .sshKey && settings.offers(item: $0.id, vault: $0.vaultID) }.compactMap { item in
            let p = item.payload
            guard let key = try? SSHSigningKey(privateKey: p.text("private_key"), comment: p.displayTitle) else { return nil }
            return .init(key: key, name: p.displayTitle, itemID: item.id)
        }
    }

    // MARK: Approval

    private func approve(_ identity: SSHAgentProtocol.Identity, _ purpose: SSHSignPurpose,
                         _ client: SSHAgentClient) async -> Bool {
        let app = SSHAgentServer.app(of: client.pid)
        let signing = client.signingFor
        let forwarded = client.isForwarded
        // One at a time, so approving the first covers the others waiting for the same key and app.
        let previous = lastPrompt
        let task = Task { () -> Bool in
            await previous?.value
            return await self.decide(identity, purpose, client, app, signing, forwarded)
        }
        lastPrompt = Task { _ = await task.value }
        let allowed = await task.value
        if allowed, let item = store?.items.first(where: { $0.id == identity.itemID }) { store?.report(.used, item) }
        return allowed
    }

    /// Whether the agent hands this key to ssh (its own switch and its vault's are on).
    func offers(_ key: KeyStatus) -> Bool { settings.offers(item: key.id, vault: key.vaultID) }

    private func offered(_ id: String) -> Bool {
        guard let store, store.phase == .unlocked, let item = store.items.first(where: { $0.id == id }) else { return false }
        return settings.offers(item: id, vault: item.vaultID)
    }

    private func decide(_ identity: SSHAgentProtocol.Identity, _ purpose: SSHSignPurpose, _ client: SSHAgentClient,
                        _ app: SSHApprovals.App, _ signing: Data?, _ forwarded: Bool) async -> Bool {
        guard offered(identity.itemID) else { return false }
        let rule = settings.approval(for: identity.itemID)
        var what = purpose.summary
        if case .login(let user) = purpose {
            let known = (try? String(contentsOf: URL.homeDirectory.appending(path: ".ssh/known_hosts"), encoding: .utf8)) ?? ""
            let host = signing.map { SSHHostKey.name(of: $0, knownHosts: known) } ?? "a server that isn't verified"
            what = "sign in to \(host) as \(AgentPlan.clean(user, 40))"
        } else {
            what = AgentPlan.clean(what, 80)
        }
        if approvals.covers(identity.itemID, app, forwarded: forwarded, running: SSHAgentServer.isRunning) {
            log(identity, what, client, app, allowed: true)
            return true
        }
        let warning = forwarded ? ". This connection was forwarded: the request may come from another computer" : ""
        let appName = AgentPlan.clean(app.name, 40)
        let reason = "let \(appName) use the SSH key “\(AgentPlan.clean(identity.name, 60))” to \(what)\(warning)"
        let before = lockCount
        let answer = await ApprovalPanel.ask(.init(
            appName: appName, appPID: app.pid, keyName: AgentPlan.clean(identity.name, 60), action: what,
            forwarded: forwarded, lasts: rule, reason: reason))
        // Locked, or the key's settings changed, while the prompt was up: the answer no longer counts.
        let allowed = answer != nil && before == lockCount && offered(identity.itemID)
        if allowed, !forwarded, let answer { approvals.record(identity.itemID, app, lasting: answer) }
        log(identity, what, client, app, allowed: allowed)
        return allowed
    }

    private func log(_ identity: SSHAgentProtocol.Identity, _ what: String, _ client: SSHAgentClient, _ app: SSHApprovals.App, allowed: Bool) {
        let who = app.name == client.name ? app.name : "\(app.name) (\(client.name))"
        events.insert(Event(date: .now, keyName: identity.name, client: who, purpose: what + (client.isForwarded ? ", forwarded" : ""),
                            allowed: allowed), at: 0)
        if events.count > Self.maxEvents { events.removeLast(events.count - Self.maxEvents) }
        if persists { EncryptedLog.write(events, Self.logName) }
    }

    // MARK: Setup

    /// ~/.ssh/config, where ssh learns to use the agent.
    static let sshConfig = SSHConfigFile(socketDisplayPath: displayPath)

    /// Asks for an SSH key once: the first time the agent is turned on, the setup assistant opens.
    static let setupShownKey = "mac.sshAgent.setupShown"
}

private nonisolated struct WeakRef: @unchecked Sendable {
    weak var value: SSHAgentService?
    init(_ value: SSHAgentService) { self.value = value }
}
