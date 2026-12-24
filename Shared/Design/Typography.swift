import SwiftUI
import CoreText

/// The VaultSpec family's typefaces, as in Mail (SIL Open Font Licence, AppResources/fonts): Public Sans for item
/// details and the editor, Source Serif 4 for titles. Values that must line up (codes, keys, card numbers) stay
/// monospaced.
enum PassFont {
    static let family = "Public Sans"
    static let serif = "Source Serif 4"

    private static let registered: Bool = {
        var any = false
        for name in ["PublicSans-Variable", "SourceSerif4-Variable"] {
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

    /// A title in Source Serif 4, set like a letterhead: semibold, following Dynamic Type.
    static func passTitle(_ style: Font.TextStyle = .title2, weight: Font.Weight = .semibold) -> Font {
        PassFont.register()
        return .custom(PassFont.serif, size: PassFont.size(style), relativeTo: style).weight(weight)
    }
}
