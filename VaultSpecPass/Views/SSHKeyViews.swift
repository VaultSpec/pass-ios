import SwiftUI
import UniformTypeIdentifiers
import PassCore

/// What the editor says under an SSH key's fields.
enum SSHKeyStatus: Equatable {
    case ok(String)
    case warning(String)
    case problem(String)

    /// Checks the private key and public key fields together. Nil when both are empty.
    init?(privateKey: String, publicKey: String) {
        let privateKey = privateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let publicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if privateKey.isEmpty && publicKey.isEmpty { return nil }
        if privateKey.isEmpty {
            guard SSHKeys.publicBlob(publicKey) != nil else {
                self = .problem("That isn't a public key. It should start with ssh-ed25519, ssh-rsa or ecdsa-sha2-.")
                return
            }
            self = .ok([SSHKeys.describe(publicKey) ?? "Public key", SSHKeys.fingerprint(publicKey)].compactMap { $0 }.joined(separator: " · "))
            return
        }
        let parsed: SSHKeys.Parsed
        do { parsed = try SSHKeys.parse(privateKey) } catch {
            self = .problem(error.localizedDescription)
            return
        }
        if !publicKey.isEmpty {
            switch SSHKeys.matches(parsed, publicKey: publicKey) {
            case false?: self = .problem("This public key doesn't belong to the private key."); return
            case nil where SSHKeys.publicBlob(publicKey) == nil: self = .problem("That isn't a public key."); return
            default: break
            }
        }
        if parsed.encrypted {
            self = .warning(parsed.publicKey == nil && publicKey.isEmpty
                ? "This key is encrypted. Save its passphrase below, and paste its public key, which the file doesn't include."
                : "This key is encrypted. Save its passphrase below too.")
            return
        }
        let line = publicKey.isEmpty ? parsed.publicKey ?? "" : publicKey
        self = .ok([SSHKeys.describe(keyType: parsed.keyType, bits: parsed.bits) ?? "SSH key", SSHKeys.fingerprint(line)]
            .compactMap { $0 }.joined(separator: " · "))
    }
}

struct SSHKeyStatusLine: View {
    let status: SSHKeyStatus?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let status {
            let p = PassColors.current(scheme)
            let (symbol, tint, text): (String, Color, String) = switch status {
            case .ok(let text): ("checkmark.circle.fill", p.muted, text)
            case .warning(let text): ("info.circle", p.text, text)
            case .problem(let text): ("exclamationmark.triangle.fill", Danger, text)
            }
            Label { Text(text) } icon: { Image(systemName: symbol) }
                .font(.pass(.footnote))
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.lg)
                .padding(.bottom, Space.md)
        }
    }
}

/// Picks a key type and comment, then makes the key off the main actor (RSA 4096 takes a moment).
struct GenerateSSHKeySheet: View {
    let defaultComment: String
    let onGenerated: (SSHKeys.KeyPair) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var algorithm = SSHKeys.Algorithm.ed25519

    private var hint: String {
        switch algorithm {
        case .ed25519: "Recommended. Short, fast and supported by GitHub, GitLab and OpenSSH 6.5 or later."
        case .ecdsaP256: "For servers and security policies that require NIST curves (FIPS). P-256 is the most widely supported."
        case .ecdsaP384: "For policies that require a stronger NIST curve, such as CNSA. Supported by GitHub, GitLab and OpenSSH."
        case .ecdsaP521: "The strongest NIST curve. Some services, including AWS, don't accept it."
        case .rsa2048: "For old servers and devices only. Prefer 3072 or 4096 where you can."
        case .rsa3072: "OpenSSH's default RSA size. For servers that don't accept Ed25519."
        case .rsa4096: "For older servers and devices that don't accept Ed25519."
        }
    }
    @State private var comment = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: 0) {
            HStack {
                RoundAction(symbol: "xmark", label: "Close", bordered: true) { dismiss() }
                    .disabled(working)
                VStack(spacing: 2) {
                    Text("Generate SSH Key").font(.pass(.title3, weight: .semibold)).foregroundStyle(p.text)
                    Text("Stored only in your encrypted vault").font(.pass(.caption)).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity)
                Color.clear.frame(width: ControlSize.medium, height: ControlSize.medium)
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 64)

            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    Picker("Type", selection: Binding(get: { algorithm.family }, set: { algorithm = $0.preferred })) {
                        ForEach(SSHKeys.Algorithm.Family.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if algorithm.family.sizes.count > 1 {
                        Picker(algorithm.family == .rsa ? "Bits" : "Curve", selection: $algorithm) {
                            ForEach(algorithm.family.sizes) { Text($0.size).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    Text(hint)
                        .font(.pass(.footnote)).foregroundStyle(p.muted)
                        .padding(.horizontal, Space.sm)
                    FormCard {
                        FormRow(label: "Comment", text: $comment) { EmptyView() }
                    }
                    ErrorText(message: error)
                    PrimaryButton(title: "Generate", working: working, workingTitle: "Generating…", action: generate)
                }
                .padding(Space.lg)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
        .background { Backdrop() }
        .interactiveDismissDisabled(working)
        .onAppear { comment = defaultComment }
        .presentationDetents([.medium, .large])
    }

    private func generate() {
        working = true
        error = nil
        let algorithm = algorithm, comment = comment.trimmingCharacters(in: .whitespaces)
        Task {
            defer { working = false }
            do {
                let pair = try await Task.detached(priority: .userInitiated) { try SSHKeys.generate(algorithm, comment: comment) }.value
                onGenerated(pair)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// A private key file for the system's save panel.
struct SSHKeyFile: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let wrapper = FileWrapper(regularFileWithContents: Data(text.utf8))
        wrapper.fileAttributes[FileAttributeKey.posixPermissions.rawValue] = 0o600
        return wrapper
    }
}

enum SSHKeyFileError: LocalizedError {
    case tooLarge, unreadable

    var errorDescription: String? {
        switch self {
        case .tooLarge: "That file is too large to be an SSH key."
        case .unreadable: "Couldn't open that file."
        }
    }
}

/// Reads a picked key file as text.
func readSSHKeyFile(_ url: URL) throws -> String {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    guard size <= 65_536 else { throw SSHKeyFileError.tooLarge }
    guard let data = try? Data(contentsOf: url), data.count <= 65_536 else { throw SSHKeyFileError.unreadable }
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("PuTTY-User-Key-File") { throw SSHKeys.Failure.putty }
    return text + "\n"
}
