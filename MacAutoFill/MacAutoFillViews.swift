import AuthenticationServices
import PassCore
import SwiftUI

/// Signed out → explain; locked → Touch ID; unlocked → whatever macOS asked for.
struct MacAutoFillRoot: View {
    @Environment(AutoFillModel.self) private var model
    @Environment(PassStore.self) private var store

    var body: some View {
        Group {
            if case .configuration = model.request {
                MacMessage(symbol: "checkmark.shield", title: "VaultSpec Pass is ready",
                           text: store.biometricsEnabled ? "Passwords, passkeys and codes from your vault now appear when you sign in."
                               : "Open VaultSpec Pass and turn on Touch ID in Settings, so AutoFill can unlock it.") {
                    Button("Done") { model.finishConfiguration() }.keyboardShortcut(.defaultAction)
                }
            } else {
                switch store.phase {
                case .unlocked:
                    switch model.request {
                    case .register(let request): MacRegisterView(request: request)
                    case .oneTimeCodes: MacPicker(codes: true, passkey: nil)
                    case .list(_, let passkey): MacPicker(codes: false, passkey: passkey)
                    case .credential(let request): ProgressView().task { model.fillTappedSuggestion(request) }
                    case .text, .configuration, nil: ProgressView()  // .text: iOS only
                    }
                case .locked: MacUnlock()
                default:
                    MacMessage(symbol: "person.crop.circle.badge.exclamationmark", title: "Sign in to VaultSpec Pass",
                               text: "Open VaultSpec Pass and sign in. Then you can fill from it.") { CancelButton() }
                }
            }
        }
        .frame(minWidth: 400, minHeight: 360)
    }
}

private struct CancelButton: View {
    @Environment(AutoFillModel.self) private var model
    var body: some View { Button("Cancel", role: .cancel) { model.cancel() }.keyboardShortcut(.cancelAction) }
}

private struct MacMessage<Actions: View>: View {
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ContentUnavailableView { Label(title, systemImage: symbol) } description: { Text(text) } actions: { actions() }
    }
}

private struct MacUnlock: View {
    @Environment(PassStore.self) private var store
    @State private var error: String?
    @State private var working = false

    var body: some View {
        if store.biometricsEnabled, store.biometryName != nil {
            MacMessage(symbol: "touchid", title: "Unlock to fill", text: error ?? store.shownEmail) {
                Button("Unlock") { unlock() }.keyboardShortcut(.defaultAction).disabled(working)
                CancelButton()
            }
            .task { unlock() }
        } else {
            MacMessage(symbol: "lock", title: "Turn on Touch ID unlock",
                       text: "AutoFill unlocks with Touch ID. Open VaultSpec Pass, go to Settings ▸ Security and turn it on.") { CancelButton() }
        }
    }

    private func unlock() {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.unlockWithBiometrics() }
            catch Keychain.KeychainError.cancelled {}
            catch Keychain.KeychainError.status(errSecItemNotFound) { error = "Open VaultSpec Pass and unlock it once, then try again." }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct MacPicker: View {
    @Environment(AutoFillModel.self) private var model
    @Environment(PassStore.self) private var store
    let codes: Bool
    let passkey: ASPasskeyCredentialRequestParameters?
    @State private var search = ""

    private func usable(_ item: Item) -> Bool {
        codes ? !item.payload.oneTimeCodes.isEmpty
            : item.payload.type == .login && !(item.payload.password.isEmpty && item.payload.username.isEmpty)
    }

    var body: some View {
        let hosts = model.hosts
        let suggested = hosts.flatMap { store.items(matching: $0) }.filter { usable($0) && $0.payload.matches(search) }
        let unique = suggested.enumerated().filter { entry in !suggested.prefix(entry.offset).contains { $0.id == entry.element.id } }.map(\.element)
        let ids = Set(unique.map(\.id))
        let others = store.items.filter { usable($0) && !ids.contains($0.id) && $0.payload.matches(search) }
        let keys = passkey.map { store.passkeys(for: $0.relyingPartyIdentifier, allowed: $0.allowedCredentials) } ?? []
        VStack(spacing: 0) {
            HStack {
                Text(codes ? "One-Time Codes" : "Passwords").font(.pass(.headline, weight: .semibold))
                if let host = hosts.first { Text(host).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                CancelButton()
            }
            .padding(12)
            TextField("Search", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 12).padding(.bottom, 8)
            List {
                if let passkey, !keys.isEmpty, search.isEmpty {
                    Section("Passkeys for \(passkey.relyingPartyIdentifier)") {
                        ForEach(keys, id: \.key.id) { entry in
                            row(entry.item, entry.key.userName.isEmpty ? "Passkey" : entry.key.userName) {
                                model.sign(with: entry.key, clientDataHash: passkey.clientDataHash)
                            }
                        }
                    }
                }
                if !unique.isEmpty { Section("Suggested") { ForEach(unique) { pick($0) } } }
                if !others.isEmpty { Section(codes ? "All codes" : "All logins") { ForEach(others) { pick($0) } } }
            }
            .overlay {
                if keys.isEmpty, unique.isEmpty, others.isEmpty { ContentUnavailableView("Nothing to Fill", systemImage: "tray") }
            }
        }
    }

    private func pick(_ item: Item) -> some View {
        row(item, item.payload.username.isEmpty ? (item.payload.urls.first.flatMap(ItemPayload.host) ?? "") : item.payload.username) {
            codes ? model.fillCode(item) : model.fill(item)
        }
    }

    private func row(_ item: Item, _ subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                ItemIcon(payload: item.payload, size: 28)
                VStack(alignment: .leading) {
                    Text(item.payload.displayTitle).lineLimit(1)
                    Text(subtitle).font(.pass(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct MacRegisterView: View {
    @Environment(AutoFillModel.self) private var model
    @Environment(PassStore.self) private var store
    let request: ASPasskeyCredentialRequest
    @State private var vaultID = ""
    @State private var working = false
    @State private var error: String?

    private var identity: ASPasskeyCredentialIdentity? { request.credentialIdentity as? ASPasskeyCredentialIdentity }
    private var rp: String { identity?.relyingPartyIdentifier ?? "" }
    private var supported: Bool { request.supportedAlgorithms.contains(.ES256) }

    var body: some View {
        let vaults = store.vaults.filter(\.canEdit)
        Form {
            Section("Save Passkey") {
                LabeledContent("Website", value: rp)
                if let user = identity?.userName, !user.isEmpty { LabeledContent("Account", value: user) }
                Picker("Vault", selection: $vaultID) { VaultOptions() }
                if let error { Text(error).foregroundStyle(.red) }
            }
            HStack {
                Spacer()
                CancelButton()
                Button("Save Passkey", action: save).keyboardShortcut(.defaultAction).disabled(working || vaultID.isEmpty || !supported)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            vaultID = vaults.first { $0.id == store.selectedVaultID }?.id ?? vaults.first?.id ?? ""
            if !supported { error = "This site doesn't accept the kind of passkey VaultSpec Pass makes." }
            else if request.excludedCredentials?.contains(where: { !store.passkeys(for: rp, allowed: [$0.credentialID]).isEmpty }) == true {
                model.fail(.matchedExcludedCredential)
            }
        }
    }

    private func save() {
        guard let identity, supported, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let result = try await store.createPasskey(rpID: rp, userName: identity.userName, userHandle: identity.userHandle, vaultID: vaultID)
                model.registered(result, rpID: rp, clientDataHash: request.clientDataHash)
            } catch { self.error = error.localizedDescription }
        }
    }
}
