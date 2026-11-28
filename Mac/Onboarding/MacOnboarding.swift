import SwiftUI
import PassCore

/// A centred card on the brand backdrop, used by every screen before the vault opens.
private struct Card<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(spacing: 20, content: content)
                    .padding(32)
                    .frame(width: 420)
                    .glassEffect(.regular, in: .rect(cornerRadius: 26))
                    .padding(40)
                    .frame(maxWidth: .infinity, minHeight: 520)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct Heading: View {
    let title: String
    let message: String
    var symbol: String?

    var body: some View {
        VStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 38, weight: .medium)).foregroundStyle(.tint)
            } else {
                LogoBadge(size: 64)
            }
            Text(title).font(.title.weight(.bold)).multilineTextAlignment(.center)
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ErrorLine: View {
    let message: String?
    var body: some View {
        if let message {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WideButton: View {
    let title: String
    var working = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                if working { ProgressView().controlSize(.small) }
                Text(title)
            }
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .buttonStyle(.glassProminent)
        .keyboardShortcut(.defaultAction)
    }
}

// MARK: - Sign in and sign up

struct MacWelcomeView: View {
    @Environment(PassStore.self) private var store
    @State private var creating = false
    @State private var email = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focus: FormField?

    enum FormField { case email, password, confirmation }

    var body: some View {
        Card {
            Heading(title: creating ? "Create Your Account" : "Sign In to VaultSpec Pass",
                    message: creating
                        ? "One VaultSpec account for Pass and Authenticator. Its password also unlocks your vault, which is encrypted on this Mac."
                        : "Use your VaultSpec account, the same one as VaultSpec Authenticator. We'll email you a code.")
            VStack(spacing: 10) {
                TextField("Email", text: $email)
                    .textContentType(.username)
                    .focused($focus, equals: .email)
                    .onSubmit { focus = .password }
                SecureField(creating ? "Password" : "Account password", text: $password)
                    .textContentType(creating ? .newPassword : .password)
                    .focused($focus, equals: .password)
                    .onSubmit { if creating { focus = .confirmation } else { submit() } }
                if creating {
                    SecureField("Confirm password", text: $confirmation)
                        .textContentType(.newPassword)
                        .focused($focus, equals: .confirmation)
                        .onSubmit(submit)
                    StrengthMeter(password: password)
                    Text("At least \(PassStore.minimumPasswordLength) characters. A few unrelated words make a strong, memorable password.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            ErrorLine(message: error)
            WideButton(title: working ? (creating ? "Creating your account…" : "Checking…") : "Continue",
                       working: working, action: submit)
                .disabled(email.isEmpty || password.isEmpty || working)
            Button(creating ? "Have an account? Sign in" : "New to VaultSpec? Create an account") {
                withAnimation(.snappy) { creating.toggle(); error = nil; confirmation = "" }
            }
            .buttonStyle(.link)
        }
        .onAppear { focus = .email }
    }

    private func submit() {
        guard !email.isEmpty, !password.isEmpty, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                if creating {
                    try await store.signUp(email: email, password: password, confirmation: confirmation)
                } else {
                    try await store.signIn(email: email, password: password)
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct MacVerifyEmailView: View {
    @Environment(PassStore.self) private var store
    let email: String
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @State private var notice: String?
    @FocusState private var focused: Bool

    var body: some View {
        Card {
            Heading(title: "Check Your Email", message: "Enter the 6-digit code we sent to \(email).",
                    symbol: "envelope.badge")
            TextField("000000", text: $code)
                .font(.system(size: 30, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .textContentType(.oneTimeCode)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .focused($focused)
                .onChange(of: code) { _, value in
                    let digits = String(value.filter(\.isNumber).prefix(6))
                    if digits != value { code = digits; return }
                    if digits.count == 6 { submit() }
                }
            ErrorLine(message: error)
            if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            WideButton(title: "Verify", working: working, action: submit).disabled(code.count != 6 || working)
            HStack(spacing: 20) {
                Button("Send a New Code") {
                    Task {
                        do { try await store.resendCode(); notice = "A new code is on its way." }
                        catch { self.error = error.localizedDescription }
                    }
                }
                Button("Cancel") { store.cancelSignUp() }
            }
            .buttonStyle(.link)
        }
        .onAppear { focused = true }
    }

    private func submit() {
        guard code.count == 6, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.verify(code: code) } catch { self.error = error.localizedDescription; code = "" }
        }
    }
}

/// Shown once, before the account exists: the only way back in if the password is forgotten.
struct MacRecoveryKitView: View {
    @Environment(PassStore.self) private var store
    @State private var saved = false
    @State private var working = false
    @State private var copied = false
    @State private var error: String?

    var body: some View {
        let key = store.pendingRecoveryKey ?? ""
        Card {
            Heading(title: "Save Your Recovery Key",
                    message: "Your vault is encrypted with your password. If it's ever reset and you've forgotten the old one, this key is the only way back in. VaultSpec can't recover your vault for you.",
                    symbol: "lifepreserver")
            Text(key)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
            HStack {
                Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    Clipboard.copy(key)
                    copied = true
                }
                Button("Save as Text File…", systemImage: "square.and.arrow.down") { saveKey(key) }
            }
            Toggle("I've stored my recovery key somewhere safe, away from this Mac.", isOn: $saved)
                .toggleStyle(.checkbox)
            ErrorLine(message: error)
            WideButton(title: "Set Up Pass", working: working) {
                working = true
                error = nil
                Task {
                    defer { working = false }
                    do { try await store.finishSignUp() } catch { self.error = error.localizedDescription }
                }
            }
            .disabled(!saved || working)
            Button("Cancel") { store.cancelSignUp() }.buttonStyle(.link)
        }
    }

    private func saveKey(_ key: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "VaultSpec Pass Recovery Key.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = "VaultSpec Pass recovery key for \(store.email)\n\n\(key)\n"
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { self.error = error.localizedDescription }
    }
}

/// After signing in: the second password, or the account password from before a reset.
struct MacUnlockPasswordView: View {
    @Environment(PassStore.self) private var store
    let previous: Bool
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Card {
            Heading(title: previous ? "Enter Your Previous Password" : "Enter Your Second Password",
                    message: previous
                        ? "Your account password was changed by email, but your vault is still sealed with the old one. Enter it once and Pass will switch to your new password."
                        : "Extra security is on: a second password, separate from your account password, unlocks your vault.",
                    symbol: previous ? "key.horizontal" : "lock.shield")
            SecureField(previous ? "Previous account password" : "Second password", text: $password)
                .textContentType(.password)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .onSubmit(submit)
            ErrorLine(message: error)
            WideButton(title: "Unlock", working: working, action: submit).disabled(password.isEmpty || working)
            Button("Cancel") { store.cancelSignUp() }.buttonStyle(.link)
        }
    }

    private func submit() {
        guard !password.isEmpty, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.unlockSignedIn(password: password) }
            catch { self.error = error.localizedDescription; password = "" }
        }
    }
}

// MARK: - Lock screen

struct MacLockView: View {
    @Environment(PassStore.self) private var store
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @State private var attempts = 0
    @State private var confirmingSignOut = false
    @FocusState private var focused: Bool

    private var canUseBiometrics: Bool { store.biometricsEnabled && store.biometryName != nil }

    var body: some View {
        Card {
            VStack(spacing: 10) {
                LogoBadge(size: 72)
                Text("VaultSpec Pass").font(.largeTitle.weight(.bold))
                Text(store.email).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                SecureField(store.usesSecondPassword ? "Second password" : "Account password", text: $password)
                    .textContentType(.password)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($focused)
                    .onSubmit(unlock)
                    .phaseAnimator([0, 1, 0], trigger: attempts) { content, phase in
                        content.offset(x: phase * 8)
                    } animation: { _ in .spring(duration: 0.12) }
                if canUseBiometrics {
                    Button(action: unlockWithBiometrics) { Image(systemName: "touchid").font(.title2) }
                        .buttonStyle(.borderless)
                        .help("Unlock with \(store.biometryName ?? "Touch ID")")
                        .accessibilityLabel("Unlock with \(store.biometryName ?? "Touch ID")")
                }
            }
            ErrorLine(message: error)
            WideButton(title: working ? "Unlocking…" : "Unlock", working: working, action: unlock)
                .disabled(password.isEmpty || working)
            Button("Not you? Sign out") { confirmingSignOut = true }.buttonStyle(.link)
        }
        .confirmationDialog("Sign out of VaultSpec Pass?", isPresented: $confirmingSignOut) {
            Button("Sign Out", role: .destructive) { Task { await store.signOut() } }
        } message: {
            Text("Your vault stays in your account. You'll need your password to sign in again.")
        }
        .task {
            if canUseBiometrics { unlockWithBiometrics() } else { focused = true }
        }
    }

    private func unlock() {
        guard !password.isEmpty, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.unlock(password: password); password = "" }
            catch { self.error = error.localizedDescription; attempts += 1; password = ""; focused = true }
        }
    }

    private func unlockWithBiometrics() {
        Task {
            do { try await store.unlockWithBiometrics() } catch { focused = true }
        }
    }
}
