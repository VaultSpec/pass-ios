import AuthenticationServices
import SwiftUI
import PassCore

struct SettingsView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.navClearance) private var clearance
    var embedded = false
    /// Replays the tour of the vault; the group is left out when there's nothing to replay it in.
    var onTour: (() -> Void)?
    @AppStorage(AutoLock.key) private var autoLock = AutoLock.default
    @AppStorage(Appearance.key) private var appearance = Appearance.system
    @State private var showingPassword = false
    @State private var showingExtraSecurity = false
    @State private var showingDelete = false
    @State private var showingVaults = false
    @State private var autoFillOn: Bool?
    @State private var confirmingSignOut = false
    @State private var error: String?

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: 0) {
            HStack {
                Text("Settings")
                    .font(.passTitle(.title2))
                    .foregroundStyle(p.text)
                Spacer()
                RoundAction(symbol: "lock", label: "Lock now", glass: true) {
                    if !embedded { dismiss() }
                    store.lock()
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 64)

            ScrollView {
                VStack(spacing: Space.xl) {
                    HStack(spacing: Space.lg) {
                        Text(String(store.shownEmail.prefix(1)).uppercased())
                            .font(.passTitle(.title2))
                            .foregroundStyle(p.onInk)
                            .frame(width: 56, height: 56)
                            .background(p.ink, in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.shownEmail).font(.pass(.body, weight: .semibold)).foregroundStyle(p.text)
                            Text("\(store.vaults.count) vault\(store.vaults.count == 1 ? "" : "s") · \(store.items.count) item\(store.items.count == 1 ? "" : "s")")
                                .font(.pass(.caption)).foregroundStyle(p.muted)
                        }
                        Spacer()
                    }
                    .padding(Space.lg)
                    .passCard(radius: Radius.large)

                    settingsGroup("Appearance") {
                        SegmentedPills(choices: Appearance.allCases.map { ($0, $0.label) }, selection: $appearance)
                            .padding(Space.lg)
                    }

                    settingsGroup("Vaults") {
                        settingsAction("Vaults & File Storage", symbol: "square.stack.3d.up",
                                       detail: "\(store.vaults.count)") { showingVaults = true }
                    }

                    if let onTour {
                        settingsGroup("Getting Around") {
                            settingsAction("Show the Tour Again", symbol: "safari") { onTour() }
                        }
                    }

                    settingsGroup("AutoFill") {
                        settingsAction("Passwords, Passkeys & Codes", symbol: "rectangle.and.pencil.and.ellipsis",
                                       detail: autoFillOn.map { $0 ? "On" : "Off" }) {
                            ASSettingsHelper.openCredentialProviderAppSettings { _ in }
                        }
                        Text(autoFillHint)
                            .font(.pass(.footnote)).foregroundStyle(p.muted)
                            .padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
                    }

                    settingsGroup("Security") {
                        if let biometry = store.biometryName {
                            settingsToggle(
                                "Unlock with \(biometry)",
                                symbol: store.biometrySymbol,
                                isOn: Binding(
                                    get: { store.biometricsEnabled },
                                    set: { on in
                                        do { try store.setBiometrics(enabled: on) }
                                        catch { self.error = error.localizedDescription }
                                    }
                                )
                            )
                            Divider().overlay(p.outline)
                        }
                        VStack(alignment: .leading, spacing: Space.md) {
                            HStack(spacing: Space.md) {
                                settingsIcon("timer")
                                Text("Lock after leaving the app").font(.pass(.body)).foregroundStyle(p.text)
                            }
                            let most = store.rules.autoLock.map { $0 * 60 }
                            SegmentedPills(
                                choices: AutoLock.choices(within: most).map { ($0, AutoLock.shortLabel($0)) },
                                selection: Binding(get: { OrgRules.within(autoLock, most) }, set: { autoLock = $0 })
                            )
                            if let most {
                                Text("Your organisation asks for \(AutoLock.label(most)) at most.").font(.pass(.footnote)).foregroundStyle(p.muted)
                            }
                        }
                        .padding(Space.lg)
                        Divider().overlay(p.outline)
                        settingsAction("Account Password", symbol: "key") { showingPassword = true }
                        Divider().overlay(p.outline)
                        settingsAction("Extra Security", symbol: "lock.shield",
                                       detail: store.usesSecondPassword ? "On" : "Off") { showingExtraSecurity = true }
                        Divider().overlay(p.outline)
                        settingsAction("Lock Now", symbol: "lock") {
                            if !embedded { dismiss() }
                            store.lock()
                        }
                    }

                    settingsGroup("Encryption") {
                        Button {
                            Clipboard.copy(store.fingerprint)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Key fingerprint").font(.pass(.body, weight: .semibold)).foregroundStyle(p.text)
                                    Text(store.fingerprint)
                                        .font(.passMono(.caption))
                                        .foregroundStyle(p.muted)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer()
                            }
                            .padding(Space.lg)
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(p.outline)
                        Text("Items are encrypted with AES-256-GCM on this device. Vault keys use X-Wing (ML-KEM-768 + X25519).")
                            .font(.pass(.caption))
                            .foregroundStyle(p.muted)
                            .padding(Space.lg)
                    }

                    settingsGroup("Vault") {
                        settingsLabeled("Sync Now", value: store.isSyncing ? "…" : "") {
                            Task { await store.sync() }
                        }
                        if let error = store.lastSyncError {
                            Text(error).font(.pass(.caption)).foregroundStyle(Warning).padding(.horizontal, Space.lg).padding(.bottom, Space.md)
                        }
                    }

                    settingsGroup("About") {
                        settingsLabeled("Version", value: version)
                        Link(destination: PrivacyPolicy.url) {
                            HStack {
                                Text("Privacy Policy").foregroundStyle(p.text)
                                Spacer()
                                Image(systemName: "arrow.up.right").foregroundStyle(p.muted)
                            }
                            .padding(Space.lg)
                        }
                    }

                    settingsGroup(nil) {
                        settingsAction("Sign Out", symbol: "rectangle.portrait.and.arrow.right") { confirmingSignOut = true }
                        Divider().overlay(p.outline)
                        Button {
                            showingDelete = true
                        } label: {
                            HStack(spacing: Space.md) {
                                settingsIcon("person.crop.circle.badge.xmark", tint: Danger)
                                Text("Delete Pass Data").foregroundStyle(Danger)
                                Spacer()
                            }
                            .padding(Space.lg)
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(p.outline)
                        // The whole VaultSpec account (and Authenticator backups), on the web with an emailed link
                        Link(destination: AccountDeletion.url) {
                            HStack(spacing: Space.md) {
                                settingsIcon("trash", tint: Danger)
                                Text("Delete Account").foregroundStyle(Danger)
                                Spacer()
                                Image(systemName: "arrow.up.right").foregroundStyle(p.muted)
                            }
                            .padding(Space.lg)
                        }
                    }

                    if let error {
                        ErrorText(message: error)
                    }
                }
                .padding(.horizontal, Space.lg)
                .padding(.bottom, clearance + Space.xxl)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
        }
        .background { if !embedded { Backdrop() } }
        .sheet(isPresented: $showingPassword) { ChangePasswordView() }
        .sheet(isPresented: $showingExtraSecurity) { ExtraSecurityView() }
        .sheet(isPresented: $showingVaults) { VaultsView() }
        .task { await refreshAutoFillState() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshAutoFillState() }
        }
        .sheet(isPresented: $showingDelete) { DeleteAccountView() }
        .confirmationDialog("Sign out of VaultSpec Pass?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) {
                if !embedded { dismiss() }
                Task { await store.signOut() }
            }
        } message: {
            Text("Everything is removed from this device. Your vault stays in your account.")
        }
    }

    @ViewBuilder
    private func settingsGroup(_ title: String?, @ViewBuilder content: () -> some View) -> some View {
        let p = PassColors.current(scheme)
        VStack(alignment: .leading, spacing: Space.sm) {
            if let title {
                Text(title)
                    .font(.pass(.subheadline, weight: .semibold))
                    .foregroundStyle(p.muted)
                    .padding(.leading, Space.lg)
            }
            VStack(spacing: 0) { content() }
                .passCard(radius: Radius.medium)
        }
    }

    private func settingsIcon(_ symbol: String, tint: Color? = nil) -> some View {
        let p = PassColors.current(scheme)
        return Image(systemName: symbol)
            .foregroundStyle(tint ?? p.text)
            .frame(width: 28, height: 28)
            .background(p.raised, in: Circle())
    }

    private var autoFillHint: String {
        let biometry = store.biometryName ?? "Face ID"
        if autoFillOn != true {
            return "Turn on VaultSpec Pass in Settings → General → AutoFill & Passwords to fill passwords, passkeys and codes in apps and Safari."
        }
        return store.biometricsEnabled
            ? "AutoFill unlocks your vault with \(biometry)."
            : "AutoFill unlocks your vault with \(biometry). Turn on Unlock with \(biometry) below to use it."
    }

    private func refreshAutoFillState() async {
        let state = await ASCredentialIdentityStore.shared.state()
        autoFillOn = state.isEnabled
        if state.isEnabled { CredentialIdentities.update(store.items) }
    }

    private func settingsAction(_ title: String, symbol: String, detail: String? = nil, action: @escaping () -> Void) -> some View {
        let p = PassColors.current(scheme)
        return Button(action: action) {
            HStack(spacing: Space.md) {
                settingsIcon(symbol)
                Text(title).foregroundStyle(p.text)
                Spacer()
                if let detail { Text(detail).font(.pass(.callout)).foregroundStyle(p.muted) }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(p.muted)
            }
            .padding(Space.lg)
        }
        .buttonStyle(.plain)
    }

    private func settingsToggle(_ title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        let p = PassColors.current(scheme)
        return Toggle(isOn: isOn) {
            HStack(spacing: Space.md) {
                settingsIcon(symbol)
                Text(title).foregroundStyle(p.text)
            }
        }
        .tint(p.ink)
        .padding(Space.lg)
    }

    private func settingsLabeled(_ title: String, value: String, action: (() -> Void)? = nil) -> some View {
        let p = PassColors.current(scheme)
        let row = HStack {
            Text(title).foregroundStyle(p.text)
            Spacer()
            if !value.isEmpty {
                Text(value).foregroundStyle(p.muted)
            }
        }
        .padding(Space.lg)
        if let action {
            return AnyView(Button(action: action) { row }.buttonStyle(.plain))
        }
        return AnyView(row)
    }
}

struct SegmentedPills<T: Hashable>: View {
    let choices: [(T, String)]
    @Binding var selection: T
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        HStack(spacing: 6) {
            ForEach(choices, id: \.0) { value, label in
                Button {
                    selection = value
                } label: {
                    Text(label)
                        .font(.pass(.caption, weight: .semibold))
                        .foregroundStyle(selection == value ? p.onInk : p.text)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(selection == value ? p.ink : p.raised, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Light, dark, or the same as iOS. Set on the app's window, so every screen and sheet follows it.
enum Appearance: String, CaseIterable {
    case system, light, dark
    static let key = "appearance"

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum AutoLock {
    static let key = "autoLockSeconds"
    static let `default` = 60
    static let choices = [0, 60, 300, 900, 3600]
    static func choices(within most: Int?) -> [Int] {
        guard let most else { return choices }
        return choices.filter { $0 < most } + [most]
    }

    static func label(_ seconds: Int) -> String {
        switch seconds {
        case 0: "Immediately"
        case 3600: "1 hour"
        default: "\(seconds / 60) minute\(seconds == 60 ? "" : "s")"
        }
    }

    static func shortLabel(_ seconds: Int) -> String {
        switch seconds {
        case 0: "Now"
        case 60: "1m"
        case 300: "5m"
        case 900: "15m"
        case 3600: "1h"
        default: "\(seconds / 60)m"
        }
    }
}

private struct ChangePasswordView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        FormPage(title: "Account Password", onClose: { dismiss() }) {
            FormCard {
                FormRow(label: "Current account password", text: $current, secret: true)
                Divider().padding(.leading, Space.lg)
                FormRow(label: "New account password", text: $new, secret: true)
                Divider().padding(.leading, Space.lg)
                FormRow(label: "Confirm new password", text: $confirmation, secret: true)
            }
            StrengthMeter(password: new)
            Text(store.usesSecondPassword
                 ? "The password of your VaultSpec account, also used by VaultSpec Authenticator. Your vault keeps unlocking with your second password. Other devices are signed out."
                 : "The password of your VaultSpec account, also used by VaultSpec Authenticator. It unlocks your vault too, so the vault is re-sealed with the new one (not re-encrypted). Other devices are signed out.")
                .font(.pass(.footnote))
                .foregroundStyle(PassColors.current(scheme).muted)
            if let error { ErrorText(message: error) }
            PrimaryButton(title: "Save", working: working, enabled: !current.isEmpty && !new.isEmpty) {
                working = true
                error = nil
                Task {
                    defer { working = false }
                    do {
                        try await store.changeAccountPassword(current: current, new: new, confirmation: confirmation)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
    }
}

/// Extra security: a second password that alone unlocks the vault.
private struct ExtraSecurityView: View {
    enum Mode: Hashable { case add, change, forgot, remove }

    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var mode: Mode = .add
    @State private var first = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        let p = PassColors.current(scheme)
        FormPage(title: "Extra Security", onClose: { dismiss() }) {
            Text("With a second password, your account password signs you in but can't open your vault. Even someone with your account password, or VaultSpec's servers, can't read it. If you forget the second password, only your recovery key gets you back in.")
                .font(.pass(.footnote)).foregroundStyle(p.muted)
            if store.usesSecondPassword {
                Picker("Action", selection: $mode) {
                    Text("Change").tag(Mode.change)
                    Text("Forgot It").tag(Mode.forgot)
                    Text("Turn Off").tag(Mode.remove)
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { first = ""; new = ""; confirmation = ""; error = nil }
            }
            FormCard {
                switch mode {
                case .add:
                    FormRow(label: "Account password", text: $first, secret: true)
                    Divider().padding(.leading, Space.lg)
                    FormRow(label: "Second password", text: $new, secret: true)
                    Divider().padding(.leading, Space.lg)
                    FormRow(label: "Confirm second password", text: $confirmation, secret: true)
                case .change:
                    FormRow(label: "Current second password", text: $first, secret: true)
                    Divider().padding(.leading, Space.lg)
                    FormRow(label: "New second password", text: $new, secret: true)
                    Divider().padding(.leading, Space.lg)
                    FormRow(label: "Confirm new second password", text: $confirmation, secret: true)
                case .forgot:
                    FormRow(label: "Account password", text: $first, secret: true)
                    Divider().padding(.leading, Space.lg)
                    FormRow(label: "New second password", text: $new, secret: true)
                    Divider().padding(.leading, Space.lg)
                    FormRow(label: "Confirm new second password", text: $confirmation, secret: true)
                case .remove:
                    FormRow(label: "Second password", text: $first, secret: true)
                    Divider().padding(.leading, Space.lg)
                    FormRow(label: "Account password", text: $new, secret: true)
                }
            }
            if mode == .forgot {
                Text("Your vault is open on this device, so you can set a new second password with your account password. If you're signed out everywhere, only your recovery key can open your vault: we can't reset a second password.")
                    .font(.pass(.footnote)).foregroundStyle(p.muted)
            }
            if mode == .remove {
                Text("Your account password will unlock your vault again.").font(.pass(.footnote)).foregroundStyle(p.muted)
            } else {
                StrengthMeter(password: new)
            }
            if let error { ErrorText(message: error) }
            PrimaryButton(title: mode == .add ? "Turn On" : mode == .change || mode == .forgot ? "Save" : "Turn Off", working: working,
                          enabled: !first.isEmpty && !new.isEmpty, color: mode == .remove ? Danger : nil) {
                working = true
                error = nil
                Task {
                    defer { working = false }
                    do {
                        switch mode {
                        case .add: try await store.addSecondPassword(accountPassword: first, new: new, confirmation: confirmation)
                        case .change: try await store.changeSecondPassword(current: first, new: new, confirmation: confirmation)
                        case .forgot: try await store.resetSecondPassword(accountPassword: first, new: new, confirmation: confirmation)
                        case .remove: try await store.removeSecondPassword(secondPassword: first, accountPassword: new)
                        }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            }
            Text("Other devices are signed out.").font(.pass(.caption)).foregroundStyle(p.muted)
        }
        .onAppear { mode = store.usesSecondPassword ? .change : .add }
    }
}

private struct DeleteAccountView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        FormPage(title: "Delete Pass Data", onClose: { dismiss() }) {
            FormCard {
                FormRow(label: store.usesSecondPassword ? "Second password" : "Account password", text: $password, secret: true)
            }
            Text("Deletes your Pass vaults and everything in them. Your VaultSpec account and Authenticator backups stay. This can't be undone.")
                .font(.pass(.footnote))
                .foregroundStyle(PassColors.current(scheme).muted)
            if let error { ErrorText(message: error) }
            PrimaryButton(title: "Delete Pass Data", working: working, enabled: !password.isEmpty, color: Danger) {
                working = true
                error = nil
                Task {
                    defer { working = false }
                    do { try await store.deleteAccount(password: password); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }
}
