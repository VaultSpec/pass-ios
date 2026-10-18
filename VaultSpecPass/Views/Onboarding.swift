import SwiftUI

/// First screen for someone without an account on this device.
struct WelcomeView: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        NavigationStack {
            CenteredScroll {
                AdaptiveStack(spacing: 36) {
                    VStack(spacing: 16) {
                        LogoMark().frame(width: 96, height: 96)
                        Text("VaultSpec Pass").font(.largeTitle.weight(.bold))
                        Text("Every password, end-to-end encrypted with post-quantum keys. Only you can open your vault.")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 14) {
                        NavigationLink {
                            SignUpView()
                        } label: {
                            Text("Create Account").fontWeight(.semibold).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.glassProminent).controlSize(.large)

                        NavigationLink {
                            SignInView()
                        } label: {
                            Text("Sign In").fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.glass).controlSize(.large)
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

struct SignUpView: View {
    @Environment(PassStore.self) private var store
    @State private var email = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focus: FormField?

    var body: some View {
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Text("Create Your Account").font(.title.weight(.bold))
                    Text("Your password encrypts your vault on this device. VaultSpec never sees it and can't reset it.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                GlassEffectContainer(spacing: 12) {
                    VStack(spacing: 12) {
                        GlassField(title: "Email", text: $email, content: .username, keyboard: .emailAddress, symbol: "envelope",
                                   focus: $focus, field: .email)
                            .submitLabel(.next).onSubmit { focus = .password }
                        GlassField(title: "Password", text: $password, secure: true, content: .newPassword, symbol: "key",
                                   focus: $focus, field: .password)
                            .submitLabel(.next).onSubmit { focus = .confirmation }
                        GlassField(title: "Confirm password", text: $confirmation, secure: true, content: .newPassword,
                                   symbol: "checkmark.shield", focus: $focus, field: .confirmation)
                            .submitLabel(.go).onSubmit(submit)
                    }
                }
                StrengthMeter(password: password).padding(.horizontal, 6)
                Text("At least \(PassStore.minimumPasswordLength) characters. A few unrelated words make a strong, memorable password.")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                ErrorText(message: error)
                PrimaryButton(title: "Continue", working: working, workingTitle: "Creating your keys…", action: submit)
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
            do { try await store.beginSignUp(email: email, password: password, confirmation: confirmation) }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// Shown once, before the account exists: the only way back in if the password is forgotten.
struct RecoveryKitView: View {
    @Environment(PassStore.self) private var store
    @State private var saved = false
    @State private var working = false
    @State private var copied = false
    @State private var error: String?

    var body: some View {
        let key = store.pendingRecoveryKey ?? ""
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(systemName: "lifepreserver").font(.system(size: 44, weight: .medium)).foregroundStyle(.tint)
                    Text("Save Your Recovery Key").font(.title.weight(.bold))
                    Text("If you forget your password, this key and access to \(store.email) are the only way back in. VaultSpec can't recover your vault for you.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 14) {
                    Text(key)
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .privacySensitive()
                        .padding(20)
                        .frame(maxWidth: .infinity)
                        .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    HStack(spacing: 12) {
                        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                            Clipboard.copy(key)
                            copied = true
                        }
                        ShareLink(item: "VaultSpec Pass recovery key for \(store.email)\n\(key)") {
                            Label("Save or Print", systemImage: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(.glass)
                }

                Toggle("I've stored my recovery key somewhere safe, away from this device.", isOn: $saved)
                    .font(.callout)
                    .padding(16)
                    .glassEffect(.regular, in: .rect(cornerRadius: 20))
                ErrorText(message: error)
                PrimaryButton(title: "Create Account", working: working) {
                    working = true
                    error = nil
                    Task {
                        defer { working = false }
                        do { try await store.finishSignUp() } catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(!saved)
                Button("Cancel", role: .cancel) { store.cancelSignUp() }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 560)
        }
        .background { Backdrop() }
    }
}

struct VerifyEmailView: View {
    @Environment(PassStore.self) private var store
    let email: String
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @State private var notice: String?
    @FocusState private var focused: Bool

    var body: some View {
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(systemName: "envelope.badge").font(.system(size: 44, weight: .medium)).foregroundStyle(.tint)
                    Text("Check Your Email").font(.title.weight(.bold))
                    Text("Enter the 6-digit code we sent to \(email).")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TextField("000000", text: $code)
                    .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($focused)
                    .padding(18)
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    .onChange(of: code) { _, value in
                        let digits = String(value.filter(\.isNumber).prefix(6))
                        if digits != value { code = digits; return }
                        if digits.count == 6 { submit(digits) }
                    }
                ErrorText(message: error)
                if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                PrimaryButton(title: "Verify", working: working) { submit(code) }.disabled(code.count != 6)
                HStack(spacing: 20) {
                    Button("Send a New Code") {
                        Task {
                            do { try await store.resendCode(); notice = "A new code is on its way." }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                    Button("Cancel", role: .cancel) { store.cancelSignUp() }.foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .font(.callout)
            }
            .padding(24)
            .frame(maxWidth: 480)
        }
        .background { Backdrop() }
        .onAppear { focused = true }
    }

    private func submit(_ code: String) {
        guard code.count == 6, !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await store.verify(code: code) } catch { self.error = error.localizedDescription; self.code = "" }
        }
    }
}

struct SignInView: View {
    @Environment(PassStore.self) private var store
    @State private var email = ""
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focus: FormField?

    var body: some View {
        CenteredScroll {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    LogoMark().frame(width: 64, height: 64)
                    Text("Sign In").font(.title.weight(.bold))
                }
                GlassEffectContainer(spacing: 12) {
                    VStack(spacing: 12) {
                        GlassField(title: "Email", text: $email, content: .username, keyboard: .emailAddress, symbol: "envelope",
                                   focus: $focus, field: .email)
                            .submitLabel(.next).onSubmit { focus = .password }
                        GlassField(title: "Password", text: $password, secure: true, content: .password, symbol: "key",
                                   focus: $focus, field: .password)
                            .submitLabel(.go).onSubmit(submit)
                    }
                }
                ErrorText(message: error)
                PrimaryButton(title: "Sign In", working: working, workingTitle: "Unlocking…", action: submit)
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
    @State private var password = ""
    @State private var working = false
    @State private var error: String?
    @State private var attempts = 0
    @State private var confirmingSignOut = false
    @FocusState private var focus: FormField?

    var body: some View {
        CenteredScroll {
            AdaptiveStack(spacing: 32) {
                VStack(spacing: 14) {
                    LogoMark().frame(width: 88, height: 88)
                    Text("VaultSpec Pass").font(.largeTitle.weight(.bold))
                    Text(store.email).font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        GlassField(title: "Password", text: $password, secure: true, content: .password, symbol: "lock.fill",
                                   focus: $focus, field: .password)
                            .submitLabel(.go)
                            .onSubmit(unlock)
                            .phaseAnimator([0, 1, 0], trigger: attempts) { content, phase in
                                content.offset(x: phase * 10)
                            } animation: { _ in .spring(duration: 0.12) }
                        if store.biometricsEnabled, store.biometryName != nil {
                            Button(action: unlockWithBiometrics) {
                                Image(systemName: store.biometrySymbol).font(.title2).frame(width: 34, height: 34)
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel("Unlock with \(store.biometryName ?? "biometrics")")
                        }
                    }
                    ErrorText(message: error)
                    PrimaryButton(title: "Unlock", working: working, workingTitle: "Unlocking…", action: unlock)
                        .disabled(password.isEmpty)
                    Button("Not you? Sign out") { confirmingSignOut = true }
                        .buttonStyle(.plain).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(24)
            .frame(maxWidth: verticalSizeClass == .compact ? 880 : 480)
        }
        .background { Backdrop() }
        .sensoryFeedback(.error, trigger: attempts)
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
