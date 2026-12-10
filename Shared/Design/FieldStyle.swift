import SwiftUI
import PassCore

/// The field's icon on a soft tile of its colour, or the card network's or bank's logo.
struct FieldGlyph: View {
    let style: FieldStyle
    var size: CGFloat = 26

    var body: some View {
        switch style.logo {
        case .network(let network):
            NetworkLogo(network: network, size: size)
        case .bank(let bank):
            BankLogo(bank: bank, size: size)
        case nil:
            style.icon.image
                .resizable()
                .scaledToFit()
                .foregroundStyle(style.tint)
                .frame(width: size * 0.62, height: size * 0.62)
                .frame(width: size, height: size)
                .background(style.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
                .accessibilityHidden(true)
        }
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

/// A field laid out as a coloured label over its value, both left-aligned, with any buttons on the right.
struct StackedField<Value: View, Trailing: View>: View {
    let label: String
    let style: FieldStyle
    var glyph: CGFloat = 28
    @ViewBuilder var value: () -> Value
    @ViewBuilder var trailing: () -> Trailing

    init(label: String, style: FieldStyle, glyph: CGFloat = 28, @ViewBuilder value: @escaping () -> Value,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.label = label; self.style = style; self.glyph = glyph; self.value = value; self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 10) {
            FieldGlyph(style: style, size: glyph)
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.pass(.caption, weight: .semibold))
                    .foregroundStyle(style.tint)
                value()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            trailing()
        }
    }
}
