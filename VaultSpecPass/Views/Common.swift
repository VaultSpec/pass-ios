import SwiftUI
import UniformTypeIdentifiers
import PassCore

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
                .font(.pass(.subheadline, weight: .medium))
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
                            .font(monospace || (secure && reveal) ? .passMono(.body) : .pass(.body))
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
                            ? AnyShapeStyle(p.link)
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
                    .font(.pass(.body, weight: .semibold))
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
                Text(title).font(.pass(.body, weight: .semibold))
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
                .font(.pass(.footnote))
                .foregroundStyle(Danger)
                .transition(.opacity)
        }
    }
}

@MainActor
enum Clipboard {
    /// Seconds, if an organisation asks for less than a minute.
    static var limit: Int?

    /// Copies text that only stays on this device and expires after 60 seconds.
    static func copy(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: text]],
            options: [.expirationDate: Date.now.addingTimeInterval(Double(OrgRules.within(60, limit))), .localOnly: true]
        )
    }
}

