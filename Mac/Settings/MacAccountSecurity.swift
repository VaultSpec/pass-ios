import SwiftUI
import PassCore

/// The account password sheets opened from Settings ▸ Account.
enum AccountSheet: String, Identifiable {
    case changePassword, extraSecurity, twoFactor, deleteData
    var id: String { rawValue }
}

/// Shared frame for the sheets: title, explanation, fields, error and the two buttons.
private struct SheetForm<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let message: String
    let action: String
    var destructive = false
    let enabled: Bool
    let working: Bool
    let error: String?
    let submit: () -> Void
    @ViewBuilder var fields: () -> Fields

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.passTitle(.title2))
            Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form { fields() }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.pass(.callout))
            }
            HStack {
                Text("Other devices are signed out.").font(.pass(.caption)).foregroundStyle(.secondary)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action, role: destructive ? .destructive : nil, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!enabled || working)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

struct ChangePasswordSheet: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        SheetForm(
            title: "Change Account Password",
            message: store.usesSecondPassword
                ? "The password of your VaultSpec account, also used by VaultSpec Authenticator. Your vault keeps unlocking with your second password."
                : "The password of your VaultSpec account, also used by VaultSpec Authenticator. It unlocks your vault too, so the vault is re-sealed with the new one (not re-encrypted).",
            action: "Change Password", enabled: !current.isEmpty && !new.isEmpty, working: working, error: error, submit: submit
        ) {
            SecureField("Current password", text: $current).textContentType(.password)
            SecureField("New password", text: $new).textContentType(.newPassword)
            SecureField("Confirm new password", text: $confirmation).textContentType(.newPassword)
            StrengthMeter(password: new)
        }
    }

    private func submit() {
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

/// Extra security: a second password that alone unlocks the vault.
struct ExtraSecuritySheet: View {
    enum Mode: Hashable { case add, change, forgot, remove }

    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .add
    @State private var first = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        SheetForm(
            title: "Extra Security",
            message: "With a second password, your account password signs you in but can't open your vault. Even someone with your account password, or VaultSpec's servers, can't read it. If you forget the second password, only your recovery key gets you back in.",
            action: mode == .add ? "Turn On" : mode == .change ? "Change" : mode == .forgot ? "Set New Password" : "Turn Off",
            destructive: mode == .remove,
            enabled: !first.isEmpty && !new.isEmpty, working: working, error: error, submit: submit
        ) {
            if store.usesSecondPassword {
                Picker("Action", selection: $mode) {
                    Text("Change second password").tag(Mode.change)
                    Text("Forgot second password").tag(Mode.forgot)
                    Text("Turn off").tag(Mode.remove)
                }
                .pickerStyle(.radioGroup)
                .onChange(of: mode) { first = ""; new = ""; confirmation = ""; error = nil }
            }
            switch mode {
            case .add:
                SecureField("Account password", text: $first)
                SecureField("Second password", text: $new)
                SecureField("Confirm second password", text: $confirmation)
                StrengthMeter(password: new)
            case .change:
                SecureField("Current second password", text: $first)
                SecureField("New second password", text: $new)
                SecureField("Confirm new second password", text: $confirmation)
                StrengthMeter(password: new)
            case .forgot:
                Text("Your vault is open on this Mac, so you can set a new second password with your account password. Other devices are signed out. If you're signed out everywhere, only your recovery key can open your vault: we can't reset a second password.")
                    .foregroundStyle(.secondary)
                SecureField("Account password", text: $first)
                SecureField("New second password", text: $new)
                SecureField("Confirm new second password", text: $confirmation)
                StrengthMeter(password: new)
            case .remove:
                SecureField("Second password", text: $first)
                SecureField("Account password", text: $new)
                Text("Your account password will unlock your vault again.").foregroundStyle(.secondary)
            }
        }
        .onAppear { mode = store.usesSecondPassword ? .change : .add }
    }

    private func submit() {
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
}

struct DeleteDataSheet: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var understood = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        SheetForm(
            title: "Delete Pass Data",
            message: "Deletes your Pass vaults and everything in them, on every device. Your VaultSpec account and Authenticator backups stay. This can't be undone.",
            action: "Delete Pass Data", destructive: true,
            enabled: !password.isEmpty && understood, working: working, error: error, submit: submit
        ) {
            SecureField(store.usesSecondPassword ? "Second password" : "Account password", text: $password)
            Toggle("I understand my vaults and items will be deleted", isOn: $understood)
        }
    }

    private func submit() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.deleteAccount(password: password); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}
