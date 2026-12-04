import CoreImage.CIFilterBuiltins
import SwiftUI
import PassCore

/// Two-step sign-in on the VaultSpec account: an authenticator app instead of emailed codes.
/// VaultSpec Authenticator can also approve sign-ins with a tap once it scans the QR while signed in to the same account.
struct TwoFactorView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var state: APIClient.TwoFactorState?
    @State private var setup: APIClient.TotpSetup?
    @State private var codes: [String]?
    @State private var loadError: String?

    var body: some View {
        Group {
            if let codes {
                RecoveryCodesPage(codes: codes) { dismiss() }
            } else if let state {
                if state.totp {
                    ManageTwoFactorPage(state: state, onChange: { self.state = $0 }, onCodes: { codes = $0 }) { dismiss() }
                } else if let setup {
                    ScanSetupPage(setup: setup, onEnabled: { result in
                        self.state = result
                        codes = result.recoveryCodes ?? []
                    }) { dismiss() }
                } else {
                    ChooseMethodPage(onSetup: { setup = $0 }) { dismiss() }
                }
            } else {
                FormPage(title: "Two-Step Sign-In", onClose: { dismiss() }) {
                    if let loadError { ErrorText(message: loadError) } else { ProgressView().padding(Space.xl) }
                }
            }
        }
        .task {
            do { state = try await store.twoFactor() }
            catch { if state == nil { loadError = error.localizedDescription } }
        }
    }
}

private struct ChooseMethodPage: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let onSetup: (APIClient.TotpSetup) -> Void
    let onClose: () -> Void
    @State private var method = "vaultspec"
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        let p = PassColors.current(scheme)
        FormPage(title: "Authenticator App", onClose: onClose) {
            Text("Once this is on, signing in to VaultSpec Pass asks for your authenticator as well as your password, instead of a code sent to your email. VaultSpec Authenticator keeps signing in with emailed codes.")
                .font(.footnote).foregroundStyle(p.muted)
            VStack(spacing: Space.sm) {
                option("vaultspec", symbol: "checkmark.shield", title: "VaultSpec Authenticator",
                       detail: "Approve sign-ins with a tap on your phone, or use its codes.")
                option("other", symbol: "iphone", title: "Another authenticator app",
                       detail: "Google Authenticator, 1Password and others. You'll type a 6-digit code.")
            }
            FormCard { FormRow(label: "Account password", text: $password, secret: true) }
            if let error { ErrorText(message: error) }
            PrimaryButton(title: "Continue", working: working, enabled: !password.isEmpty) {
                working = true
                error = nil
                Task {
                    defer { working = false }
                    do { onSetup(try await store.totpSetup(password: password, method: method)) }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func option(_ value: String, symbol: String, title: String, detail: String) -> some View {
        let p = PassColors.current(scheme)
        let selected = method == value
        return Button { method = value } label: {
            HStack(spacing: Space.md) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(selected ? p.accentText : p.text)
                    .frame(width: 40, height: 40)
                    .background(p.raised, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(p.text)
                    Text(detail).font(.caption).foregroundStyle(p.muted).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? p.accent : p.faint)
            }
            .padding(14)
            .passCard(radius: Radius.medium, selected: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ScanSetupPage: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    let setup: APIClient.TotpSetup
    let onEnabled: (APIClient.TwoFactorState) -> Void
    let onClose: () -> Void
    @State private var typeCode = false
    @State private var scanned = false
    @State private var code = ""
    @State private var working = false
    @State private var enabling = false
    @State private var error: String?

    private var vaultspec: Bool { setup.method == "vaultspec" }
    private var digits: String { code.filter(\.isNumber) }

    var body: some View {
        let p = PassColors.current(scheme)
        FormPage(title: vaultspec ? "Scan with VaultSpec Authenticator" : "Scan with Your App", onClose: onClose) {
            QRCodeImage(text: setup.uri)
            if vaultspec {
                VStack(alignment: .leading, spacing: 6) {
                    step(1, "Open VaultSpec Authenticator on another phone or tablet.")
                    step(2, "Tap +, then scan this code.")
                    step(3, "If you're signed in to VaultSpec there, it can approve your Pass sign-ins. If not, it adds the code only.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: Space.md) {
                    ProgressView()
                    Text(scanned ? "Scanned. Turning it on…" : "Waiting for your phone to scan…")
                        .font(.callout).foregroundStyle(p.text)
                    Spacer()
                }
                .padding(14)
                .passCard(radius: Radius.medium)
                .accessibilityElement(children: .combine)
            } else {
                Text("Can't scan? Enter this key in your app. Time-based, 6 digits, 30 seconds.")
                    .font(.footnote).foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { Clipboard.copy(setup.secret) } label: {
                    HStack {
                        Text(grouped(setup.secret)).font(.callout.monospaced()).foregroundStyle(p.text)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "doc.on.doc").foregroundStyle(p.muted)
                    }
                    .padding(14)
                    .passCard(radius: Radius.medium)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy setup key")
            }
            if let url = URL(string: setup.uri) {
                SecondaryButton(title: "Open in Authenticator App on This iPhone", symbol: "arrow.up.forward.app") {
                    openURL(url) { accepted in
                        if !accepted { error = "No app on this iPhone opens authenticator links. Scan the code from another device or enter the key." }
                    }
                }
            }
            if typeCode || !vaultspec {
                FormCard { FormRow(label: "Code from the app", text: $code, monospace: true, keyboard: .numberPad) }
                if let error { ErrorText(message: error) }
                PrimaryButton(title: "Turn On", working: working, enabled: digits.count == 6) { enable() }
            } else {
                if let error { ErrorText(message: error) }
                Button("Not signed in on the phone? Enter the code instead") { typeCode = true }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(p.accentText)
            }
            if !vaultspec {
                Text("Use an app on a device you'll always have. Don't keep it only in Pass: you'd need this code to sign in to Pass.")
                    .font(.caption).foregroundStyle(p.faint)
            }
        }
        .task(id: setup.uri) { await waitForScan() }
    }

    /// VaultSpec Authenticator: wait for the phone to scan the QR, then turn it on without a code.
    private func waitForScan() async {
        guard vaultspec else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            guard !enabling, (try? await store.totpSetupClaimed()) == true, !enabling else { continue }
            enabling = true
            scanned = true
            do { onEnabled(try await store.totpEnable()); return }
            catch { self.error = error.localizedDescription; scanned = false }
            enabling = false
        }
    }

    private func enable() {
        guard digits.count == 6, !working else { return }
        working = true
        enabling = true
        error = nil
        Task {
            defer { working = false; enabling = false }
            do { onEnabled(try await store.totpEnable(code: digits)) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        let p = PassColors.current(scheme)
        return HStack(alignment: .firstTextBaseline, spacing: Space.md) {
            Text("\(number)").font(.caption.weight(.semibold)).foregroundStyle(p.muted)
                .frame(width: 22, height: 22).background(p.well, in: Circle())
            Text(text).font(.callout).foregroundStyle(p.muted)
        }
    }

    private func grouped(_ key: String) -> String {
        stride(from: 0, to: key.count, by: 4).map { i in
            let start = key.index(key.startIndex, offsetBy: i)
            return String(key[start..<(key.index(start, offsetBy: 4, limitedBy: key.endIndex) ?? key.endIndex)])
        }.joined(separator: " ")
    }
}

/// The otpauth:// link as a QR code, dark on white so every scanner reads it.
private struct QRCodeImage: View {
    let text: String

    var body: some View {
        Group {
            if let image = Self.render(text) {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
            } else {
                Color.white
            }
        }
        .frame(width: 200, height: 200)
        .padding(14)
        .background(.white, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
        .accessibilityLabel("QR code for your authenticator app")
    }

    private static func render(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

private struct ManageTwoFactorPage: View {
    enum Action: Hashable { case codes, off }

    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let state: APIClient.TwoFactorState
    let onChange: (APIClient.TwoFactorState) -> Void
    let onCodes: ([String]) -> Void
    let onClose: () -> Void
    @State private var action: Action = .codes
    @State private var password = ""
    @State private var code = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        let p = PassColors.current(scheme)
        FormPage(title: "Two-Step Sign-In", onClose: onClose) {
            HStack(spacing: 14) {
                Image(systemName: "checkmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(Success)
                    .frame(width: 36, height: 36)
                    .background(Success.opacity(0.16), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Authenticator app on" + (since.map { " since \($0)" } ?? ""))
                        .font(.body.weight(.semibold)).foregroundStyle(p.text)
                    Text(detail).font(.caption).foregroundStyle(p.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .passCard(radius: Radius.medium)
            Picker("Action", selection: $action) {
                Text("New Recovery Codes").tag(Action.codes)
                Text("Turn Off").tag(Action.off)
            }
            .pickerStyle(.segmented)
            .onChange(of: action) { error = nil }
            Text(action == .off ? "Sign-in will go back to codes sent to your email."
                                : "Your current recovery codes stop working and you get ten new ones.")
                .font(.footnote).foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            FormCard {
                FormRow(label: "Account password", text: $password, secret: true)
                Divider().padding(.leading, Space.lg)
                FormRow(label: "Authenticator or recovery code", text: $code, monospace: true)
            }
            if let error { ErrorText(message: error) }
            PrimaryButton(title: action == .off ? "Turn Off" : "Get New Codes", working: working,
                          enabled: !password.isEmpty && !code.trimmingCharacters(in: .whitespaces).isEmpty,
                          color: action == .off ? Danger : nil) { submit() }
        }
    }

    private var since: String? {
        guard let enabledAt = state.enabledAt else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: enabledAt) ?? ISO8601DateFormatter().date(from: enabledAt) else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private var detail: String {
        var text = "\(state.recoveryCodesLeft) of 10 recovery codes left"
        if let approvers = state.approvers, approvers > 0 {
            text += " · approve sign-ins on " + (approvers == 1 ? "your phone" : "\(approvers) phones")
        }
        return text
    }

    private func submit() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                if action == .off {
                    onChange(try await store.totpDisable(password: password, code: code))
                    onClose()
                } else {
                    let result = try await store.newRecoveryCodes(password: password, code: code)
                    onChange(result)
                    onCodes(result.recoveryCodes ?? [])
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct RecoveryCodesPage: View {
    @Environment(\.colorScheme) private var scheme
    let codes: [String]
    let onDone: () -> Void
    @State private var saved = false

    var body: some View {
        let p = PassColors.current(scheme)
        FormPage(title: "Recovery Codes") {
            Text("If you lose your authenticator, each code signs you in once. They're shown only now.")
                .font(.footnote).foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: Space.sm) {
                ForEach(codes, id: \.self) { code in
                    Text(code).font(.body.monospaced().weight(.medium)).foregroundStyle(p.text).textSelection(.enabled)
                }
            }
            .padding(Space.lg)
            .passCard(radius: Radius.medium)
            HStack(spacing: Space.sm) {
                SecondaryButton(title: "Copy", symbol: "doc.on.doc") { Clipboard.copy(codes.joined(separator: "\n")) }
                ShareLink(item: "VaultSpec recovery codes\n" + codes.joined(separator: "\n")) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(p.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: ControlSize.large)
                        .passPill()
                }
                .buttonStyle(.plain)
            }
            Toggle("I've saved these codes somewhere safe.", isOn: $saved)
                .tint(p.accent)
                .font(.callout)
                .foregroundStyle(p.text)
            PrimaryButton(title: "Done", enabled: saved, action: onDone)
        }
        .interactiveDismissDisabled()
    }
}
