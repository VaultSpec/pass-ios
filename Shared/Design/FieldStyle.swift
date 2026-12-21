import SwiftUI
import PassCore

/// Card network or bank logo only — plain fields have no leading icon (matches Android).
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
            EmptyView()
        }
    }
}

/// A plain field label (no coloured icon tile). Card/bank logos still show when present.
struct FieldLabel: View {
    let text: String
    let style: FieldStyle
    var glyph: CGFloat = 22
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        HStack(spacing: 8) {
            if style.logo != nil { FieldGlyph(style: style, size: glyph) }
            Text(text).foregroundStyle(p.muted)
        }
    }
}

extension EnvironmentValues {
    /// Optional field style (card/bank logos on edit rows). Icons are not drawn.
    @Entry var fieldStyle: FieldStyle? = nil
}

/// A field laid out as a muted label over its value, with any buttons on the right.
struct StackedField<Value: View, Trailing: View>: View {
    let label: String
    let style: FieldStyle
    var glyph: CGFloat = 28
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var value: () -> Value
    @ViewBuilder var trailing: () -> Trailing

    init(label: String, style: FieldStyle, glyph: CGFloat = 28, @ViewBuilder value: @escaping () -> Value,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.label = label; self.style = style; self.glyph = glyph; self.value = value; self.trailing = trailing
    }

    var body: some View {
        let p = PassColors.current(scheme)
        HStack(spacing: 10) {
            if style.logo != nil { FieldGlyph(style: style, size: glyph) }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.pass(.caption, weight: .semibold))
                    .foregroundStyle(p.muted)
                value()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            trailing()
        }
    }
}
