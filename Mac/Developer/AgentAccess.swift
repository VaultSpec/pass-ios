import AppKit
import LocalAuthentication
import Observation
import PassCore
import Security

/// Agent access: the grants you've given, the approvals in force, and the activity log. Answers `vsp mcp`.
///
/// Grants live in the data protection Keychain, which only apps signed by this team can write: a file or a
/// preference could be edited by the very agent it limits. Changing them asks for Touch ID.
@Observable
final class AgentAccess {
    private(set) var state = AgentState()
    private(set) var events: [AgentEvent] = []
    /// Set when grants can't be kept in the Keychain: they're then gone when Pass quits.
    private(set) var storageError: String?
    /// The programs that started the agents connected now. What they run in a terminal isn't you typing.
    @ObservationIgnored private(set) var processes: [UUID: pid_t] = [:]
    /// Agents connected now.
    private(set) var connected: [UUID: AgentClient] = [:]

    static let maxEvents = 500

    @ObservationIgnored private weak var store: PassStore?
    @ObservationIgnored private var approvals = AgentApprovals()
    /// Prompts show one at a time, whichever agent asks.
    @ObservationIgnored private var lastPrompt: Task<Void, Never>?
    /// Locked, and unlocked again: an approval asked for before doesn't count after.
    @ObservationIgnored private var lockCount = 0
    /// The account the grants belong to.
    @ObservationIgnored private var loadedFor: String?

    func attach(_ store: PassStore) {
        self.store = store
        load()
    }

    /// Demo vaults keep everything in memory, so they never touch your real grants.
    private var persists: Bool { store?.isDemo == false }

    // MARK: Storage

    private func load() {
        guard persists else { return }
        events = EncryptedLog.read("agent-activity") ?? []
        if let data = Keychain.read(.agentState), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            state = saved.state
            loadedFor = saved.account
        }
    }

    /// Grants name vaults of one account: another account starts with none.
    private struct Saved: Codable { var account: String; var state: AgentState }

    /// Only while unlocked: before that the account, or the saved grants, may not be known, and must not be replaced.
    private func save() {
        guard persists, let store, store.phase == .unlocked, !store.email.isEmpty else { return }
        do {
            try Keychain.save(try JSONEncoder().encode(Saved(account: store.email, state: state)), as: .agentState)
            loadedFor = store.email
            storageError = nil
        } catch {
            storageError = "Access can't be saved, so it lasts until Pass quits: \(error.localizedDescription)"
        }
    }

    func phaseChanged() {
        guard let store else { return }
        if store.phase != .unlocked {
            approvals.endAll()
            lockCount += 1
        } else {
            // The Keychain can be unreadable at launch; by now it isn't.
            if state.grants.isEmpty { load() }
            checkAccount()
        }
        if case .welcome = store.phase {
            state = AgentState()
            events = []
            loadedFor = nil
        }
    }

    private func checkAccount() {
        guard persists, let store, let loadedFor, loadedFor != store.email, !store.email.isEmpty else { return }
        state = AgentState()
        events = []
        save()
        writeLog()
    }

    private func writeLog() {
        if persists { EncryptedLog.write(events, "agent-activity") }
    }

    private func log(_ client: AgentClient, _ plan: AgentPlan, allowed: Bool) {
        for target in plan.targets {
            events.insert(AgentEvent(client: client.name, action: plan.verb, item: "\(target.name) (\(target.vault))", fields: target.fields,
                                     allowed: allowed), at: 0)
        }
        if events.count > Self.maxEvents { events.removeLast(events.count - Self.maxEvents) }
        writeLog()
    }

    func clearLog() {
        events = []
        writeLog()
    }

    // MARK: Changing access (always by you)

    /// Anything that gives agents more needs Touch ID or your password; taking access away doesn't.
    private func confirm(_ reason: String) async -> Bool {
        let context = LAContext()
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    func saveGrant(_ grant: AgentGrant, name: String) async -> Bool {
        checkAccount()
        guard await confirm("let agents \(grant.write ? "read and change" : "read") “\(AgentPlan.clean(name, 60))”"),
              store?.phase == .unlocked else { return false }
        if let index = state.grants.firstIndex(where: { $0.id == grant.id }) { state.grants[index] = grant } else { state.grants.append(grant) }
        approvals.endAll()
        save()
        return true
    }

    /// Removing an item's grant can widen access when its vault has one too, so that asks.
    func remove(_ grant: AgentGrant) async {
        if grant.itemID != nil, state.grants.contains(where: { $0.itemID == nil && $0.vaultID == grant.vaultID }) {
            guard await confirm("remove this item's own rule, so its vault's access applies to it") else { return }
        }
        state.grants.removeAll { $0.id == grant.id }
        approvals.endAll()
        save()
    }

    func setDevelopment(_ vaultID: String, _ on: Bool, name: String) async {
        if on {
            guard await confirm("mark “\(AgentPlan.clean(name, 60))” as a development vault, where agents can be allowed without asking") else { return }
            state.developmentVaults.insert(vaultID)
        } else {
            state.developmentVaults.remove(vaultID)
        }
        approvals.endAll()
        save()
    }

    func endApprovals() { approvals.endAll(); lockCount += 1 }

    // MARK: Requests

    /// `agentHello`: works out who started this vsp.
    func connect(_ peer: ControlPeer) {
        let client = Self.client(of: peer)
        connected[peer.connection] = client
        // `vsp mcp` typed into a terminal doesn't make the terminal an agent.
        if let process = Self.process(of: peer), !Self.isTerminal(process) { processes[peer.connection] = process.pid }
        if !state.clients.contains(client) {
            state.clients.removeAll { $0.key == client.key }
            state.clients.append(client)
            if state.clients.count > 50 { state.clients.removeFirst(state.clients.count - 50) }
            save()
        }
    }

    func disconnect(_ connection: UUID) {
        connected[connection] = nil
        processes[connection] = nil
        approvals.end(connection)
    }

    func answer(_ request: Control.Request, _ peer: ControlPeer) async throws -> Control.Result {
        guard let store, let client = connected[peer.connection] else { throw Control.Failure(.notAllowed, "Say hello first.") }
        switch store.phase {
        case .unlocked: break
        case .locked: try await unlock(peer, client)
        default: throw Control.Failure(.signedOut, "VaultSpec Pass isn't signed in on this Mac.")
        }
        checkAccount()
        let params = request.params
        let plan = try data(client).plan(request.method, params)
        if !plan.free { try await approve(plan, client, peer, params) }
        // The vault or the rules may have changed while you were deciding: what runs must be what you saw.
        let agent = data(client)
        guard store.phase == .unlocked, try agent.plan(request.method, params) == plan else {
            throw Control.Failure(.failed, "The item or its access changed meanwhile. Try again.")
        }
        let everything = ControlData(vaults: store.vaults, items: store.items)
        switch try agent.perform(request.method, params, everything: everything) {
        case .result(var result):
            // A path or a command is vsp's business; the app sends only what was approved.
            result.status = nil
            for item in everything.handedOver(params, result) { store.report(.used, item) }
            return result
        case .save(let existing, let vaultID, let payload, var result):
            let saved = try await store.save(payload, existing: existing, vaultID: vaultID)
            let row = ControlData(vaults: store.vaults, items: store.items).rowOf(saved)
            // Only its name: the other values weren't asked for.
            result.item = Control.ItemDetail(row: row, fields: [], variables: nil, urls: [])
            return result
        }
    }

    private func data(_ client: AgentClient) -> AgentData {
        AgentData(state: state, client: client, data: ControlData(vaults: store?.vaults ?? [], items: store?.items ?? []))
    }

    /// Unlocking lets Pass look; it isn't an approval of what the agent asked for.
    private func unlock(_ peer: ControlPeer, _ client: AgentClient) async throws {
        guard let store else { return }
        guard !state.grants.isEmpty else { throw Control.Failure(.notFound, "Nothing is shared with agents.") }
        try await inTurn {
            if store.phase == .unlocked { return }
            guard !self.approvals.blocked(peer.connection) else { throw Self.refused }
            let reason = "unlock, so \(AgentPlan.clean(client.name, 40)) can ask for what you've shared with agents"
            guard store.biometricsEnabled, (try? await store.unlockWithBiometrics(reason: reason)) != nil, store.phase == .unlocked else {
                self.approvals.denied(peer.connection)
                throw Control.Failure(.locked, "VaultSpec Pass is locked. Ask the user to unlock it, then try again.")
            }
        }
    }

    private static let refused = Control.Failure(.denied, "The user refused several requests, so Pass won't ask again for this connection. Tell the user what you need.")

    private func approve(_ plan: AgentPlan, _ client: AgentClient, _ peer: ControlPeer, _ params: Control.Params) async throws {
        func covered() -> Bool {
            !plan.alwaysAsks && plan.targets.allSatisfy { target in
                approvals.covers(.init(target: target.key, write: plan.write), target.approval, client: client, connection: peer.connection)
            }
        }
        try await inTurn {
            if covered() { self.log(client, plan, allowed: true); return }
            guard !self.approvals.blocked(peer.connection) else { throw Self.refused }
            let before = self.lockCount
            let allowed = await self.ask(plan.prompt(client: client, reason: params.agent?.reason, detail: params.agent?.detail))
            // Locked, signed out or gone while the prompt was up: the answer no longer counts.
            let current = allowed && before == self.lockCount && self.store?.phase == .unlocked && self.connected[peer.connection] != nil
            self.log(client, plan, allowed: current)
            guard current else {
                if !allowed { self.approvals.denied(peer.connection) }
                throw Control.Failure(.denied, "Not approved.")
            }
            if !plan.alwaysAsks {
                for target in plan.targets {
                    self.approvals.record(.init(target: target.key, write: plan.write), target.approval, client: client, connection: peer.connection)
                }
            }
        }
    }

    private func ask(_ text: String) async -> Bool {
        #if DEBUG
        // Automated checks against the demo vault only; never compiled into a release.
        if store?.isDemo == true, ProcessInfo.processInfo.arguments.contains("-approveDemoAgents") { return true }
        #endif
        let context = LAContext()
        context.localizedCancelTitle = "Deny"
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: text)) ?? false
    }

    private func inTurn(_ work: @escaping () async throws -> Void) async throws {
        let previous = lastPrompt
        let task = Task { () -> Swift.Result<Void, any Error> in
            await previous?.value
            do { try await work(); return .success(()) } catch { return .failure(error) }
        }
        lastPrompt = Task { _ = await task.value }
        try await task.value.get()
    }

    // MARK: Who is asking

    /// The first program above vsp that isn't a shell, and who signed it. This names the app honestly; it isn't
    /// what keeps a hostile program out, since that could drive an allowed app. Your approval is.
    static func client(of peer: ControlPeer) -> AgentClient {
        process(of: peer).map(describe) ?? AgentClient(key: "unknown", name: "An unknown app", verified: false, detail: "")
    }

    private static func process(of peer: ControlPeer) -> ControlPeer.Ancestor? {
        peer.ancestors.first { !["sh", "bash", "zsh", "fish", "login", "env"].contains($0.name) }
    }

    /// The connected agent among these programs.
    func name(amongst ancestors: [ControlPeer.Ancestor]) -> String? {
        processes.first { entry in ancestors.contains { $0.pid == entry.value } }.flatMap { connected[$0.key]?.name }
    }

    private static func isTerminal(_ process: ControlPeer.Ancestor) -> Bool {
        let names = ["Terminal", "iTerm", "iTerm2", "Ghostty", "kitty", "WezTerm", "Alacritty", "Warp"]
        return names.contains { process.path?.contains("/\($0).app/") == true } || ["tmux", "screen"].contains(process.name)
    }

    private static func describe(_ process: ControlPeer.Ancestor) -> AgentClient {
        let path = process.path ?? process.name
        let bundle = path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
        let name = bundle.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? process.name
        // An interpreter's signature says nothing about the script it's running.
        let interpreters = ["node", "python", "ruby", "deno", "bun", "java", "perl", "osascript"]
        let isInterpreter = interpreters.contains { (path as NSString).lastPathComponent.lowercased().hasPrefix($0) }
        if !isInterpreter, let (team, identifier) = signature(process.pid) {
            return AgentClient(key: "\(team)/\(identifier)", name: name, verified: true, detail: "\(identifier) · signed by team \(team)")
        }
        return AgentClient(key: "path:\(path)", name: name, verified: false, detail: path)
    }

    private static func signature(_ pid: pid_t) -> (team: String, identifier: String)? {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary, [], &code) == errSecSuccess,
              let code else { return nil }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any], let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
              let identifier = dict[kSecCodeInfoIdentifier as String] as? String else { return nil }
        return (team, identifier)
    }

    #if DEBUG
    /// The demo vault, shared for automated checks: "-approveDemoAgents" with "-demo" only.
    func shareDemoForTesting() {
        guard let store, store.isDemo, ProcessInfo.processInfo.arguments.contains("-approveDemoAgents") else { return }
        state.grants = store.vaults.prefix(1).map { AgentGrant(vaultID: $0.id, write: true) }
    }
    #endif
}
