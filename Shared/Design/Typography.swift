import SwiftUI
import CoreText

/// Schibsted Grotesk, the typeface vaultspec.me uses (SIL Open Font Licence, AppResources/fonts), for item details
/// and the item editor. Values that must line up (codes, keys, card numbers) stay monospaced.
enum PassFont {
    static let family = "Schibsted Grotesk"

    private static let registered: Bool = {
        var any = false
        for name in ["SchibstedGrotesk-Variable", "SchibstedGrotesk-Italic-Variable"] {
            guard let url = AppBundle.resources.url(forResource: name, withExtension: "ttf") else { continue }
            // Fails harmlessly if another part of the process registered it first.
            any = CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) || any
        }
        return any
    }()

    /// Registers the font with this process once. Without it (a target that doesn't ship the font) text falls back
    /// to the system font.
    static func register() { _ = registered }

    static func size(_ style: Font.TextStyle) -> CGFloat {
        #if os(macOS)
        switch style {
        case .largeTitle: 26
        case .title: 22
        case .title2: 17
        case .title3: 15
        case .headline, .body: 13
        case .callout: 12
        case .subheadline: 11
        case .footnote: 10
        case .caption, .caption2: 10
        @unknown default: 13
        }
        #else
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
        #endif
    }
}

extension Font {
    /// The Pass typeface at a text style's size, following Dynamic Type.
    static func pass(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        PassFont.register()
        return .custom(PassFont.family, size: PassFont.size(style), relativeTo: style).weight(weight)
    }
}
