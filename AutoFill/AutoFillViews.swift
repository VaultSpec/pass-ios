import AuthenticationServices
import SwiftUI
import PassCore

/// Signed out → explain; locked → Face ID; unlocked → whatever iOS asked for.
struct AutoFillRoot: View {
    @Environment(AutoFillModel.self) private var model
    @Environment(PassStore.self) private var store

    var body: some View {
        ZStack {
            Backdrop()
            if case .configuration = model.request {
                ConfiguredView()
            } else {
                switch store.phase {
                case .unlocked:
                    switch model.request {
                    case .register(let request): RegisterPasskeyView(request: request)
                    case .oneTimeCodes: PickerView(mode: .codes)
                    case .list(_, let passkey): PickerView(mode: .logins(passkey))
                    case .credential(let request): ProgressView().task { model.fillTappedSuggestion(request) }
                    case .configuration, nil: ProgressView()
                    }
                case .welcome, .verifyEmail, .verifyAuthenticator, .approveSignIn, .recoveryKit, .unlockPassword:
                    MessageView(symbol: "person.crop.circle.badge.exclamationmark", title: "Sign in to VaultSpec Pass",
                                text: "Open VaultSpec Pass and sign in. Then you can fill passwords, passkeys and codes from it.")
                case .locked:
                    UnlockView()
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: store.phase)
    }
}

// MARK: - Shared pieces

private struct Header: View {
    @Environment(AutoFillModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let title: String
    var subtitle: String?

    var body: some View {
        let p = PassColors.current(scheme)
        HStack {
            RoundAction(symbol: "xmark", label: "Cancel", bordered: true) { model.cancel() }
            VStack(spacing: 2) {
                Text(title).font(.headline).foregroundStyle(p.text).lineLimit(1)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(p.muted).lineLimit(1) }
            }
            .frame(maxWidth: .infinity)
            Color.clear.frame(width: ControlSize.medium, height: ControlSize.medium)
        }
        .padding(.horizontal, Space.lg)
        .frame(height: 64)
    }
}

private struct MessageView: View {
    @Environment(AutoFillModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: 0) {
            Header(title: "VaultSpec Pass")
            Spacer()
            VStack(spacing: Space.md) {
                Image(systemName: symbol).font(.system(size: 40, weight: .semibold)).foregroundStyle(p.accentText)
                Text(title).font(.title3.weight(.semibold)).foregroundStyle(p.text).multilineTextAlignment(.center)
                Text(text).font(.subheadline).foregroundStyle(p.muted).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 360)
            .padding(Space.xl)
            Spacer()
        }
    }
}

// MARK: - Unlock

private struct UnlockView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var error: String?
    @State private var working = false

    var body: some View {
        let p = PassColors.current(scheme)
        if !store.biometricsEnabled || store.biometryName == nil {
            MessageView(symbol: store.biometrySymbol, title: "Turn on \(store.biometryName ?? "Face ID") unlock",
                        text: "AutoFill unlocks your vault with \(store.biometryName ?? "Face ID"). Open VaultSpec Pass, go to Settings and turn on Unlock with \(store.biometryName ?? "Face ID").")
        } else {
            VStack(spacing: 0) {
                Header(title: "VaultSpec Pass", subtitle: store.email)
                Spacer()
                VStack(spacing: Space.lg) {
                    LogoBadge(size: 76)
                    Text("Unlock to fill").font(.title3.weight(.semibold)).foregroundStyle(p.text)
                    ErrorText(message: error)
                    PrimaryButton(title: "Unlock with \(store.biometryName ?? "Face ID")", working: working,
                                  workingTitle: "Unlocking…", action: unlock)
                        .frame(maxWidth: 320)
                }
                .padding(Space.xl)
                Spacer()
            }
            .task { unlock() }
        }
    }

    private func unlock() {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await store.unlockWithBiometrics()
            } catch Keychain.KeychainError.cancelled {
                // Stay on this screen; the button tries again
            } catch Keychain.KeychainError.status(errSecItemNotFound) {
                error = "Open VaultSpec Pass and unlock it once, then try again."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Choosing a login, passkey or code

private struct PickerView: View {
    enum Mode {
        case logins(ASPasskeyCredentialRequestParameters?)
        case codes
    }

    @Environment(AutoFillModel.self) private var model
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let mode: Mode
    @State private var search = ""

    private var isCodes: Bool { if case .codes = mode { true } else { false } }
    private var passkeyRequest: ASPasskeyCredentialRequestParameters? { if case .logins(let r) = mode { r } else { nil } }

    private func usable(_ item: Item) -> Bool {
        isCodes ? !item.payload.oneTimeCodes.isEmpty
            : item.payload.type == .login && !(item.payload.password.isEmpty && item.payload.username.isEmpty)
    }

    var body: some View {
        let p = PassColors.current(scheme)
        let hosts = model.hosts
        let suggested = hosts.flatMap { store.items(matching: $0) }.filter(usable)
        let suggestedIDs = Set(suggested.map(\.id))
        let others = store.items.filter { usable($0) && !suggestedIDs.contains($0.id) && $0.payload.matches(search) }
        let passkeys = passkeyRequest.map { store.passkeys(for: $0.relyingPartyIdentifier, allowed: $0.allowedCredentials) } ?? []
        VStack(spacing: 0) {
            Header(title: isCodes ? "One-Time Codes" : passkeyRequest != nil ? "Sign In" : "Passwords",
                   subtitle: hosts.first)
            HStack(spacing: Space.sm) {
                Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
                TextField("Search", text: $search).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .foregroundStyle(p.text)
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 46)
            .passPill()
            .padding(.horizontal, Space.lg)
            .padding(.bottom, Space.md)

            ScrollView {
                VStack(alignment: .leading, spacing: Space.sm) {
                    if let passkeyRequest, !passkeys.isEmpty, search.isEmpty {
                        section("Passkeys for \(passkeyRequest.relyingPartyIdentifier)")
                        ForEach(passkeys, id: \.key.id) { entry in
                            row(entry.item, subtitle: entry.key.userName.isEmpty ? "Passkey" : entry.key.userName,
                                badge: "person.badge.key.fill") {
                                model.sign(with: entry.key, clientDataHash: passkeyRequest.clientDataHash)
                            }
                        }
                    }
                    let shown = suggested.filter { search.isEmpty || $0.payload.matches(search) }
                    if !shown.isEmpty {
                        section(isCodes ? "For this site" : "Suggested")
                        ForEach(shown) { item in pickRow(item) }
                    }
                    if !others.isEmpty {
                        section(isCodes ? "All codes" : "All logins")
                        ForEach(others) { item in pickRow(item) }
                    }
                    if passkeys.isEmpty && shown.isEmpty && others.isEmpty {
                        Text(search.isEmpty ? (isCodes ? "No one-time codes in your vault yet." : "No logins in your vault yet.")
                             : "Nothing matches “\(search)”.")
                            .font(.subheadline).foregroundStyle(p.muted)
                            .frame(maxWidth: .infinity).padding(.top, Space.xxl)
                    }
                }
                .padding(.horizontal, Space.lg)
                .padding(.bottom, Space.xxl)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(PassColors.current(scheme).muted)
            .padding(.leading, Space.sm).padding(.top, Space.sm)
    }

    @ViewBuilder
    private func pickRow(_ item: Item) -> some View {
        if isCodes {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let code = item.payload.oneTimeCodes.first?.code
                row(item, subtitle: code.map { OneTimeCode.formatted($0.code(at: context.date)) } ?? "", monospaced: true) {
                    model.fillCode(item)
                }
            }
        } else {
            row(item, subtitle: item.payload.username.isEmpty ? (item.payload.urls.first.flatMap(ItemPayload.host) ?? "") : item.payload.username) {
                model.fill(item)
            }
        }
    }

    private func row(_ item: Item, subtitle: String, badge: String? = nil, monospaced: Bool = false,
                     action: @escaping () -> Void) -> some View {
        let p = PassColors.current(scheme)
        return Button(action: action) {
            HStack(spacing: 14) {
                ItemIcon(payload: item.payload, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.payload.displayTitle).font(.body.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(subtitle)
                        .font(monospaced ? .system(.callout, design: .monospaced).weight(.semibold) : .caption)
                        .foregroundStyle(monospaced ? p.accentText : p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let badge { Image(systemName: badge).foregroundStyle(p.accentText) }
            }
            .padding(12)
            .passCard(radius: Radius.medium)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Saving a passkey

private struct RegisterPasskeyView: View {
    @Environment(AutoFillModel.self) private var model
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let request: ASPasskeyCredentialRequest
    @State private var vaultID = ""
    @State private var working = false
    @State private var error: String?

    private var identity: ASPasskeyCredentialIdentity? { request.credentialIdentity as? ASPasskeyCredentialIdentity }

    var body: some View {
        let p = PassColors.current(scheme)
        let vaults = store.vaults.filter(\.canEdit)
        let rp = identity?.relyingPartyIdentifier ?? ""
        let user = identity?.userName ?? ""
        VStack(spacing: 0) {
            Header(title: "Save Passkey")
            ScrollView {
                VStack(spacing: Space.lg) {
                    VStack(spacing: Space.md) {
                        ServiceIcon(queries: [rp], size: 64) { ServiceMonogram(name: rp, size: 64) }
                        Text(rp).font(.title2.weight(.bold)).foregroundStyle(p.text).multilineTextAlignment(.center)
                        if !user.isEmpty { Text(user).font(.callout).foregroundStyle(p.muted) }
                    }
                    .padding(.top, Space.lg)

                    Text("Save a passkey for this account in VaultSpec Pass. It syncs to your other devices, encrypted like everything else in your vault.")
                        .font(.subheadline).foregroundStyle(p.muted).multilineTextAlignment(.center)

                    if vaults.count > 1 {
                        FormCard {
                            Picker("Vault", selection: $vaultID) {
                                ForEach(vaults) { v in Text(v.name).tag(v.id) }
                            }
                            .tint(p.text)
                            .padding(.horizontal, Space.lg)
                            .padding(.vertical, Space.sm)
                        }
                    }
                    ErrorText(message: error)
                    PrimaryButton(title: "Save Passkey", working: working, workingTitle: "Saving…", enabled: !vaultID.isEmpty) {
                        save(rp: rp, user: user)
                    }
                }
                .padding(Space.lg)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear {
            vaultID = store.selectedVaultID.flatMap { id in vaults.first { $0.id == id }?.id } ?? vaults.first?.id ?? ""
            check(rp: rp)
        }
    }

    /// Requests VaultSpec can't satisfy are declined before the user does anything.
    private func check(rp: String) {
        if !request.supportedAlgorithms.contains(.ES256) {
            error = "This site doesn't accept the kind of passkey VaultSpec Pass makes."
        } else if request.excludedCredentials?.contains(where: { excluded in
            !store.passkeys(for: rp, allowed: [excluded.credentialID]).isEmpty
        }) == true {
            model.fail(.matchedExcludedCredential)
        }
    }

    private func save(rp: String, user: String) {
        guard let identity, request.supportedAlgorithms.contains(.ES256), !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let result = try await store.createPasskey(rpID: rp, userName: user, userHandle: identity.userHandle, vaultID: vaultID)
                model.registered(result, rpID: rp, clientDataHash: request.clientDataHash)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Turned on in Settings

private struct ConfiguredView: View {
    @Environment(AutoFillModel.self) private var model
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: Space.lg) {
            Spacer()
            LogoBadge(size: 80)
            Text("VaultSpec Pass is ready").font(.title2.weight(.bold)).foregroundStyle(p.text)
            Text(store.biometricsEnabled
                 ? "Passwords, passkeys and one-time codes from your vault now appear when you sign in."
                 : "To fill from your vault, open VaultSpec Pass and turn on Unlock with \(store.biometryName ?? "Face ID") in Settings.")
                .font(.subheadline).foregroundStyle(p.muted).multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            PrimaryButton(title: "Done") { model.finishConfiguration() }.frame(maxWidth: 280)
            Spacer()
        }
        .padding(Space.xl)
    }
}
