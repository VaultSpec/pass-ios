import SwiftUI
import UniformTypeIdentifiers

/// Form fields that can be moved between with Return.
enum FormField: Hashable { case email, password, confirmation }

/// A labelled text or secure field on Liquid Glass.
struct GlassField: View {
    let title: String
    @Binding var text: String
    var secure = false
    var content: UITextContentType?
    var keyboard: UIKeyboardType = .default
    var symbol: String?
    var focus: FocusState<FormField?>.Binding?
    var field: FormField?

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
            }
            Group {
                if secure {
                    SecureField(title, text: $text)
                } else {
                    TextField(title, text: $text)
                        .keyboardType(keyboard)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .textContentType(content)
            .modifier(FocusIfBound(focus: focus, field: field))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}

private struct FocusIfBound: ViewModifier {
    let focus: FocusState<FormField?>.Binding?
    let field: FormField?

    func body(content: Content) -> some View {
        if let focus, let field { content.focused(focus, equals: field) } else { content }
    }
}

/// Full-width prominent glass button with a progress state.
struct PrimaryButton: View {
    let title: String
    var working = false
    var workingTitle: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if working { ProgressView().tint(.white) }
                Text(working ? (workingTitle ?? title) : title).fontWeight(.semibold)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .disabled(working)
    }
}

/// Error text under a form.
struct ErrorText: View {
    let message: String?

    var body: some View {
        if let message {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
                .transition(.opacity)
        }
    }
}

@MainActor
enum Clipboard {
    /// Copies text that only stays on this device and expires after 60 seconds.
    static func copy(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: text]],
            options: [.expirationDate: Date.now.addingTimeInterval(60), .localOnly: true]
        )
    }
}

/// Random passwords from the system CSPRNG, with at least one character of each chosen kind.
nonisolated struct PasswordGenerator: Equatable, Sendable {
    var length = 20
    var uppercase = true
    var lowercase = true
    var digits = true
    var symbols = true
    var avoidAmbiguous = true

    private func sets() -> [[Character]] {
        let ambiguous = Set("0O1lI|")
        let raw: [(Bool, String)] = [
            (uppercase, "ABCDEFGHIJKLMNOPQRSTUVWXYZ"), (lowercase, "abcdefghijklmnopqrstuvwxyz"),
            (digits, "0123456789"), (symbols, "!@#$%^&*()-_=+[]{};:,.?/"),
        ]
        return raw.filter(\.0).map { Array($0.1).filter { !avoidAmbiguous || !ambiguous.contains($0) } }
    }

    func generate() -> String {
        var rng = SystemRandomNumberGenerator()
        let sets = sets().isEmpty ? [Array("abcdefghijklmnopqrstuvwxyz")] : sets()
        let all = sets.flatMap { $0 }
        var chars = sets.map { $0.randomElement(using: &rng)! }
        while chars.count < max(length, sets.count) { chars.append(all.randomElement(using: &rng)!) }
        return String(chars.shuffled(using: &rng))
    }

    /// Bits of entropy for this configuration.
    var entropy: Double { Double(length) * log2(Double(max(sets().flatMap { $0 }.count, 2))) }
}

/// Rough strength from length and character variety, for the sign-up meter.
nonisolated enum Strength: Int, Comparable {
    case weak, fair, good, strong

    static func < (a: Strength, b: Strength) -> Bool { a.rawValue < b.rawValue }

    init(_ password: String) {
        var pool = 0
        if password.contains(where: \.isLowercase) { pool += 26 }
        if password.contains(where: \.isUppercase) { pool += 26 }
        if password.contains(where: \.isNumber) { pool += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { pool += 32 }
        let bits = Double(password.count) * log2(Double(max(pool, 1)))
        self = bits < 45 ? .weak : bits < 60 ? .fair : bits < 80 ? .good : .strong
    }

    var label: String { ["Weak", "Fair", "Good", "Strong"][rawValue] }
    var color: Color { [Color.red, .orange, .yellow, .green][rawValue] }
}

/// Small coloured meter under a new password.
struct StrengthMeter: View {
    let password: String

    var body: some View {
        let strength = Strength(password)
        HStack(spacing: 8) {
            ForEach(0..<4) { i in
                Capsule().fill(i <= strength.rawValue ? strength.color : Color.secondary.opacity(0.25))
                    .frame(height: 5)
            }
            Text(password.isEmpty ? " " : strength.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(strength.color)
                .frame(width: 52, alignment: .trailing)
        }
        .animation(.smooth, value: strength)
        .opacity(password.isEmpty ? 0.4 : 1)
    }
}
