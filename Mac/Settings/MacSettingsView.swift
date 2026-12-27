import AuthenticationServices
import SwiftUI
import PassCore

/// VaultSpec Pass ▸ Settings… (⌘,): a sidebar of panes, laid out like the main window.
struct MacSettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general, security, browsers, developer, account
        var id: Self { self }

        var title: String {
            switch self {
            case .general: "General"
            case .security: "Security"
            case .browsers: "Browser Extensions"
            case .developer: "Developer"
            case .account: "Account"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape.fill"
            case .security: "lock.fill"
            case .browsers: "puzzlepiece.extension.fill"
            case .developer: "chevron.left.forwardslash.chevron.right"
            case .account: "person.fill"
            }
        }

        var tint: Color {
            switch self {
            case .general: Color(hex: 0x8E8E93)
            case .security: Ember
            case .browsers: Color(hex: 0x30B0C7)
            case .developer: Magenta
            case .account: Color(hex: 0x0A84FF)
            }
        }
    }

    @AppStorage("mac.settingsPane") private var pane: Pane = .general

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { pane }, set: { if let value = $0 { pane = value } })) {
                ForEach(Pane.allCases) { pane in
                    Label {
                        Text(pane.title)
                    } icon: {
                        Image(systemName: pane.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(pane.tint.gradient, in: .rect(cornerRadius: 6, style: .continuous))
                    }
                    .tag(pane)
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 0) { SidebarBrand() }
            .navigationSplitViewColumnWidth(min: 210, ideal: 210, max: 210)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch pane {
                case .general: GeneralPane()
                case .security: SecurityPane()
                case .browsers: BrowserExtensionsPane()
                case .developer: DeveloperPane()
                case .account: AccountPane()
                }
            }
            .navigationTitle(pane.title)
        }
        .frame(width: 780, height: 620)
    }
}

private struct GeneralPane: View {
    @AppStorage(MacPrefs.clipboardKey, store: Shared.defaults) private var clearClipboard = 90
    @AppStorage(MacPrefs.appearanceKey, store: Shared.defaults) private var appearance: MacAppearance = .system

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(MacAppearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            .onChange(of: appearance) { _, value in MacAppearance.apply(value.rawValue) }
            LoginItemSection()
            QuickAccessSection()
            Section {
            Picker("Clear copied secrets after", selection: $clearClipboard) {
                ForEach(MacPrefs.clipboardChoices, id: \.self) { Text(MacPrefs.clipboardLabel($0)).tag($0) }
            }
            Text("Copied passwords and codes are marked so clipboard history apps skip them, and are cleared after this time unless you've copied something else since.")
                .font(.pass(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Getting Around") {
                Button("Show the Tour Again") { AppServices.shared.showTour() }
                    .disabled(AppServices.shared.store.phase != .unlocked)
            }
            UpdatesSection()
        }
        .formStyle(.grouped)
    }
}

private struct QuickAccessSection: View {
    @Environment(QuickAccess.self) private var quickAccess

    var body: some View {
        @Bindable var quickAccess = quickAccess
        Section {
            Toggle(isOn: $quickAccess.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Quick Access with ⌥⌘\\")
                    Text("Search your vault and copy from any app.").font(.pass(.callout)).foregroundStyle(.secondary)
                }
            }
            if quickAccess.unavailable {
                Label("Another app uses this shortcut.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
    }
}

/// Open at login (in the background) and the menu bar icon.
struct LoginItemSection: View {
    @Environment(LoginItem.self) private var loginItem
    @AppStorage(MacPrefs.menuBarKey, store: Shared.defaults) private var showInMenuBar = true

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.set($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open at login")
                    Text("Pass starts in the background, so the SSH agent is ready without opening the window.")
                        .font(.pass(.callout)).foregroundStyle(.secondary)
                }
            }
            if loginItem.needsApproval {
                LabeledContent {
                    Button("Open Login Items…") { loginItem.openLoginItemsSettings() }
                } label: {
                    Label("Allow VaultSpec Pass in System Settings ▸ General ▸ Login Items.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            if let error = loginItem.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            Toggle("Show in menu bar", isOn: $showInMenuBar)
        }
        .onAppear { loginItem.refresh() }
    }
}

private struct SecurityPane: View {
    @Environment(PassStore.self) private var store
    @AppStorage(MacPrefs.autoLockKey, store: Shared.defaults) private var autoLock = 10
    @AppStorage(MacPrefs.lockOnSleepKey, store: Shared.defaults) private var lockOnSleep = true
    @Environment(ExpiryReminder.self) private var reminder
    @State private var error: String?

    private func choices(_ most: Int?) -> [Int] {
        guard let most else { return MacPrefs.autoLockChoices }
        return Array(Set(MacPrefs.autoLockChoices.filter { $0 > 0 && $0 < most } + [most])).sorted()
    }

    var body: some View {
        Form {
            AutoFillSection()
            Section {
                Toggle("Remind me when credentials are about to expire", isOn: Binding(get: { reminder.enabled }, set: { on in
                    Task { await reminder.set(on) }
                }))
                if let error = reminder.error { Text(error).foregroundStyle(.red).font(.pass(.callout)) }
                LabeledContent("Weak, reused and breached passwords") {
                    Button("Password Health…") { AppServices.shared.showPasswordHealth() }.disabled(store.phase != .unlocked)
                }
            } footer: {
                Text("Reminders come once a day while Pass is unlocked, and say how many, never which.")
                    .font(.pass(.callout)).foregroundStyle(.secondary)
            }
            Section {
                let most = store.rules.autoLock
                Picker("Lock after the Mac is idle for", selection: Binding(get: { OrgRules.within(autoLock, most, never: 0) }, set: { autoLock = $0 })) {
                    ForEach(choices(most), id: \.self) { Text(MacPrefs.autoLockLabel($0)).tag($0) }
                }
                Toggle("Lock when the Mac sleeps, the screen locks or the screen saver starts", isOn: $lockOnSleep)
            } footer: {
                Text(store.rules.autoLock.map { "Your organisation asks for \(MacPrefs.autoLockLabel($0)) at most. " } ?? "")
                    + Text("Pass also locks when you quit it.").font(.pass(.callout)).foregroundStyle(.secondary)
            }
            if let name = store.biometryName {
                Section {
                    Toggle("Unlock with \(name)", isOn: Binding(
                        get: { store.biometricsEnabled },
                        set: { value in
                            do { try store.setBiometrics(enabled: value); error = nil }
                            catch { self.error = error.localizedDescription }
                        }
                    ))
                    .disabled(store.phase != .unlocked)
                    if let error { Text(error).foregroundStyle(.red).font(.pass(.callout)) }
                } footer: {
                    Text(store.phase == .unlocked
                         ? "Your account key is kept in this Mac's keychain, readable only after \(name)."
                         : "Unlock Pass to change this.")
                        .font(.pass(.callout)).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AccountPane: View {
    @Environment(PassStore.self) private var store
    @State private var confirmingSignOut = false
    @State private var sheet: AccountSheet?
    @State private var twoFactor: APIClient.TwoFactorState?

    var body: some View {
        Form {
            Section {
                LabeledContent("Email", value: store.shownEmail.isEmpty ? "Not signed in" : store.shownEmail)
                if !store.fingerprint.isEmpty {
                    LabeledContent("Key fingerprint") {
                        Text(store.fingerprint).font(.passMono(.body)).textSelection(.enabled)
                    }
                }
                LabeledContent("Vaults", value: "\(store.vaults.count)")
                LabeledContent("Items", value: "\(store.items.count)")
            }
            Section("Security") {
                LabeledContent("Account password") {
                    Button("Change…") { sheet = .changePassword }
                }
                LabeledContent("Two-step sign-in") {
                    HStack {
                        if let twoFactor {
                            Text(twoFactor.totp ? "Authenticator app" : "Email codes").foregroundStyle(.secondary)
                        }
                        Button(twoFactor?.totp == true ? "Manage…" : "Set Up…") { sheet = .twoFactor }
                    }
                }
                LabeledContent("Second password") {
                    HStack {
                        Text(store.usesSecondPassword ? "On" : "Off").foregroundStyle(.secondary)
                        Button(store.usesSecondPassword ? "Manage…" : "Turn On…") { sheet = .extraSecurity }
                    }
                }
            }
            .disabled(store.phase != .unlocked)
            Section {
                Button("Sign Out…", role: .destructive) { confirmingSignOut = true }
                    .disabled(store.phase == .welcome)
                Button("Delete Pass Data…", role: .destructive) { sheet = .deleteData }
                    .disabled(store.phase != .unlocked)
                Link("Delete Account…", destination: AccountDeletion.url)
                    .foregroundStyle(.red)
                    .help("Deletes your VaultSpec account, Authenticator backups and Pass data, on vaultspec's website")
                Link("Privacy Policy", destination: PrivacyPolicy.url)
            } footer: {
                Text("Unlock Pass to change passwords or delete data.")
                    .font(.pass(.callout)).foregroundStyle(.secondary)
                    .opacity(store.phase == .unlocked ? 0 : 1)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $sheet) { which in
            Group {
                switch which {
                case .changePassword: ChangePasswordSheet()
                case .extraSecurity: ExtraSecuritySheet()
                case .twoFactor: TwoFactorSheet(state: $twoFactor)
                case .deleteData: DeleteDataSheet()
                }
            }
            .environment(store)
        }
        .task(id: store.phase) {
            if store.phase == .unlocked, twoFactor == nil { twoFactor = try? await store.twoFactor() }
        }
        .confirmationDialog("Sign out of VaultSpec Pass?", isPresented: $confirmingSignOut) {
            Button("Sign Out", role: .destructive) { Task { await store.signOut() } }
        } message: {
            Text("Your vault stays in your account. You'll need your password to sign in again.")
        }
    }
}

/// Filling passwords, passkeys and codes in Safari and other apps.
private struct AutoFillSection: View {
    @State private var on: Bool?

    /// Builds without the extension don't offer it.
    private var included: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appending(path: "Contents/PlugIns/VaultSpecPassAutoFillMac.appex").path)
    }

    var body: some View {
        if included {
            Section {
                LabeledContent("AutoFill passwords and passkeys") {
                    HStack {
                        if let on { Text(on ? "On" : "Off").foregroundStyle(.secondary) }
                        Button("Open AutoFill Settings…") { Task { try? await ASSettingsHelper.openCredentialProviderAppSettings() } }
                    }
                }
            } footer: {
                Text("Fills in Safari and apps that support AutoFill, after Touch ID.").font(.pass(.callout)).foregroundStyle(.secondary)
            }
            .task { on = await ASCredentialIdentityStore.shared.state().isEnabled }
        }
    }
}
