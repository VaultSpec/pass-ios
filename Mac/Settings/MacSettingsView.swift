import SwiftUI
import PassCore

/// VaultSpec Pass ▸ Settings… (⌘,)
struct MacSettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralPane() }
            Tab("Security", systemImage: "lock.shield") { SecurityPane() }
            Tab("Developer", systemImage: "chevron.left.forwardslash.chevron.right") { DeveloperPane() }
            Tab("Account", systemImage: "person.crop.circle") { AccountPane() }
        }
        .frame(width: 620)
        .frame(minHeight: 420)
        .scenePadding()
    }
}

private struct GeneralPane: View {
    @AppStorage(MacPrefs.clipboardKey, store: Shared.defaults) private var clearClipboard = 90

    var body: some View {
        Form {
            LoginItemSection()
            Section {
            Picker("Clear copied secrets after", selection: $clearClipboard) {
                ForEach(MacPrefs.clipboardChoices, id: \.self) { Text(MacPrefs.clipboardLabel($0)).tag($0) }
            }
            Text("Copied passwords and codes are marked so clipboard history apps skip them, and are cleared after this time unless you've copied something else since.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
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
                        .font(.callout).foregroundStyle(.secondary)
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
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Picker("Lock after the Mac is idle for", selection: $autoLock) {
                    ForEach(MacPrefs.autoLockChoices, id: \.self) { Text(MacPrefs.autoLockLabel($0)).tag($0) }
                }
                Toggle("Lock when the Mac sleeps, the screen locks or the screen saver starts", isOn: $lockOnSleep)
            } footer: {
                Text("Pass also locks when you quit it.").font(.callout).foregroundStyle(.secondary)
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
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                } footer: {
                    Text(store.phase == .unlocked
                         ? "Your account key is kept in this Mac's keychain, readable only after \(name)."
                         : "Unlock Pass to change this.")
                        .font(.callout).foregroundStyle(.secondary)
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

    var body: some View {
        Form {
            Section {
                LabeledContent("Email", value: store.email.isEmpty ? "Not signed in" : store.email)
                if !store.fingerprint.isEmpty {
                    LabeledContent("Key fingerprint") {
                        Text(store.fingerprint).font(.body.monospaced()).textSelection(.enabled)
                    }
                }
                LabeledContent("Vaults", value: "\(store.vaults.count)")
                LabeledContent("Items", value: "\(store.items.count)")
            }
            Section("Security") {
                LabeledContent("Account password") {
                    Button("Change…") { sheet = .changePassword }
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
            } footer: {
                Text("Unlock Pass to change passwords or delete data.")
                    .font(.callout).foregroundStyle(.secondary)
                    .opacity(store.phase == .unlocked ? 0 : 1)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $sheet) { which in
            Group {
                switch which {
                case .changePassword: ChangePasswordSheet()
                case .extraSecurity: ExtraSecuritySheet()
                case .deleteData: DeleteDataSheet()
                }
            }
            .environment(store)
        }
        .confirmationDialog("Sign out of VaultSpec Pass?", isPresented: $confirmingSignOut) {
            Button("Sign Out", role: .destructive) { Task { await store.signOut() } }
        } message: {
            Text("Your vault stays in your account. You'll need your password to sign in again.")
        }
    }
}
