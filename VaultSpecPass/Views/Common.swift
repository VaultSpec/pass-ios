import SwiftUI
import UniformTypeIdentifiers

/// Form fields that can be moved between with Return.
enum FormField: Hashable { case email, password, confirmation }

/// Standalone pill field with its label above (sign-in / settings), matching Android PassField.
struct PassField: View {
    let title: String
    @Binding var text: String
    var secure = false
    var content: UITextContentType?
    var keyboard: UIKeyboardType = .default
    var symbol: String?
    var focus: FocusState<FormField?>.Binding?
    var field: FormField?
    var monospace = false

    @State private var reveal = false
    @FocusState private var localFocus: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        let focused = localFocus || (focus != nil && field != nil && focus?.wrappedValue == field)
        VStack(alignment: .leading, spacing: Space.sm) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(focused ? p.text : p.muted)
                .padding(.leading, Space.lg)
            HStack(spacing: Space.md) {
                if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(focused ? p.text : p.muted)
                        .frame(width: 22)
                }
                Group {
                    if secure && !reveal {
                        SecureField("", text: $text, prompt: Text(title).foregroundStyle(p.faint))
                    } else {
                        TextField("", text: $text, prompt: Text(title).foregroundStyle(p.faint))
                            .keyboardType(keyboard)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(monospace || (secure && reveal) ? .body.monospaced() : .body)
                    }
                }
                .textContentType(content)
                .foregroundStyle(p.text)
                .modifier(FocusIfBound(focus: focus, field: field))
                .focused($localFocus)
                if secure {
                    Button {
                        reveal.toggle()
                    } label: {
                        Image(systemName: reveal ? "eye.slash" : "eye")
                            .foregroundStyle(p.muted)
                            .frame(width: ControlSize.medium, height: ControlSize.medium)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(reveal ? "Hide" : "Show")
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, secure ? 6 : 18)
            .frame(height: ControlSize.large)
            .background(p.surface, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        focused
                            ? AnyShapeStyle(p.accent)
                            : (p.dark
                               ? AnyShapeStyle(LinearGradient(
                                   colors: [Color.white.opacity(0.10), Color.white.opacity(0.02)],
                                   startPoint: .top, endPoint: .bottom))
                               : AnyShapeStyle(p.outline)),
                        lineWidth: focused ? 1.5 : 1
                    )
            }
        }
    }
}

/// Back-compat alias while screens migrate.
typealias GlassField = PassField

private struct FocusIfBound: ViewModifier {
    let focus: FocusState<FormField?>.Binding?
    let field: FormField?

    func body(content: Content) -> some View {
        if let focus, let field { content.focused(focus, equals: field) } else { content }
    }
}

/// Full-width Ember gradient pill button with a progress state.
struct PrimaryButton: View {
    let title: String
    var working = false
    var workingTitle: String?
    var enabled = true
    var color: Color?
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        let active = enabled && !working
        let content = color != nil ? Color.white : p.onAccent
        Button(action: action) {
            HStack(spacing: 10) {
                if working { ProgressView().tint(content) }
                Text(working ? (workingTitle ?? title) : title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(active || working ? content : p.faint)
            }
            .frame(maxWidth: .infinity)
            .frame(height: ControlSize.large)
            .background {
                if !(active || working) {
                    Capsule().fill(p.raised)
                } else if let color {
                    Capsule().fill(color)
                } else {
                    Capsule().fill(BrandGradient.fill)
                }
            }
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .disabled(!active)
    }
}

/// Secondary solid pill with a lit edge.
struct SecondaryButton: View {
    let title: String
    var symbol: String?
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        Button(action: action) {
            HStack(spacing: Space.sm) {
                if let symbol { Image(systemName: symbol) }
                Text(title).font(.body.weight(.semibold))
            }
            .foregroundStyle(p.text)
            .frame(maxWidth: .infinity)
            .frame(height: ControlSize.large)
            .passPill()
        }
        .buttonStyle(.plain)
    }
}

/// Error text under a form.
struct ErrorText: View {
    let message: String?

    var body: some View {
        if let message {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(Danger)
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
    var color: Color {
        switch self {
        case .weak: Color(red: 1, green: 0x5A / 255, blue: 0x5F / 255)
        case .fair: Color(red: 1, green: 0xB0 / 255, blue: 0x20 / 255)
        case .good: .yellow
        case .strong: Color(red: 0x34 / 255, green: 0xD3 / 255, blue: 0x99 / 255)
        }
    }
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
