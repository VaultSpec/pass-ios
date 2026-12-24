import SwiftUI
import PassCore

/// The VaultSpec family look, as in Mail: paper and navy ink by day, navy paper at night, hairline rows. Ember is
/// Pass's one action colour (primary buttons); selection and links use ink and link blue. Mirrors Android Theme.kt
/// and the web app's styles.css.
enum PassColors {
    struct Palette {
        let background, surface, raised, pressed, well: Color
        let outline, strong, highlight: Color
        let text, muted, faint: Color
        /// Fills for primary controls; text/icons use accentText.
        let accent, onAccent, accentText: Color
        /// Navy ink for selection and filled secondary marks, and the blue for links.
        let ink, onInk, link: Color
        let dark: Bool
    }

    static let dark = Palette(
        background: Color(hex: 0x0D1322),
        surface: Color(hex: 0x152035),
        raised: Color(hex: 0x1C2842),
        pressed: Color(hex: 0x24314F),
        well: Color(hex: 0x101828),
        outline: Color(hex: 0x222E47),
        strong: Color(hex: 0x34425F),
        highlight: .clear,
        text: Color(hex: 0xEEF1F7),
        muted: Color(hex: 0xA0AAC0),
        faint: Color(hex: 0x8E99B2),
        accent: Color(hex: 0xD83A16),
        onAccent: .white,
        accentText: Color(hex: 0xFF8A66),
        ink: Color(hex: 0xE8ECF5),
        onInk: Color(hex: 0x101A2E),
        link: Color(hex: 0xA9BFF2),
        dark: true
    )

    static let light = Palette(
        background: Color(hex: 0xFBFBF8),
        surface: .white,
        raised: Color(hex: 0xEEF0F4),
        pressed: Color(hex: 0xE4E8EF),
        well: Color(hex: 0xF4F5F8),
        outline: Color(hex: 0xE1E5EC),
        strong: Color(hex: 0xC6CDD9),
        highlight: .clear,
        text: Color(hex: 0x16213A),
        muted: Color(hex: 0x56607A),
        faint: Color(hex: 0x626B82),
        accent: Color(hex: 0xD83A16),
        onAccent: .white,
        accentText: Color(hex: 0xBF3010),
        ink: Color(hex: 0x16213A),
        onInk: .white,
        link: Color(hex: 0x24448A),
        dark: false
    )

    static func current(_ scheme: ColorScheme) -> Palette { scheme == .dark ? dark : light }
}

enum Accent {
    static func text(_ scheme: ColorScheme) -> Color { PassColors.current(scheme).accentText }
}

/// Pass's ember, the logo and primary-button colour.
let Ember = Color(red: 0xD8 / 255, green: 0x3A / 255, blue: 0x16 / 255)
/// Was the second stop of the old ember-to-magenta gradient; now the family's link blue, for the few places that
/// needed a second colour.
let Magenta = Color(red: 0x3B / 255, green: 0x63 / 255, blue: 0xB8 / 255)
let Danger = Color(red: 0xD9 / 255, green: 0x4A / 255, blue: 0x42 / 255)
let Warning = Color(red: 0xC8 / 255, green: 0x8A / 255, blue: 0x1C / 255)
let Success = Color(red: 0x3F / 255, green: 0x9A / 255, blue: 0x6E / 255)
let Favorite = Color(red: 0xC9 / 255, green: 0x8A / 255, blue: 0x1E / 255)

enum Space {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

enum Radius {
    static let small: CGFloat = 10
    static let medium: CGFloat = 14
    static let large: CGFloat = 18
}

enum ControlSize {
    static let large: CGFloat = 56
    static let medium: CGFloat = 44
    static let small: CGFloat = 32
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }

    /// Relative luminance for swapping near-black / near-white brand glyphs.
    var luminance: Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if canImport(UIKit)
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        (NSColor(self).usingColorSpace(.sRGB) ?? .black).getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        // WCAG relative luminance (linear light), the same as Compose's luminance() on Android.
        func linear(_ c: CGFloat) -> Double {
            let c = Double(c)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// WCAG contrast ratio between two colours.
    func contrast(with other: Color) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// This colour lifted toward white, keeping its hue, until it reaches `ratio` against `background`.
    func readable(on background: Color, ratio: Double = 3.5) -> Color {
        guard contrast(with: background) < ratio else { return self }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if canImport(UIKit)
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        (NSColor(self).usingColorSpace(.sRGB) ?? .black).getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        var mixed = self
        for step in 1...10 {
            let t = CGFloat(step) / 10
            mixed = Color(.sRGB, red: Double(r + (1 - r) * t), green: Double(g + (1 - g) * t), blue: Double(b + (1 - b) * t))
            if mixed.contrast(with: background) >= ratio { break }
        }
        return mixed
    }
}

/// Primary actions: solid Ember, deep enough for white labels. Kept as a gradient type so call sites don't change.
enum BrandGradient {
    static let fill = LinearGradient(colors: [Ember, Ember], startPoint: .leading, endPoint: .trailing)
}

/// The logo tile: solid Ember, as on the web and Android.
enum LogoGradient {
    static let fill = LinearGradient(colors: [Ember, Ember], startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension View {
    /// A card: white (navy at night) on the paper with a hairline edge.
    func passCard(radius: CGFloat = Radius.medium, selected: Bool = false) -> some View {
        modifier(PassCardModifier(radius: radius, selected: selected, pill: false))
    }

    func passPill(selected: Bool = false) -> some View {
        modifier(PassCardModifier(radius: 0, selected: selected, pill: true))
    }
}

private struct PassCardModifier: ViewModifier {
    var radius: CGFloat
    var selected: Bool
    var pill: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let p = PassColors.current(scheme)
        Group {
            if pill {
                content
                    .background(selected ? p.pressed : p.surface, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                            .strokeBorder(borderStyle(p), lineWidth: 1)
                    }
            } else {
                content
                    .background(selected ? p.pressed : p.surface,
                                in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(borderStyle(p), lineWidth: 1)
                    }
            }
        }
    }

    private func borderStyle(_ p: PassColors.Palette) -> AnyShapeStyle {
        if selected { return AnyShapeStyle(p.text) }
        return AnyShapeStyle(p.outline)
    }
}
