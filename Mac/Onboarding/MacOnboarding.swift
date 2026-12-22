import SwiftUI
import PassCore

/// Every screen before the vault opens fills the window: the brand on the left, the form on the right.
private struct Card<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let showsBrand = geo.size.width >= 760
            HStack(spacing: 0) {
                if showsBrand {
                    BrandPanel()
                        .frame(width: min(max(geo.size.width * 0.42, 340), 560))
                        .padding(10)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 22, content: content)
                        .frame(maxWidth: 380, alignment: .leading)
                        .padding(.horizontal, 48)
                        .padding(.vertical, 56)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .background(PassColors.current(scheme).background)
        .ignoresSafeArea()
    }
}

/// The left half of the sign-in and lock screens: the mark, the name, and a slow ember glow.
private struct BrandPanel: View {
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.55], [0.6, 0.5], [1, 0.45],
                [0, 1], [0.45, 1], [1, 1],
            ], colors: [
                Color(hex: 0x121214), Color(hex: 0x121214), Color(hex: 0x16121A),
                Color(hex: 0x2A1210), Color(hex: 0x1A1216), Color(hex: 0x141218),
                Ember.opacity(0.85), Magenta.opacity(0.55), Color(hex: 0x1E1020),
            ])
            LogoMark()
                .foregroundStyle(.white.opacity(0.05))
                .frame(width: 240, height: 240)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, 160)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                LogoBadge(size: 56)
                    .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
                Text("VaultSpec Pass")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                Text("Passwords, codes, SSH keys and secrets, encrypted on this Mac.")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(40)
        }
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 1)
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct Heading: View {
    let title: String
    let message: String
    var symbol: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 44, height: 44)
                    .background(.tint.opacity(0.14), in: .rect(cornerRadius: 12, style: .continuous))
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
            }
            Text(title).font(.system(size: 28, weight: .bold))
            Text(message).font(.body).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A tall, quiet field on the sign-in screens: one tone up from the page, the accent ring when focused.
private struct AuthField: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let focused: Bool

    func body(content: Content) -> some View {
        let p = PassColors.current(scheme)
        content
            .textFieldStyle(.plain)
            .font(.body)
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(p.surface, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(focused ? p.accent : p.outline, lineWidth: focused ? 1.5 : 1)
            }
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

extension View {
    fileprivate func authField(focused: Bool) -> some View { modifier(AuthField(focused: focused)) }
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
        .controlSize(.extraLarge)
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
    @State private var domain = PassStore.accountDomains[0]
    @State private var check: (available: Bool, note: String)?
    @State private var working = false
    @State private var error: String?
    @FocusState private var focus: FormField?

    enum FormField { case email, password, confirmation }

    /// Version 2: a new account is a username at one of the account domains.
    private var usernames: Bool { creating && store.accountsV2 == true }

    var body: some View {
        Card {
            Heading(title: creating ? "Create Your Account" : "Sign In to VaultSpec Pass",
                    message: creating
                        ? (usernames
                           ? "One VaultSpec account for Pass, Authenticator and what comes next. Your keys are made on this Mac; your password never leaves it."
                           : "One VaultSpec account for Pass and Authenticator. Its password also unlocks your vault, which is encrypted on this Mac.")
                        : "Use your VaultSpec account, the same one as VaultSpec Authenticator.")
            VStack(spacing: 10) {
                TextField(usernames ? "Username" : (creating ? "Email" : "Username or email"), text: $email)
                    .textContentType(.username)
                    .focused($focus, equals: .email)
                    .authField(focused: focus == .email)
                    .onSubmit { focus = .password }
                if usernames {
                    Picker("Domain", selection: $domain) {
                        ForEach(PassStore.accountDomains, id: \.self) { Text("@\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if let check {
                        Text(check.note).font(.caption)
                            .foregroundStyle(check.available ? Color.secondary : Color.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                SecureField(creating ? "Password" : "Account password", text: $password)
                    .textContentType(creating ? .newPassword : .password)
                    .focused($focus, equals: .password)
                    .authField(focused: focus == .password)
                    .onSubmit { if creating { focus = .confirmation } else { submit() } }
                if creating {
                    SecureField("Confirm password", text: $confirmation)
                        .textContentType(.newPassword)
                        .focused($focus, equals: .confirmation)
                        .authField(focused: focus == .confirmation)
                        .onSubmit(submit)
                    StrengthMeter(password: password)
                    Text("At least \(PassStore.minimumPasswordLength) characters. A few unrelated words make a strong, memorable password.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            ErrorLine(message: error)
            WideButton(title: working ? (creating ? (usernames ? "Making your keys…" : "Creating your account…") : "Checking…") : "Continue",
                       working: working, action: submit)
                .disabled(email.isEmpty || password.isEmpty || working || (usernames && check?.available != true))
            Button(creating ? "Have an account? Sign in" : "New to VaultSpec? Create an account") {
                withAnimation(.snappy) { creating.toggle(); error = nil; confirmation = "" }
            }
            .buttonStyle(.link)
        }
        .onAppear { focus = .email }
        .task { await store.checkAccounts() }
        .task(id: usernames ? "\(email)@\(domain)" : "") {
            check = nil
            let name = email.trimmingCharacters(in: .whitespaces)
            guard usernames, !name.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            check = await store.checkName(name, domain: domain)
        }
    }

    private func submit() {
        guard !email.isEmpty, !password.isEmpty, !working else { return }
        if usernames && check?.available != true { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                if usernames {
                    try await store.createAccount(name: email, domain: domain, password: password, confirmation: confirmation)
                } else if creating {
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

/// Waiting for the user's phone: VaultSpec Authenticator shows three numbers and they tap this one.
/// Polls every 2 seconds; offers a new request or a code instead once it's denied or expired.
struct MacApproveSignInView: View {
    @Environment(PassStore.self) private var store
    let approval: PassStore.SignInApproval
    @State private var problem: String?
    @State private var working = false
    @State private var error: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int(approval.expiresAt.timeIntervalSince(context.date).rounded(.up)))
            let ended = problem != nil || left == 0
            Card {
                Heading(title: ended ? "Not Approved" : "Approve on Your Phone",
                        message: ended ? (problem ?? "The request expired before it was approved.")
                                       : "Open the notification from VaultSpec Authenticator and tap this number to sign in as \(approval.email).",
                        symbol: ended ? "iphone.slash" : "iphone.radiowaves.left.and.right")
                if ended {
                    WideButton(title: "Send a New Request", working: working) {
                        act { try await store.requestApprovalAgain() }
                    }
                    .disabled(working)
                } else {
                    Text("\(approval.number)")
                        .font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
                        .accessibilityLabel("Number \(approval.number)")
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for your phone · \(left / 60):\(String(format: "%02d", left % 60))")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                ErrorLine(message: error)
                HStack(spacing: 20) {
                    Button("Use a Code Instead") { act { try await store.useCodeInstead() } }
                    Button("Cancel") { store.cancelSignUp() }
                }
                .buttonStyle(.link)
                .disabled(working)
            }
        }
        .task(id: approval.requestId) { await poll() }
    }

    private func poll() async {
        problem = nil
        try? await Task.sleep(for: .milliseconds(1500))
        while !Task.isCancelled, approval.expiresAt > .now {
            do {
                if try await store.checkApproval() { return }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
                return
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func act(_ work: @escaping () async throws -> Void) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }
}

/// The code step of signing in: the emailed code, or, with two-step sign-in on, the
/// authenticator app's code or one of the account's recovery codes.
struct MacVerifyEmailView: View {
    @Environment(PassStore.self) private var store
    let email: String
    var totp = false
    @State private var recovery = false
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @State private var notice: String?
    @FocusState private var focused: Bool

    private var usingRecovery: Bool { totp && recovery }
    private var ready: Bool { usingRecovery ? !code.trimmingCharacters(in: .whitespaces).isEmpty : code.count == 6 }

    var body: some View {
        Card {
            if usingRecovery {
                Heading(title: "Use a Recovery Code",
                        message: "Enter one of the recovery codes you saved when you set up your authenticator app. Each code works once.",
                        symbol: "key")
                TextField("xxxxx-xxxxx", text: $code)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .authField(focused: focused)
                    .onSubmit(submit)
            } else {
                Heading(title: totp ? "Enter Your Authenticator Code" : "Check Your Email",
                        message: totp ? "Open the authenticator app you set up for \(email) and enter its 6-digit code."
                                      : "Enter the 6-digit code we sent to \(email).",
                        symbol: totp ? "lock.shield" : "envelope.badge")
                TextField("000000", text: $code)
                    .font(.system(size: 30, weight: .semibold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .textContentType(.oneTimeCode)
                    .focused($focused)
                    .authField(focused: focused)
                    .onChange(of: code) { _, value in
                        let digits = String(value.filter(\.isNumber).prefix(6))
                        if digits != value { code = digits; return }
                        if digits.count == 6 { submit() }
                    }
            }
            ErrorLine(message: error)
            if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            WideButton(title: usingRecovery ? "Sign In" : "Verify", working: working, action: submit).disabled(!ready || working)
            HStack(spacing: 20) {
                if usingRecovery {
                    Button("Use the Authenticator App") { switchTo(recovery: false) }
                } else if totp {
                    Button("Use a Recovery Code") { switchTo(recovery: true) }
                } else {
                    Button("Send a New Code") {
                        Task {
                            do { try await store.resendCode(); notice = "A new code is on its way." }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                }
                Button("Cancel") { store.cancelSignUp() }
            }
            .buttonStyle(.link)
            if usingRecovery {
                Text("Lost your app and your recovery codes? Your data is encrypted, so we can't restore access for you.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { focused = true }
    }

    private func switchTo(recovery: Bool) {
        self.recovery = recovery
        code = ""
        error = nil
        focused = true
    }

    private func submit() {
        guard ready, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.verify(code: code) } catch {
                self.error = error.localizedDescription
                if !usingRecovery { code = "" }
            }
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
        let forAccount = store.pendingKitIsAccount
        Card {
            Heading(title: "Save Your Recovery Key",
                    message: forAccount
                        ? "If you forget your password, this key is the only way back into your VaultSpec account and your vault. VaultSpec never sees it and can't recover your account for you."
                        : "Your vault is encrypted with your password. If it's ever reset and you've forgotten the old one, this key is the only way back in. VaultSpec can't recover your vault for you.",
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
            WideButton(title: forAccount ? "Continue" : "Set Up Pass", working: working) {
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
        panel.nameFieldStringValue = store.pendingKitIsAccount ? "VaultSpec Account Recovery Key.txt" : "VaultSpec Pass Recovery Key.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = "\(store.pendingKitIsAccount ? "VaultSpec account" : "VaultSpec Pass") recovery key for \(store.email)\n\n\(key)\n"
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
    @State private var showingHelp = false
    @FocusState private var focused: Bool

    var body: some View {
        Card {
            Heading(title: previous ? "Enter Your Previous Password" : "Enter Your Second Password",
                    message: previous
                        ? "Your account password was changed by email, but your vault is still sealed with the old one. Enter it once and Pass will switch to your new password."
                        : "Extra security is on: a second password, separate from your account password, unlocks your vault.",
                    symbol: previous ? "key.horizontal" : "lock.shield")
            SecureField(previous ? "Previous account password" : "Second password", text: $password)
                .textContentType(.password)
                .focused($focused)
                .authField(focused: focused)
                .onSubmit(submit)
            ErrorLine(message: error)
            WideButton(title: "Unlock", working: working, action: submit).disabled(password.isEmpty || working)
            Button(previous ? "Forgot Your Previous Password?" : "Forgot Your Second Password?") { showingHelp = true }.buttonStyle(.link)
            Button("Cancel") { store.cancelSignUp() }.buttonStyle(.link)
        }
        .alert("Forgot your password?", isPresented: $showingHelp) {
            Button("OK", role: .cancel) {}
        } message: { Text(PassStore.forgotUnlockHelp(previous: previous)) }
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
    @State private var showingHelp = false
    @FocusState private var focused: Bool

    private var canUseBiometrics: Bool { store.biometricsEnabled && store.biometryName != nil }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                Text(String(store.email.prefix(1)).uppercased())
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(LogoGradient.fill, in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Unlock Your Vault").font(.system(size: 28, weight: .bold))
                    Text(store.email).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                SecureField(store.usesSecondPassword ? "Second password" : "Account password", text: $password)
                    .textContentType(.password)
                    .focused($focused)
                    .authField(focused: focused)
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
            HStack {
                if store.usesSecondPassword {
                    Button("Forgot Your Second Password?") { showingHelp = true }.buttonStyle(.link)
                    Spacer()
                }
                Button("Not you? Sign out") { confirmingSignOut = true }.buttonStyle(.link)
            }
        }
        .alert("Forgot your password?", isPresented: $showingHelp) {
            Button("OK", role: .cancel) {}
        } message: { Text(PassStore.forgotUnlockHelp(previous: false)) }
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
