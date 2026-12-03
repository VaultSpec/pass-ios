import AppKit
import LocalAuthentication
import Observation
import PassCore
import Security

/// The app's end of the browser extension (BrowserLink): pairing, unlocking it with Touch ID or the Mac password,
/// and telling it when Pass locks. Chrome-family browsers and Firefox come through `vsp` on the control socket
/// (ControlService passes their requests here); Safari's extension handler through a socket of its own in the
/// App Group container. Off until Settings ▸ Browser Extensions turns it on.
@Observable
final class BrowserService {
    struct Pairing: Codable, Identifiable, Equatable {
        /// The extension's X-Wing public key, base64url.
        var publicKey: String
        var browser: String
        var paired: Date
        var id: String { publicKey }
        var code: String { Data(base64URL: publicKey).map(BrowserLink.displayedCode) ?? "" }
    }

    static let enabledKey = "mac.browser.enabled"
    static let pairingsKey = "mac.browser.pairings"
    /// How long a browser_watch waits before answering with the same state.
    static let watchInterval: Duration = .seconds(25)

    private(set) var pairings: [Pairing] = BrowserService.loadPairings()
    /// The browsers that have a host manifest.
    private(set) var installedIn: [String] = []
    private(set) var error: String?
    /// Called when turned on or off: the control socket must run for vsp to reach the app.
    @ObservationIgnored var enabledChanged: () -> Void = {}

    @ObservationIgnored private weak var store: PassStore?
    @ObservationIgnored private var safariServer: ControlServer?
    /// browser_watch requests waiting for a change.
    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// Locked since a prompt was shown: the answer doesn't count.
    @ObservationIgnored private var lockCount = 0
    @ObservationIgnored private var pairingShown = false
    @ObservationIgnored var manifests = HostManifests(hostPath: ControlService.bundledCLI.path)

    var enabled: Bool {
        get {
            access(keyPath: \.enabled)
            return Shared.defaults.bool(forKey: Self.enabledKey)
        }
        set {
            withMutation(keyPath: \.enabled) { Shared.defaults.set(newValue, forKey: Self.enabledKey) }
            apply()
            enabledChanged()
        }
    }

    func attach(_ store: PassStore) {
        guard self.store == nil else { return }
        self.store = store
        watchState()
        apply()
    }

    /// Host manifests and the Safari socket while on; neither while off. Again at each launch, as the app may
    /// have moved and browsers may have been installed since.
    private func apply() {
        if enabled {
            do {
                installedIn = try manifests.install()
                error = nil
            } catch {
                installedIn = manifests.installed
                self.error = error.localizedDescription
            }
            startSafari()
        } else {
            manifests.remove()
            installedIn = []
            error = nil
            stopSafari()
        }
        wakeWatchers()
    }

    private func watchState() {
        let ref = BrowserRef(self)
        withObservationTracking { _ = (store?.phase, store?.email) } onChange: {
            Task { @MainActor in
                guard let service = ref.value else { return }
                if service.store?.phase != .unlocked { service.lockCount += 1 }
                service.wakeWatchers()
                service.watchState()
            }
        }
    }

    var state: BrowserLink.State {
        let signedIn = store.map { $0.phase == .locked || $0.phase == .unlocked } ?? false
        return BrowserLink.State(signedIn: signedIn, unlocked: store?.phase == .unlocked,
                                 email: signedIn ? store?.email.lowercased() : nil)
    }

    func pairing(_ publicKey: String?) -> Pairing? {
        guard let publicKey else { return nil }
        return pairings.first { $0.publicKey == publicKey }
    }

    func remove(_ pairing: Pairing) {
        pairings.removeAll { $0.publicKey == pairing.publicKey }
        savePairings()
        wakeWatchers()
    }

    // MARK: Requests

    func answer(_ request: Control.Request) async throws -> Control.Result {
        guard enabled else { throw Control.Failure(.disabled, "Browser extensions are turned off in VaultSpec Pass.") }
        let params = request.params.browser ?? BrowserLink.Params()
        let result: BrowserLink.Result
        switch request.method {
        case .browserHello:
            result = BrowserLink.Result(app: "VaultSpec Pass", version: Self.appVersion,
                                        paired: pairing(params.publicKey) != nil, state: state)
        case .browserStatus:
            result = BrowserLink.Result(paired: pairing(params.publicKey) != nil, state: state)
        case .browserPair:
            result = try await pair(params)
        case .browserUnlock:
            result = try await unlock(params)
        case .browserWatch:
            result = try await watch(params)
        case .browserUnpair:
            if let pairing = pairing(params.publicKey) { remove(pairing) }
            result = BrowserLink.Result()
        default:
            throw Control.Failure(.notAllowed, "That isn't allowed on this connection.")
        }
        return Control.Result(browser: result)
    }

    private func pair(_ params: BrowserLink.Params) async throws -> BrowserLink.Result {
        guard let key = BrowserLink.publicKey(params.publicKey), let text = params.publicKey else {
            throw Control.Failure(.invalid, "That isn't an extension key.")
        }
        if pairing(text) != nil { return BrowserLink.Result(paired: true) }
        guard !pairingShown else { throw Control.Failure(.declined, "Another browser is waiting to be connected.") }
        pairingShown = true
        defer { pairingShown = false }
        let browser = Self.clean(params.browser)
        let alert = NSAlert()
        alert.messageText = "Connect \(browser) to VaultSpec Pass?"
        alert.informativeText = """
            Check that \(browser) shows the same code:

            \(BrowserLink.displayedCode(key))

            Once connected, the VaultSpec Pass extension in \(browser) can ask to be unlocked with Touch ID or your Mac password.
            """
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Don't Connect")
        NSApp.activate()
        let connect = alert.runModal() == .alertFirstButtonReturn
        guard connect else { throw Control.Failure(.declined, "Not connected.") }
        guard enabled else { throw Control.Failure(.disabled, "Browser extensions are turned off in VaultSpec Pass.") }
        if pairing(text) == nil {
            pairings.append(Pairing(publicKey: text, browser: browser, paired: .now))
            savePairings()
        }
        return BrowserLink.Result(paired: true)
    }

    private func unlock(_ params: BrowserLink.Params) async throws -> BrowserLink.Result {
        guard let store else { throw Control.Failure(.failed, "VaultSpec Pass isn't ready.") }
        guard let paired = pairing(params.publicKey), let key = BrowserLink.publicKey(paired.publicKey) else {
            throw Control.Failure(.notPaired, "This browser isn't connected to VaultSpec Pass.")
        }
        guard let nonce = params.nonce, Data(base64URL: nonce)?.count == 16 else { throw Control.Failure(.invalid, "The nonce is missing.") }
        guard store.phase == .locked || store.phase == .unlocked else {
            throw Control.Failure(.notSignedIn, "Sign in to VaultSpec Pass on this Mac first.")
        }
        let email = (params.email ?? "").lowercased()
        guard email == store.email.lowercased() else {
            throw Control.Failure(.otherAccount, "VaultSpec Pass on this Mac is signed in to another account.")
        }

        let reason = "unlock VaultSpec Pass in \(paired.browser)"
        let before = lockCount
        if store.phase == .locked {
            // Unlocking the app with Touch ID for this request is the approval: one prompt, not two.
            guard store.biometricsEnabled else { throw Control.Failure(.locked, "VaultSpec Pass is locked. Unlock it and try again.") }
            do {
                try await store.unlockWithBiometrics(reason: reason)
            } catch Keychain.KeychainError.cancelled {
                throw Control.Failure(.declined, "Not unlocked.")
            } catch {
                throw Control.Failure(.locked, "VaultSpec Pass is locked. Unlock it and try again.")
            }
            guard store.phase == .unlocked else { throw Control.Failure(.locked, "VaultSpec Pass is locked. Unlock it and try again.") }
        } else {
            let context = LAContext()
            context.localizedCancelTitle = "Don't Unlock"
            let allowed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
            guard allowed else { throw Control.Failure(.declined, "Not unlocked.") }
            guard store.phase == .unlocked, lockCount == before else {
                throw Control.Failure(.locked, "VaultSpec Pass locked. Unlock it and try again.")
            }
        }
        // Still connected, and the same account, after the prompt.
        guard enabled else { throw Control.Failure(.disabled, "Browser extensions are turned off in VaultSpec Pass.") }
        guard pairing(paired.publicKey) != nil else { throw Control.Failure(.notPaired, "This browser isn't connected to VaultSpec Pass.") }
        guard email == store.email.lowercased() else { throw Control.Failure(.otherAccount, "VaultSpec Pass on this Mac is signed in to another account.") }

        let (ciphertext, sealed) = try store.sealAccountKeyForBrowser(publicKey: key, email: email, nonce: nonce)
        return BrowserLink.Result(email: email, ciphertext: ciphertext.base64URL, sealed: sealed)
    }

    /// Answers when the state differs from `since`, or after a while with the same state (vsp asks again).
    private func watch(_ params: BrowserLink.Params) async throws -> BrowserLink.Result {
        if params.publicKey != nil, pairing(params.publicKey) == nil {
            throw Control.Failure(.notPaired, "This browser isn't connected to VaultSpec Pass.")
        }
        if let since = params.since, since == state {
            let id = UUID()
            await withCheckedContinuation { continuation in
                waiters[id] = continuation
                Task { [weak self] in
                    try? await Task.sleep(for: Self.watchInterval)
                    self?.waiters.removeValue(forKey: id)?.resume()
                }
            }
            guard enabled else { throw Control.Failure(.disabled, "Browser extensions are turned off in VaultSpec Pass.") }
            if params.publicKey != nil, pairing(params.publicKey) == nil {
                throw Control.Failure(.notPaired, "This browser isn't connected to VaultSpec Pass.")
            }
        }
        return BrowserLink.Result(state: state)
    }

    private func wakeWatchers() {
        let waiting = waiters.values
        waiters.removeAll()
        for continuation in waiting { continuation.resume() }
    }

    // MARK: Safari

    static var safariSocketPath: String { Shared.container.appending(path: BrowserLink.safariSocketName).path }
    nonisolated static let safariExtensionID = "com.vaultspec.pass.mac.safari"

    private func startSafari() {
        guard safariServer == nil else { return }
        let ref = BrowserRef(self)
        let allowed = Self.safariClient()
        let server = ControlServer(path: Self.safariSocketPath, codec: .browser, accept: { allowed($0) }) { request, _ in
            await ref.value?.handle(request)
                ?? Control.Response(id: request.id, error: .init(.unavailable, "VaultSpec Pass is quitting."))
        }
        do {
            try server.start()
            safariServer = server
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func stopSafari() {
        safariServer?.stop()
        safariServer = nil
    }

    func handle(_ request: Control.Request) async -> Control.Response {
        guard request.method.isBrowser else {
            return Control.Response(id: request.id, error: .init(.notAllowed, "That isn't allowed on this connection."))
        }
        do {
            return Control.Response(id: request.id, result: try await answer(request))
        } catch let failure as Control.Failure {
            return Control.Response(id: request.id, error: failure)
        } catch {
            return Control.Response(id: request.id, error: .init(.failed, error.localizedDescription))
        }
    }

    /// Our Safari Web Extension: signed by our team with its own identifier. Unsigned builds (no team): the
    /// extension inside this app's bundle.
    static func safariClient() -> @Sendable (ControlPeer) -> Bool {
        let allowed = ControlService.allowedClient()
        let id = safariExtensionID
        let bundle = Bundle.main.bundleURL.appending(path: "Contents/PlugIns", directoryHint: .isDirectory).path + "/"
        return { peer in
            guard let path = peer.executablePath else { return false }
            guard let teamID = allowed.teamID else { return ControlService.AllowedClient.real(path).hasPrefix(bundle) }
            guard let token = peer.auditToken else { return false }
            return ControlService.AllowedClient.signed(auditToken: token, requirement:
                "identifier \"\(id)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\"")
        }
    }

    // MARK: Storage

    private static func loadPairings() -> [Pairing] {
        guard let data = Shared.defaults.data(forKey: pairingsKey) else { return [] }
        return (try? JSONDecoder().decode([Pairing].self, from: data)) ?? []
    }

    private func savePairings() {
        Shared.defaults.set(try? JSONEncoder().encode(pairings), forKey: Self.pairingsKey)
    }

    private static func clean(_ browser: String?) -> String {
        let name = AgentPlan.clean(browser ?? "", 40).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "your browser" : name
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}

private nonisolated struct BrowserRef: @unchecked Sendable {
    weak var value: BrowserService?
    init(_ value: BrowserService) { self.value = value }
}
