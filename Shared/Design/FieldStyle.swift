import SwiftUI
import PassCore

/// The colour and symbol of a kind of detail, so an item reads at a glance: who you are (blue), secrets (ember),
/// codes (violet), where (green), how to reach you (teal), cards and numbers (indigo), dates (pink), notes (amber).
struct FieldStyle: Equatable {
    let symbol: String
    let tint: Color

    static let identity = FieldStyle(symbol: "person.fill", tint: Color(hex: 0x3B82F6))
    static let email = FieldStyle(symbol: "envelope.fill", tint: Color(hex: 0x3B82F6))
    static let secret = FieldStyle(symbol: "key.fill", tint: Color(hex: 0xF0602F))
    static let code = FieldStyle(symbol: "clock.fill", tint: Color(hex: 0xA25BF0))
    static let website = FieldStyle(symbol: "globe", tint: Color(hex: 0x22B566))
    static let link = FieldStyle(symbol: "link", tint: Color(hex: 0x22B566))
    static let phone = FieldStyle(symbol: "phone.fill", tint: Color(hex: 0x14B8A6))
    static let number = FieldStyle(symbol: "number", tint: Color(hex: 0x6366F1))
    static let card = FieldStyle(symbol: "creditcard.fill", tint: Color(hex: 0x6366F1))
    static let date = FieldStyle(symbol: "calendar", tint: Color(hex: 0xE8508E))
    static let notes = FieldStyle(symbol: "note.text", tint: Color(hex: 0xE0A21B))
    static let passkey = FieldStyle(symbol: "person.badge.key.fill", tint: Color(hex: 0xF0602F))
    static let files = FieldStyle(symbol: "paperclip", tint: Color(hex: 0x8E8E98))
    static let text = FieldStyle(symbol: "textformat", tint: Color(hex: 0x8E8E98))

    /// A built-in field (by its key) or a custom field (key empty).
    static func of(key: String = "", kind: FieldKind) -> FieldStyle {
        switch key {
        case "username", "account_holder", "cardholder", "full_name", "father_name", "member_name", "licensed_to":
            if kind == .text { return .identity }
        case "number": return .card
        case "account_number", "aadhaar_number", "passport_number", "pan_number", "license_number", "member_id",
             "routing_code", "swift":
            return kind.secret ? .secret : .number
        case "hostname", "imap_server", "smtp_server", "url": return .link
        case "expiry": return .date
        default: break
        }
        switch kind {
        case .concealed, .concealedMultiline: return .secret
        case .totp: return .code
        case .url: return .link
        case .email: return .email
        case .phone: return .phone
        case .date, .monthYear: return .date
        case .number: return .number
        case .text, .multiline: return .text
        }
    }
}

/// The field's symbol on a soft disc of its colour.
struct FieldGlyph: View {
    let style: FieldStyle
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: style.symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(style.tint)
            .frame(width: size, height: size)
            .background(style.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A field label: glyph plus the label in the field's colour.
struct FieldLabel: View {
    let text: String
    let style: FieldStyle
    var glyph: CGFloat = 22

    var body: some View {
        HStack(spacing: 8) {
            FieldGlyph(style: style, size: glyph)
            Text(text).foregroundStyle(style.tint)
        }
    }
}

extension EnvironmentValues {
    /// The colour and symbol for the field rows inside (iPhone and iPad editor rows read it).
    @Entry var fieldStyle: FieldStyle? = nil
}
