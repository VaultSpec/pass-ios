import SwiftUI
import PassCore

/// Monochrome solid surfaces with one brand colour: Ember. Mirrors Android Theme.kt.
enum PassColors {
    struct Palette {
        let background, surface, raised, pressed, well: Color
        let outline, strong, highlight: Color
        let text, muted, faint: Color
        /// Fills for selected and primary controls; text/icons use accentText.
        let accent, onAccent, accentText: Color
        let dark: Bool
    }

    static let dark = Palette(
        background: Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0C / 255),
        surface: Color(red: 0x1B / 255, green: 0x1B / 255, blue: 0x1E / 255),
        raised: Color(red: 0x26 / 255, green: 0x26 / 255, blue: 0x2A / 255),
        pressed: Color(red: 0x2E / 255, green: 0x2E / 255, blue: 0x33 / 255),
        well: Color(red: 0x0E / 255, green: 0x0E / 255, blue: 0x10 / 255),
        outline: Color(red: 0x29 / 255, green: 0x29 / 255, blue: 0x2D / 255),
        strong: Color(red: 0x3A / 255, green: 0x3A / 255, blue: 0x40 / 255),
        highlight: Color.white.opacity(0.07),
        text: Color(red: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255),
        muted: Color(red: 0x9A / 255, green: 0x9A / 255, blue: 0xA3 / 255),
        faint: Color(red: 0x6B / 255, green: 0x6B / 255, blue: 0x73 / 255),
        accent: Color(red: 0xD8 / 255, green: 0x3A / 255, blue: 0x16 / 255),
        onAccent: .white,
        accentText: Color(red: 1, green: 0x6A / 255, blue: 0x45 / 255),
        dark: true
    )

    static let light = Palette(
        background: Color(red: 0xF2 / 255, green: 0xF2 / 255, blue: 0xF4 / 255),
        surface: .white,
        raised: Color(red: 0xEB / 255, green: 0xEB / 255, blue: 0xEE / 255),
        pressed: Color(red: 0xE2 / 255, green: 0xE2 / 255, blue: 0xE6 / 255),
        well: Color(red: 0xF2 / 255, green: 0xF2 / 255, blue: 0xF4 / 255),
        outline: Color(red: 0xE4 / 255, green: 0xE4 / 255, blue: 0xE8 / 255),
        strong: Color(red: 0xD4 / 255, green: 0xD4 / 255, blue: 0xDA / 255),
        highlight: .white,
        text: Color(red: 0x13 / 255, green: 0x1A / 255, blue: 0x2E / 255),
        muted: Color(red: 0x5B / 255, green: 0x64 / 255, blue: 0x78 / 255),
        faint: Color(red: 0x9A / 255, green: 0xA1 / 255, blue: 0xB2 / 255),
        accent: Color(red: 0xD8 / 255, green: 0x3A / 255, blue: 0x16 / 255),
        onAccent: .white,
        accentText: Color(red: 0xC4 / 255, green: 0x34 / 255, blue: 0x1A / 255),
        dark: false
    )

    static func current(_ scheme: ColorScheme) -> Palette { scheme == .dark ? dark : light }
}

enum Accent {
    static func text(_ scheme: ColorScheme) -> Color { PassColors.current(scheme).accentText }
}

let Ember = Color(red: 1, green: 0x5A / 255, blue: 0x36 / 255)
let Magenta = Color(red: 1, green: 0x2E / 255, blue: 0x7E / 255)
let Danger = Color(red: 1, green: 0x5A / 255, blue: 0x5F / 255)
let Warning = Color(red: 1, green: 0xB0 / 255, blue: 0x20 / 255)
let Success = Color(red: 0x34 / 255, green: 0xD3 / 255, blue: 0x99 / 255)
let Favorite = Color(red: 1, green: 0xD2 / 255, blue: 0x3F / 255)

enum Space {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

enum Radius {
    static let small: CGFloat = 14
    static let medium: CGFloat = 24
    static let large: CGFloat = 30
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

/// Primary actions: Ember → magenta, deep enough for white labels.
enum BrandGradient {
    static let fill = LinearGradient(
        colors: [Color(red: 0xD8 / 255, green: 0x3A / 255, blue: 0x16 / 255),
                 Color(red: 0xD4 / 255, green: 0x1F / 255, blue: 0x63 / 255)],
        startPoint: .leading, endPoint: .trailing
    )
}

enum LogoGradient {
    static let fill = LinearGradient(
        colors: [Ember, Magenta],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

extension View {
    /// Solid card: one tone up from the page with a lit top edge.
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
                    .background(selected ? p.pressed : p.surface, in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous)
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
        if selected { return AnyShapeStyle(p.accent.opacity(0.7)) }
        if p.dark {
            return AnyShapeStyle(LinearGradient(
                colors: [Color.white.opacity(0.10), Color.white.opacity(0.02)],
                startPoint: .top, endPoint: .bottom))
        }
        return AnyShapeStyle(p.outline)
    }
}
