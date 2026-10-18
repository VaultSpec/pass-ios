import SwiftUI

struct SettingsView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AutoLock.key) private var autoLock = AutoLock.default
    @State private var showingPassword = false
    @State private var showingDelete = false
    @State private var confirmingSignOut = false
    @State private var error: String?

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    LabeledContent("Email", value: store.email)
                    LabeledContent("Key fingerprint") {
                        Text(store.fingerprint).font(.caption.monospaced()).multilineTextAlignment(.trailing)
                    }
                }

                Section {
                    if let biometry = store.biometryName {
                        Toggle(isOn: Binding(
                            get: { store.biometricsEnabled },
                            set: { on in do { try store.setBiometrics(enabled: on) } catch { self.error = error.localizedDescription } }
                        )) {
                            Label("Unlock with \(biometry)", systemImage: store.biometrySymbol)
                        }
                    }
                    Picker(selection: $autoLock) {
                        ForEach(AutoLock.choices, id: \.self) { Text(AutoLock.label($0)).tag($0) }
                    } label: {
                        Label("Lock After", systemImage: "timer")
                    }
                    Button("Change Password", systemImage: "key") { showingPassword = true }
                    Button("Lock Now", systemImage: "lock") { dismiss(); store.lock() }
                } header: {
                    Text("Security")
                } footer: {
                    Text("VaultSpec Pass locks when it's been in the background for this long.")
                }

                Section {
                    LabeledContent("Vaults", value: "\(store.vaults.count)")
                    LabeledContent("Items", value: "\(store.items.count)")
                    Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { Task { await store.sync() } }
                        .disabled(store.isSyncing)
                    if let error = store.lastSyncError {
                        Text(error).font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Vault")
                } footer: {
                    Text("Items are encrypted with AES-256-GCM on this device. Vault keys are protected with X-Wing (ML-KEM-768 + X25519), so data stays safe against future quantum computers.")
                }

                Section("About") {
                    LabeledContent("Version", value: version)
                    Link(destination: URL(string: "https://www.vaultspec.in/privacy")!) {
                        Label("Privacy Policy", systemImage: "hand.raised")
                    }
                }

                Section {
                    Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right") { confirmingSignOut = true }
                    Button("Delete Account", systemImage: "person.crop.circle.badge.xmark", role: .destructive) {
                        showingDelete = true
                    }
                }

                if let error {
                    Section { ErrorText(message: error) }
                }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .sheet(isPresented: $showingPassword) { ChangePasswordView() }
            .sheet(isPresented: $showingDelete) { DeleteAccountView() }
            .confirmationDialog("Sign out of VaultSpec Pass?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) { dismiss(); Task { await store.signOut() } }
            } message: {
                Text("Everything is removed from this device. Your vault stays in your account.")
            }
        }
    }
}

enum AutoLock {
    static let key = "autoLockSeconds"
    static let `default` = 60
    static let choices = [0, 60, 300, 900, 3600]

    static func label(_ seconds: Int) -> String {
        switch seconds {
        case 0: "Immediately"
        case 3600: "1 hour"
        default: "\(seconds / 60) minute\(seconds == 60 ? "" : "s")"
        }
    }
}

private struct ChangePasswordView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Current password", text: $current).textContentType(.password)
                }
                Section {
                    SecureField("New password", text: $new).textContentType(.newPassword)
                    SecureField("Confirm new password", text: $confirmation).textContentType(.newPassword)
                    StrengthMeter(password: new)
                } footer: {
                    Text("Your vault isn't re-encrypted; only the key that opens it changes. Other devices are signed out.")
                }
                if let error { Section { ErrorText(message: error) } }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle("Change Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("Save", systemImage: "checkmark") {
                            working = true
                            error = nil
                            Task {
                                defer { working = false }
                                do {
                                    try await store.changePassword(current: current, new: new, confirmation: confirmation)
                                    dismiss()
                                } catch { self.error = error.localizedDescription }
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(current.isEmpty || new.isEmpty)
                    }
                }
            }
        }
    }
}

private struct DeleteAccountView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password).textContentType(.password)
                } footer: {
                    Text("Deletes your account, every vault you own and everything in them. People you shared with lose access. This can't be undone.")
                }
                Section {
                    Button(role: .destructive) {
                        working = true
                        error = nil
                        Task {
                            defer { working = false }
                            do { try await store.deleteAccount(password: password); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    } label: {
                        HStack { Text("Delete Account"); Spacer(); if working { ProgressView() } }
                    }
                    .disabled(password.isEmpty || working)
                }
                if let error { Section { ErrorText(message: error) } }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle("Delete Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                }
            }
        }
    }
}
