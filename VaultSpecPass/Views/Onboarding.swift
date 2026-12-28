import SwiftUI
import PassCore

/// First screen for someone without an account on this device. Logo + title only (no marketing headline).
struct WelcomeView: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        NavigationStack {
            CenteredScroll {
                AdaptiveStack(spacing: 36) {
                    VStack(spacing: 16) {
                        LogoBadge(size: 96)
                        Text("VaultSpec Pass")
                            .font(.passTitle(.largeTitle))
                            .foregroundStyle(p.text)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 14) {
                        NavigationLink {
                            SignInView()
                        } label: {
                            Text("Sign In")
                                .font(.pass(.body, weight: .semibold))
                                .foregroundStyle(p.onAccent)
                                .frame(maxWidth: .infinity)
                                .frame(height: ControlSize.large)
                                .background(BrandGradient.fill, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        NavigationLink {
                            SignUpView()
                        } label: {
                            Text("Create Account")
                                .font(.pass(.body, weight: .semibold))
                                .foregroundStyle(p.text)
                                .frame(maxWidth: .infinity)
                                .frame(height: ControlSize.large)
                                .passPill()
                        }
                        .buttonStyle(.plain)

                        Text("Use your VaultSpec account, the same one as VaultSpec Authenticator.")
                            .font(.pass(.footnote)).foregroundStyle(p.muted).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(24)
                .frame(maxWidth: verticalSizeClass == .compact ? 880 : 520)
            }
            .background { Backdrop() }
        }
    }
}

/// Version 2 accounts (a username) when Cloud has them on; else the older email sign-up.
struct SignUpView: View {
    @Environment(PassStore.self) private var store

    var body: some View {
        Group {
            if store.accountsV2 == true { CreateAccountView() } else { EmailSignUpView() }
        }
        .task { await store.checkAccounts() }
    }
}

/// A username at vaultspecmail.com or vaultspec.me. Keys are made on this device; the password never leaves it.
struct CreateAccountView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var name = ""
    @State private var domain = PassStore.accountDomains[0]
    @State private var password = ""
    @State private var confirmation = ""
    @State private var check: (available: Bool, note: String)?
    @State private var working = false
    @State private var error: String?
    @FocusState private var focus: FormField?

    var body: some View {
        let p = PassColors.current(scheme)
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Text("Create Your Account").font(.passTitle(.title)).foregroundStyle(p.text)
                    Text("One VaultSpec account for Pass, Authenticator and what comes next. Your keys are made on this device; your password never leaves it.")
                        .font(.pass(.callout)).foregroundStyle(p.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 12) {
                    PassField(title: "Username", text: $name, content: .username, symbol: "person",
                              focus: $focus, field: .email)
                        .textInputAutocapitalization(.never)
                        .submitLabel(.next).onSubmit { focus = .password }
                    Picker("Domain", selection: $domain) {
                        ForEach(PassStore.accountDomains, id: \.self) { Text("@\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if let check {
                        Text(check.note).font(.pass(.footnote))
                            .foregroundStyle(check.available ? p.muted : Color.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    PassField(title: "Password", text: $password, secure: true, content: .newPassword, symbol: "key",
                              focus: $focus, field: .password)
                        .submitLabel(.next).onSubmit { focus = .confirmation }
                    PassField(title: "Confirm password", text: $confirmation, secure: true, content: .newPassword,
                              symbol: "checkmark.shield", focus: $focus, field: .confirmation)
                        .submitLabel(.go).onSubmit(submit)
                }
                StrengthMeter(password: password).padding(.horizontal, 6)
                Text("At least \(PassStore.minimumPasswordLength) characters. A few unrelated words make a strong, memorable password.")
                    .font(.pass(.footnote)).foregroundStyle(p.muted).frame(maxWidth: .infinity, alignment: .leading)
                ErrorText(message: error)
                PrimaryButton(title: "Continue", working: working, workingTitle: "Making your keys…", action: submit)
                    .disabled(!ready)
            }
            .padding(24)
            .frame(maxWidth: 520)
        }
        .background { Backdrop() }
        .navigationTitle("")
        .onAppear { focus = .email }
        .task(id: "\(name)@\(domain)") {
            check = nil
            let name = name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            check = await store.checkName(name, domain: domain)
        }
    }

    private var ready: Bool { check?.available == true && !password.isEmpty && !confirmation.isEmpty }

    private func submit() {
        guard ready, !working else { return }
        focus = nil
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.createAccount(name: name, domain: domain, password: password, confirmation: confirmation) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct EmailSignUpView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var email = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focus: FormField?

    var body: some View {
        let p = PassColors.current(scheme)
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Text("Create Your Account").font(.passTitle(.title)).foregroundStyle(p.text)
                    Text("One VaultSpec account for Pass and Authenticator. Its password also unlocks your vault, which is encrypted on this device.")
                        .font(.pass(.callout)).foregroundStyle(p.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 12) {
                    PassField(title: "Email", text: $email, content: .username, keyboard: .emailAddress, symbol: "envelope",
                              focus: $focus, field: .email)
                        .submitLabel(.next).onSubmit { focus = .password }
                    PassField(title: "Password", text: $password, secure: true, content: .newPassword, symbol: "key",
                              focus: $focus, field: .password)
                        .submitLabel(.next).onSubmit { focus = .confirmation }
                    PassField(title: "Confirm password", text: $confirmation, secure: true, content: .newPassword,
                              symbol: "checkmark.shield", focus: $focus, field: .confirmation)
                        .submitLabel(.go).onSubmit(submit)
                }
                StrengthMeter(password: password).padding(.horizontal, 6)
                Text("At least \(PassStore.minimumPasswordLength) characters. A few unrelated words make a strong, memorable password.")
                    .font(.pass(.footnote)).foregroundStyle(p.muted).frame(maxWidth: .infinity, alignment: .leading)
                ErrorText(message: error)
                PrimaryButton(title: "Continue", working: working, workingTitle: "Creating your account…", action: submit)
                    .disabled(email.isEmpty || password.isEmpty)
            }
            .padding(24)
            .frame(maxWidth: 520)
        }
        .background { Backdrop() }
        .navigationTitle("")
        .onAppear { focus = .email }
    }

    private func submit() {
        guard !email.isEmpty, !password.isEmpty, !working else { return }
        focus = nil
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.signUp(email: email, password: password, confirmation: confirmation) }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// Shown once, before the account exists: the only way back in if the password is forgotten.
struct RecoveryKitView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var saved = false
    @State private var working = false
    @State private var copied = false
    @State private var error: String?

    var body: some View {
        let key = store.pendingRecoveryKey ?? ""
        let forAccount = store.pendingKitIsAccount
        let p = PassColors.current(scheme)
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(systemName: "lifepreserver").font(.system(size: 44, weight: .medium)).foregroundStyle(p.link)
                    Text("Save Your Recovery Key").font(.passTitle(.title)).foregroundStyle(p.text)
                    Text(forAccount
                         ? "If you forget your password, this key is the only way back into your VaultSpec account and your vault. VaultSpec never sees it and can't recover your account for you."
                         : "Your vault is encrypted with your password. If it's ever reset and you've forgotten the old one, this key is the only way back in. VaultSpec can't recover your vault for you.")
                        .font(.pass(.callout)).foregroundStyle(p.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 14) {
                    Text(key)
                        .font(.passMono(.title3, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .privacySensitive()
                        .foregroundStyle(p.text)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                        .passCard(radius: Radius.medium)
                    HStack(spacing: 12) {
                        Button {
                            Clipboard.copy(key)
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .frame(maxWidth: .infinity)
                                .frame(height: ControlSize.medium)
                        }
                        ShareLink(item: "\(forAccount ? "VaultSpec account" : "VaultSpec Pass") recovery key for \(store.email)\n\(key)") {
                            Label("Save or Print", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                                .frame(height: ControlSize.medium)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(p.text)
                    .passPill()
                }

                Toggle("I've stored my recovery key somewhere safe, away from this device.", isOn: $saved)
                    .font(.pass(.callout))
                    .foregroundStyle(p.text)
                    .padding(16)
                    .passCard(radius: Radius.medium)
                ErrorText(message: error)
                PrimaryButton(title: forAccount ? "Continue" : "Set Up Pass", working: working) {
                    working = true
                    error = nil
                    Task {
                        defer { working = false }
                        do { try await store.finishSignUp() } catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(!saved)
                Button("Cancel", role: .cancel) { store.cancelSignUp() }.buttonStyle(.plain).foregroundStyle(p.muted)
            }
            .padding(24)
            .frame(maxWidth: 560)
        }
        .background { Backdrop() }
    }
}

/// Waiting for the user's phone: VaultSpec Authenticator shows three numbers and they tap this one.
/// Polls every 2 seconds; offers a new request or a code instead once it's denied or expired.
struct ApproveSignInView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let approval: PassStore.SignInApproval
    @State private var problem: String?
    @State private var working = false
    @State private var error: String?

    var body: some View {
        let p = PassColors.current(scheme)
        CenteredScroll {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, Int(approval.expiresAt.timeIntervalSince(context.date).rounded(.up)))
                let ended = problem != nil
                VStack(spacing: 22) {
                    VStack(spacing: 10) {
                        Image(systemName: ended ? "iphone.slash" : "iphone.radiowaves.left.and.right")
                            .font(.system(size: 44, weight: .medium)).foregroundStyle(p.link)
                        Text(ended ? "Not Approved" : "Approve on Your Phone")
                            .font(.passTitle(.title)).foregroundStyle(p.text).multilineTextAlignment(.center)
                        Text(ended ? (problem ?? "")
                             : "Open the notification from VaultSpec Authenticator and tap this number to sign in as \(approval.email).")
                            .font(.pass(.callout)).foregroundStyle(p.muted).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if ended {
                        PrimaryButton(title: "Send a New Request", working: working) {
                            act { try await store.requestApprovalAgain() }
                        }
                    } else {
                        Text("\(approval.number)")
                            .font(.pass(size: 72, weight: .bold).monospacedDigit())
                            .foregroundStyle(p.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                            .passCard(radius: Radius.medium)
                            .accessibilityLabel("Number \(approval.number)")
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Waiting for your phone · \(left / 60):\(String(format: "%02d", left % 60))")
                                .font(.pass(.footnote).monospacedDigit()).foregroundStyle(p.muted)
                        }
                    }
                    ErrorText(message: error)
                    HStack(spacing: 20) {
                        Button("Use a Code Instead") { act { try await store.useCodeInstead() } }
                        Button("Cancel", role: .cancel) { store.cancelSignUp() }.foregroundStyle(p.muted)
                    }
                    .buttonStyle(.plain)
                    .font(.pass(.callout))
                    .foregroundStyle(p.link)
                    .disabled(working)
                }
                .padding(24)
                .frame(maxWidth: 480)
            }
        }
        .background { Backdrop() }
        .task(id: approval.requestId) { await poll() }
    }

    private func poll() async {
        problem = nil
        try? await Task.sleep(for: .milliseconds(1500))
        var late = 0
        while !Task.isCancelled {
            do {
                if try await store.checkApproval() { return }
            } catch {
                // Denied, expired, or a problem after approval (e.g. unlocking): the wait is over
                if !Task.isCancelled { problem = error.localizedDescription }
                return
            }
            // It may have been approved just in time, so the server says when it's too late; a few tries if it can't be reached
            if approval.expiresAt <= .now {
                late += 1
                if late > 5 { problem = "The request expired before it was approved."; return }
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
struct VerifyEmailView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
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
        let p = PassColors.current(scheme)
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(systemName: usingRecovery ? "key" : totp ? "lock.shield" : "envelope.badge")
                        .font(.system(size: 44, weight: .medium)).foregroundStyle(p.link)
                    Text(usingRecovery ? "Use a Recovery Code" : totp ? "Enter Your Authenticator Code" : "Check Your Email")
                        .font(.passTitle(.title)).foregroundStyle(p.text).multilineTextAlignment(.center)
                    Text(usingRecovery
                         ? "Enter one of the recovery codes you saved when you set up your authenticator app. Each code works once."
                         : totp ? "Open the authenticator app you set up for \(email) and enter its 6-digit code."
                         : "Enter the 6-digit code we sent to \(email).")
                        .font(.pass(.callout)).foregroundStyle(p.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if usingRecovery {
                    TextField("xxxxx-xxxxx", text: $code)
                        .font(.passMono(size: 24, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .foregroundStyle(p.text)
                        .padding(18)
                        .passCard(radius: Radius.medium)
                        .submitLabel(.go)
                        .onSubmit { submit(code) }
                } else {
                    TextField("000000", text: $code)
                        .font(.pass(size: 34, weight: .semibold).monospacedDigit())
                        .multilineTextAlignment(.center)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focused)
                        .foregroundStyle(p.text)
                        .padding(18)
                        .passCard(radius: Radius.medium)
                        .onChange(of: code) { _, value in
                            let digits = String(value.filter(\.isNumber).prefix(6))
                            if digits != value { code = digits; return }
                            if digits.count == 6 { submit(digits) }
                        }
                }
                ErrorText(message: error)
                if let notice { Text(notice).font(.pass(.footnote)).foregroundStyle(p.muted) }
                PrimaryButton(title: usingRecovery ? "Sign In" : "Verify", working: working) { submit(code) }.disabled(!ready)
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
                    Button("Cancel", role: .cancel) { store.cancelSignUp() }.foregroundStyle(p.muted)
                }
                .buttonStyle(.plain)
                .font(.pass(.callout))
                .foregroundStyle(p.link)
                if usingRecovery {
                    Text("Lost your app and your recovery codes? Your data is encrypted, so we can't restore access for you.")
                        .font(.pass(.footnote)).foregroundStyle(p.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
            .frame(maxWidth: 480)
        }
        .background { Backdrop() }
        .onAppear { focused = true }
    }

    private func switchTo(recovery: Bool) {
        self.recovery = recovery
        code = ""
        error = nil
        focused = true
    }

    private func submit(_ code: String) {
        guard ready, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.verify(code: code) } catch {
                self.error = error.localizedDescription
                if !usingRecovery { self.code = "" }
            }
        }
    }
}

struct SignInView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var email = ""
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focus: FormField?

    var body: some View {
        let p = PassColors.current(scheme)
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    LogoBadge(size: 64)
                    Text("Sign In").font(.passTitle(.title)).foregroundStyle(p.text)
                    Text("Use your VaultSpec account, the same one as VaultSpec Authenticator.")
                        .font(.pass(.callout)).foregroundStyle(p.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 12) {
                    PassField(title: "Username or email", text: $email, content: .username, keyboard: .emailAddress, symbol: "envelope",
                              focus: $focus, field: .email)
                        .submitLabel(.next).onSubmit { focus = .password }
                    PassField(title: "Account password", text: $password, secure: true, content: .password, symbol: "key",
                              focus: $focus, field: .password)
                        .submitLabel(.go).onSubmit(submit)
                }
                ErrorText(message: error)
                PrimaryButton(title: "Continue", working: working, workingTitle: "Checking…", action: submit)
                    .disabled(email.isEmpty || password.isEmpty)
            }
            .padding(24)
            .frame(maxWidth: 480)
        }
        .background { Backdrop() }
        .onAppear { focus = .email }
    }

    private func submit() {
        guard !email.isEmpty, !password.isEmpty, !working else { return }
        focus = nil
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.signIn(email: email, password: password) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct LockView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.colorScheme) private var scheme
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @State private var attempts = 0
    @State private var confirmingSignOut = false
    @State private var showingHelp = false
    @FocusState private var focus: FormField?

    var body: some View {
        let p = PassColors.current(scheme)
        CenteredScroll {
            AdaptiveStack(spacing: 32) {
                VStack(spacing: 14) {
                    LogoBadge(size: 88)
                    Text("VaultSpec Pass").font(.passTitle(.largeTitle)).foregroundStyle(p.text)
                    Text(store.shownEmail).font(.pass(.callout)).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        PassField(title: store.usesSecondPassword ? "Second password" : "Account password", text: $password,
                                  secure: true, content: .password, symbol: "lock.fill", focus: $focus, field: .password)
                            .submitLabel(.go)
                            .onSubmit(unlock)
                            .phaseAnimator([0, 1, 0], trigger: attempts) { content, phase in
                                content.offset(x: phase * 10)
                            } animation: { _ in .spring(duration: 0.12) }
                        if store.biometricsEnabled, store.biometryName != nil {
                            Button(action: unlockWithBiometrics) {
                                Image(systemName: store.biometrySymbol)
                                    .font(.title2)
                                    .foregroundStyle(p.text)
                                    .frame(width: ControlSize.large, height: ControlSize.large)
                                    .passPill()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Unlock with \(store.biometryName ?? "biometrics")")
                        }
                    }
                    ErrorText(message: error)
                    PrimaryButton(title: "Unlock", working: working, workingTitle: "Unlocking…", action: unlock)
                        .disabled(password.isEmpty)
                    if store.usesSecondPassword {
                        Button("Forgot Your Second Password?") { showingHelp = true }
                            .buttonStyle(.plain).font(.pass(.footnote)).foregroundStyle(p.muted)
                    }
                    Button("Not you? Sign out") { confirmingSignOut = true }
                        .buttonStyle(.plain).font(.pass(.footnote)).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(24)
            .frame(maxWidth: verticalSizeClass == .compact ? 880 : 480)
        }
        .background { Backdrop() }
        .sensoryFeedback(.error, trigger: attempts)
        .alert("Forgot your password?", isPresented: $showingHelp) {
            Button("OK", role: .cancel) {}
        } message: { Text(PassStore.forgotUnlockHelp(previous: false)) }
        .confirmationDialog("Sign out of VaultSpec Pass?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { Task { await store.signOut() } }
        } message: {
            Text("Your vault stays in your account. You'll need your password to sign in again.")
        }
        .task {
            if store.biometricsEnabled, store.biometryName != nil { unlockWithBiometrics() } else { focus = .password }
        }
    }

    private func unlock() {
        guard !password.isEmpty, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.unlock(password: password) }
            catch { self.error = error.localizedDescription; attempts += 1; password = ""; focus = .password }
        }
    }

    private func unlockWithBiometrics() {
        Task {
            do { try await store.unlockWithBiometrics() } catch { focus = .password }
        }
    }
}

/// After signing in: the second password, or the account password from before a reset.
struct UnlockPasswordView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let previous: Bool
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @State private var showingHelp = false
    @FocusState private var focus: FormField?

    var body: some View {
        let p = PassColors.current(scheme)
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(systemName: previous ? "key.horizontal" : "lock.shield")
                        .font(.system(size: 44, weight: .medium)).foregroundStyle(p.link)
                    Text(previous ? "Enter Your Previous Password" : "Enter Your Second Password")
                        .font(.passTitle(.title)).foregroundStyle(p.text).multilineTextAlignment(.center)
                    Text(previous
                         ? "Your account password was changed by email, but your vault is still sealed with the old one. Enter it once and Pass will switch to your new password."
                         : "Extra security is on: a second password, separate from your account password, unlocks your vault.")
                        .font(.pass(.callout)).foregroundStyle(p.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                PassField(title: previous ? "Previous account password" : "Second password", text: $password, secure: true,
                          content: .password, symbol: "lock.fill", focus: $focus, field: .password)
                    .submitLabel(.go).onSubmit(submit)
                ErrorText(message: error)
                PrimaryButton(title: "Unlock", working: working, workingTitle: "Unlocking…", action: submit)
                    .disabled(password.isEmpty)
                Button(previous ? "Forgot Your Previous Password?" : "Forgot Your Second Password?") { showingHelp = true }
                    .buttonStyle(.plain).foregroundStyle(p.link)
                Button("Cancel", role: .cancel) { store.cancelSignUp() }.buttonStyle(.plain).foregroundStyle(p.muted)
            }
            .padding(24)
            .frame(maxWidth: 480)
        }
        .background { Backdrop() }
        .onAppear { focus = .password }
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
