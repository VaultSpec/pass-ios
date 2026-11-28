import AppKit
import LocalAuthentication
import Observation
import PassCore

/// The SSH agent in the Mac app: serves the SSH key items of the unlocked vault on
/// `~/.vaultspec/agent.sock`, and asks for Touch ID (or the Mac password) before a key is used.
@Observable
final class SSHAgentService {
    enum Approval: String, CaseIterable, Identifiable {
        /// Once per key and app, until Pass locks.
        case untilLocked
        case everyTime
        var id: String { rawValue }
        var label: String {
            switch self {
            case .untilLocked: "Once for each app, until Pass locks"
            case .everyTime: "Every time a key is used"
            }
        }
    }

    struct Event: Identifiable {
        let id = UUID()
        let date: Date
        let keyName: String
        let client: String
        let purpose: String
        let allowed: Bool
    }

    /// An SSH key item and whether the agent can use it.
    struct KeyStatus: Identifiable {
        let id: String
        let title: String
        let fingerprint: String
        let type: String
        let problem: String?
    }

    static let enabledKey = "mac.sshAgent.enabled"
    static let approvalKey = "mac.sshAgent.approval"

    /// Short, so it fits a Unix socket path, and the same on every Mac.
    static let socketPath = URL.homeDirectory.appending(path: ".vaultspec/agent.sock").path
    static let displayPath = "~/.vaultspec/agent.sock"

    private(set) var isRunning = false
    private(set) var error: String?
    private(set) var events: [Event] = []

    @ObservationIgnored private weak var store: PassStore?
    @ObservationIgnored private var server: SSHAgentServer?
    /// "itemID|client" pairs approved since Pass last unlocked.
    @ObservationIgnored private var approved: Set<String> = []
    /// A Touch ID unlock is on screen; other connections wait for it instead of asking again.
    @ObservationIgnored private var unlocking = false

    var enabled: Bool {
        get { access(keyPath: \.enabled); return Shared.defaults.bool(forKey: Self.enabledKey) }
        set {
            withMutation(keyPath: \.enabled) { Shared.defaults.set(newValue, forKey: Self.enabledKey) }
            newValue ? start() : stop()
        }
    }

    var approval: Approval {
        get {
            access(keyPath: \.approval)
            return Shared.defaults.string(forKey: Self.approvalKey).flatMap(Approval.init(rawValue:)) ?? .untilLocked
        }
        set { withMutation(keyPath: \.approval) { Shared.defaults.set(newValue.rawValue, forKey: Self.approvalKey) } }
    }

    func attach(_ store: PassStore) {
        guard self.store == nil else { return }
        self.store = store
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
                if agent.store?.phase != .unlocked { agent.approved.removeAll() }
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
                return KeyStatus(id: item.id, title: p.displayTitle, fingerprint: key.fingerprint,
                                 type: SSHKeys.describe(key.publicKeyLine) ?? key.keyType, problem: nil)
            } catch {
                return KeyStatus(id: item.id, title: p.displayTitle, fingerprint: SSHKeys.fingerprint(publicKey) ?? "",
                                 type: SSHKeys.describe(publicKey) ?? "", problem: error.localizedDescription)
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
        return store.items.filter { $0.payload.type == .sshKey }.compactMap { item in
            let p = item.payload
            guard let key = try? SSHSigningKey(privateKey: p.text("private_key"), comment: p.displayTitle) else { return nil }
            return .init(key: key, name: p.displayTitle, itemID: item.id)
        }
    }

    // MARK: Approval

    private func approve(_ identity: SSHAgentProtocol.Identity, _ purpose: SSHSignPurpose,
                         _ client: SSHAgentClient) async -> Bool {
        let app = client.name.components(separatedBy: " → ").first ?? client.name
        let remember = "\(identity.itemID)|\(app)"
        if approval == .untilLocked, approved.contains(remember) {
            log(identity, purpose, client, allowed: true)
            return true
        }
        let forwarded = client.isForwarded ? " over a forwarded connection" : ""
        let reason = "use the SSH key “\(identity.name)” to \(purpose.summary) for \(app)\(forwarded)"
        let context = LAContext()
        context.localizedCancelTitle = "Deny"
        let allowed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
        if allowed, approval == .untilLocked { approved.insert(remember) }
        log(identity, purpose, client, allowed: allowed)
        return allowed
    }

    private func log(_ identity: SSHAgentProtocol.Identity, _ purpose: SSHSignPurpose, _ client: SSHAgentClient, allowed: Bool) {
        events.insert(Event(date: .now, keyName: identity.name, client: client.name, purpose: purpose.summary,
                            allowed: allowed), at: 0)
        if events.count > 50 { events.removeLast(events.count - 50) }
    }

    // MARK: Setup

    static let configBlock = """
    # VaultSpec Pass SSH agent
    Host *
      IdentityAgent "\(displayPath)"
    """

    /// Whether ~/.ssh/config already sends SSH to this agent.
    static var configured: Bool {
        let path = URL.homeDirectory.appending(path: ".ssh/config")
        return ((try? String(contentsOf: path, encoding: .utf8)) ?? "").contains(".vaultspec/agent.sock")
    }

    /// Puts the block at the top of ~/.ssh/config (the first matching IdentityAgent wins), keeping a backup.
    static func addToSSHConfig() throws {
        let fm = FileManager.default
        let folder = URL.homeDirectory.appending(path: ".ssh", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = folder.appending(path: "config")
        let existing = (try? String(contentsOf: path, encoding: .utf8)) ?? ""
        guard !existing.contains(".vaultspec/agent.sock") else { return }
        if !existing.isEmpty {
            let backup = folder.appending(path: "config.before-vaultspec")
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: path, to: backup)
        }
        try (configBlock + "\n\n" + existing).write(to: path, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }
}

private nonisolated struct WeakRef: @unchecked Sendable {
    weak var value: SSHAgentService?
    init(_ value: SSHAgentService) { self.value = value }
}
