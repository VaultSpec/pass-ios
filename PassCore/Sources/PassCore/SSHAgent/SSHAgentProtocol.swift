import Foundation

/// What a sign request is for, read from the data being signed.
public nonisolated enum SSHSignPurpose: Sendable, Equatable {
    /// Public-key authentication to a server (RFC 4252 §7), as this user.
    case login(user: String)
    /// An `ssh-keygen -Y sign` signature (SSHSIG), e.g. namespace "git" for commit signing.
    case signature(namespace: String)
    case other

    public init(_ data: Data) {
        var r = SSHKeys.Reader(data)
        if data.starts(with: Data("SSHSIG".utf8)) {
            _ = try? r.take(6)
            let namespace = (try? r.string()).map { String(decoding: $0, as: UTF8.self) } ?? ""
            self = .signature(namespace: namespace)
            return
        }
        if (try? r.string()) != nil, let kind = try? r.take(1), kind == Data([50]), let user = try? r.string() {
            self = .login(user: String(decoding: user, as: UTF8.self))
            return
        }
        self = .other
    }

    /// The SSH session a login is for.
    func sessionID(in data: Data) -> Data? {
        guard case .login = self else { return nil }
        var r = SSHKeys.Reader(data)
        return try? r.string()
    }

    /// "sign in as git", "sign a git commit": for approval prompts and the activity log.
    public var summary: String {
        switch self {
        case .login(let user): "sign in as \(user)"
        case .signature(let namespace) where namespace == "git": "sign a git commit or tag"
        case .signature(let namespace): "sign data (\(namespace))"
        case .other: "sign data"
        }
    }
}

/// One client of the agent: a process that opened the socket. `ssh` binds each connection to a host key and
/// says whether it's being forwarded (session-bind@openssh.com).
public nonisolated final class SSHAgentClient: @unchecked Sendable {
    public let pid: pid_t
    /// The process and, when useful, what started it: "ssh", "git → ssh".
    public let name: String
    private let lock = NSLock()
    private var _hostKey: Data?
    private var _forwarded = false
    private var _sessions: [Data: Data] = [:]

    public init(pid: pid_t, name: String) {
        self.pid = pid
        self.name = name
    }

    public var hostKey: Data? { lock.withLock { _hostKey } }
    public var isForwarded: Bool { lock.withLock { _forwarded } }

    /// The host whose key signed this session's ID, for a login that's for that session.
    public func host(for session: Data) -> Data? { lock.withLock { _sessions[session] } }

    /// What the signature being asked for is bound to, if anything. Set for each request.
    public var signingFor: Data? {
        get { lock.withLock { _signingFor } }
        set { lock.withLock { _signingFor = newValue } }
    }
    private var _signingFor: Data?

    func bind(hostKey: Data, session: Data? = nil, forwarded: Bool) {
        lock.withLock {
            _hostKey = hostKey
            if let session, _sessions.count < 16, _sessions[session] == nil { _sessions[session] = hostKey }
            _forwarded = _forwarded || forwarded
        }
    }
}

/// The OpenSSH agent protocol (draft-miller-ssh-agent): list keys and sign. Pass's agent is read-only:
/// keys are added and removed in the app, not with ssh-add.
public nonisolated enum SSHAgentProtocol {
    static let failure: UInt8 = 5
    static let success: UInt8 = 6
    static let requestIdentities: UInt8 = 11
    static let identitiesAnswer: UInt8 = 12
    static let signRequest: UInt8 = 13
    static let signResponse: UInt8 = 14
    static let extensionRequest: UInt8 = 27
    static let extensionFailure: UInt8 = 28

    /// A key the agent offers, and how to ask for a signature from it.
    public struct Identity: Sendable {
        public let key: SSHSigningKey
        /// Shown to ssh-add -l and in prompts: the item's title.
        public let name: String
        public let itemID: String

        public init(key: SSHSigningKey, name: String, itemID: String) {
            self.key = key
            self.name = name
            self.itemID = itemID
        }
    }

    public typealias Identities = @Sendable () async -> [Identity]
    public typealias Approve = @Sendable (Identity, SSHSignPurpose, SSHAgentClient) async -> Bool

    /// The reply to one request (without the length prefix).
    public static func respond(to request: Data, client: SSHAgentClient, identities: Identities,
                               approve: Approve) async -> Data {
        guard let type = request.first else { return Data([failure]) }
        var r = SSHKeys.Reader(request.dropFirst())
        switch type {
        case requestIdentities:
            let keys = await identities()
            var out = Data([identitiesAnswer]) + SSHKeys.uint32(UInt32(keys.count))
            for identity in keys {
                out += SSHKeys.string(identity.key.publicBlob) + SSHKeys.string(identity.name)
            }
            return out
        case signRequest:
            guard let blob = try? r.string(), let data = try? r.string() else { return Data([failure]) }
            let flags = (try? r.uint32()) ?? 0
            guard let identity = await identities().first(where: { $0.key.publicBlob == blob }) else { return Data([failure]) }
            let purpose = SSHSignPurpose(data)
            client.signingFor = purpose.sessionID(in: data).flatMap(client.host(for:))
            guard await approve(identity, purpose, client), let signature = try? identity.key.sign(data, flags: flags) else {
                return Data([failure])
            }
            return Data([signResponse]) + SSHKeys.string(signature)
        case extensionRequest:
            guard let name = try? r.string() else { return Data([failure]) }
            if String(decoding: name, as: UTF8.self) == "session-bind@openssh.com",
               let hostKey = try? r.string(), let session = try? r.string(), let signature = try? r.string() {
                let forwarded = ((try? r.take(1)) ?? Data([0])) != Data([0])
                #if os(macOS)
                let proven = SSHHostKey.verify(hostKey: hostKey, sessionID: session, signature: signature)
                #else
                let proven = false
                #endif
                client.bind(hostKey: hostKey, session: proven ? session : nil, forwarded: forwarded)
                return Data([success])
            }
            return Data([failure])
        default:
            // Adding, removing and locking keys, smartcards: not supported
            return Data([failure])
        }
    }
}
