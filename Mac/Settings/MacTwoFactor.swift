import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import PassCore

/// Settings ▸ Account ▸ Two-step sign-in: an authenticator app instead of emailed codes.
/// VaultSpec Authenticator can also approve sign-ins with a tap once it scans the QR while signed in to the same account.
struct TwoFactorSheet: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var state: APIClient.TwoFactorState?

    @State private var method = "vaultspec"
    @State private var password = ""
    @State private var code = ""
    @State private var setup: APIClient.TotpSetup?
    @State private var codes: [String]?
    @State private var typeCode = false
    @State private var scanned = false
    @State private var enabling = false
    @State private var turnOff = false
    @State private var working = false
    @State private var error: String?
    @State private var loadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.pass(.callout))
            }
            buttons
        }
        .padding(20)
        .frame(width: 500)
        .task {
            do { state = try await store.twoFactor() }
            catch { if state == nil { loadError = error.localizedDescription } }
        }
        .task(id: setup?.uri) { await waitForScan() }
    }

    // MARK: Pages

    @ViewBuilder private var content: some View {
        if let codes {
            Text("Save Your Recovery Codes").font(.passTitle(.title2))
            Text("If you lose your authenticator, each code signs you in once. They're shown only now.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: 8) {
                ForEach(Array(stride(from: 0, to: codes.count, by: 2)), id: \.self) { i in
                    GridRow {
                        Text(codes[i])
                        if i + 1 < codes.count { Text(codes[i + 1]) }
                    }
                }
            }
            .font(.passMono(.body).weight(.medium))
            .textSelection(.enabled)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        } else if let state {
            if state.totp { manage(state) } else if let setup { scan(setup) } else { choose }
        } else {
            Text("Two-Step Sign-In").font(.passTitle(.title2))
            if let loadError { Text(loadError).foregroundStyle(.secondary) } else { ProgressView().controlSize(.small) }
        }
    }

    @ViewBuilder private var choose: some View {
        Text("Set Up an Authenticator App").font(.passTitle(.title2))
        Text("Once this is on, signing in to VaultSpec Pass asks for your authenticator as well as your password, instead of a code sent to your email. VaultSpec Authenticator keeps signing in with emailed codes.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Form {
            Picker("App", selection: $method) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("VaultSpec Authenticator")
                    Text("Approve sign-ins with a tap on your phone, or use its codes.").font(.pass(.caption)).foregroundStyle(.secondary)
                }.tag("vaultspec")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Another authenticator app")
                    Text("Google Authenticator, 1Password and others. You'll type a 6-digit code.").font(.pass(.caption)).foregroundStyle(.secondary)
                }.tag("other")
            }
            .pickerStyle(.radioGroup)
            SecureField("Account password", text: $password).textContentType(.password)
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func scan(_ setup: APIClient.TotpSetup) -> some View {
        let vaultspec = setup.method == "vaultspec"
        Text(vaultspec ? "Scan with VaultSpec Authenticator" : "Scan with Your Authenticator App").font(.passTitle(.title2))
        HStack(alignment: .top, spacing: 20) {
            QRCode(text: setup.uri)
            VStack(alignment: .leading, spacing: 10) {
                if vaultspec {
                    Text("1. Open VaultSpec Authenticator on your phone.")
                    Text("2. Tap +, then scan this code.")
                    Text("3. If you're signed in to VaultSpec there, it can approve your Pass sign-ins. If not, it adds the code only.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(scanned ? "Scanned. Turning it on…" : "Waiting for your phone to scan…").foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                } else {
                    Text("Can't scan? Enter this key:").foregroundStyle(.secondary)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(setup.secret, forType: .string)
                    } label: {
                        Label(grouped(setup.secret), systemImage: "doc.on.doc").font(.passMono(.body))
                    }
                    .buttonStyle(.link)
                    .help("Copy key")
                    Text("Time-based · 6 digits · 30 seconds").font(.pass(.caption)).foregroundStyle(.secondary)
                    Text("Use an app on a device you'll always have. Don't keep it only in Pass: you'd need this code to sign in to Pass.")
                        .font(.pass(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.pass(.callout))
        }
        if !vaultspec || typeCode {
            Form {
                TextField("Code from the app", text: $code, prompt: Text("123456"))
                    .font(.passMono(.body))
                    .textContentType(.oneTimeCode)
                    .onSubmit(enable)
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Button("Not signed in on the phone? Enter the code instead") { typeCode = true }.buttonStyle(.link)
        }
    }

    @ViewBuilder private func manage(_ state: APIClient.TwoFactorState) -> some View {
        Text("Two-Step Sign-In").font(.passTitle(.title2))
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("Authenticator app on" + (since(state).map { " since \($0)" } ?? "")).font(.pass(.headline, weight: .semibold))
                Text(detail(state)).font(.pass(.callout)).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "checkmark.shield.fill").foregroundStyle(.green).font(.title2)
        }
        Form { Section {
            Picker("Action", selection: $turnOff) {
                Text("Get new recovery codes").tag(false)
                Text("Turn off").tag(true)
            }
            .pickerStyle(.radioGroup)
            .onChange(of: turnOff) { error = nil }
            SecureField("Account password", text: $password).textContentType(.password)
            TextField("Authenticator or recovery code", text: $code).font(.passMono(.body))
        } footer: {
            Text(turnOff ? "Sign-in will go back to codes sent to your email."
                         : "Your current recovery codes stop working and you get ten new ones.")
                .font(.pass(.callout)).foregroundStyle(.secondary)
        } }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        HStack {
            if let codes {
                Button("Copy Codes") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(codes.joined(separator: "\n"), forType: .string)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if let state, state.totp {
                    Button(turnOff ? "Turn Off" : "Get New Codes", role: turnOff ? .destructive : nil, action: manageSubmit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(password.isEmpty || code.trimmingCharacters(in: .whitespaces).isEmpty || working)
                } else if let setup {
                    if setup.method != "vaultspec" || typeCode {
                        Button("Turn On", action: enable)
                            .keyboardShortcut(.defaultAction)
                            .disabled(code.filter(\.isNumber).count != 6 || working)
                    }
                } else if state != nil {
                    Button("Continue", action: start)
                        .keyboardShortcut(.defaultAction)
                        .disabled(password.isEmpty || working)
                }
            }
        }
    }

    // MARK: Actions

    private func run(_ work: @escaping () async throws -> Void) {
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }

    private func start() {
        run {
            setup = try await store.totpSetup(password: password, method: method)
            password = ""
        }
    }

    private func enable() {
        guard code.filter(\.isNumber).count == 6, !working else { return }
        enabling = true
        run {
            defer { enabling = false }
            finish(try await store.totpEnable(code: code))
        }
    }

    private func manageSubmit() {
        run {
            if turnOff {
                state = try await store.totpDisable(password: password, code: code)
                dismiss()
            } else {
                finish(try await store.newRecoveryCodes(password: password, code: code))
            }
        }
    }

    private func finish(_ result: APIClient.TwoFactorState) {
        state = result
        codes = result.recoveryCodes ?? []
    }

    /// VaultSpec Authenticator: wait for the phone to scan the QR, then turn it on without a code.
    private func waitForScan() async {
        guard setup?.method == "vaultspec" else { return }
        while !Task.isCancelled, codes == nil {
            try? await Task.sleep(for: .seconds(2))
            guard !enabling, (try? await store.totpSetupClaimed()) == true, !enabling else { continue }
            enabling = true
            scanned = true
            do { finish(try await store.totpEnable()); return }
            catch { self.error = error.localizedDescription; scanned = false }
            enabling = false
        }
    }

    // MARK: Formatting

    private func since(_ state: APIClient.TwoFactorState) -> String? {
        guard let enabledAt = state.enabledAt else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: enabledAt) ?? ISO8601DateFormatter().date(from: enabledAt) else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private func detail(_ state: APIClient.TwoFactorState) -> String {
        var text = "\(state.recoveryCodesLeft) of 10 recovery codes left"
        if let approvers = state.approvers, approvers > 0 {
            text += " · approve sign-ins on " + (approvers == 1 ? "your phone" : "\(approvers) phones")
        }
        return text
    }

    private func grouped(_ key: String) -> String {
        stride(from: 0, to: key.count, by: 4).map { i in
            let start = key.index(key.startIndex, offsetBy: i)
            return String(key[start..<(key.index(start, offsetBy: 4, limitedBy: key.endIndex) ?? key.endIndex)])
        }.joined(separator: " ")
    }
}

/// The otpauth:// link as a QR code, dark on white so every scanner reads it.
private struct QRCode: View {
    let text: String

    var body: some View {
        Group {
            if let image = Self.render(text) {
                Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
            } else {
                Color.white
            }
        }
        .frame(width: 168, height: 168)
        .padding(12)
        .background(.white, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel("QR code for your authenticator app")
    }

    private static func render(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
