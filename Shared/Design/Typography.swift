import SwiftUI
import CoreText

/// The VaultSpec family's typefaces, as in every VaultSpec app (SIL Open Font Licence, AppResources/fonts): IBM Plex
/// Sans for all text, titles in its heavier weights, and IBM Plex Mono for values that must line up (codes, passwords,
/// keys, card numbers).
enum PassFont {
    static let family = "IBM Plex Sans"
    static let mono = "IBM Plex Mono"

    private static let registered: Bool = {
        var any = false
        for name in ["IBMPlexSans-Variable", "IBMPlexMono-Regular", "IBMPlexMono-Bold"] {
            guard let url = AppBundle.resources.url(forResource: name, withExtension: "ttf") else { continue }
            // Fails harmlessly if another part of the process registered it first.
            any = CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) || any
        }
        return any
    }()

    /// Registers the fonts with this process once. Without them (a target that doesn't ship the fonts) text falls back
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
    /// IBM Plex Sans at a text style's size, following Dynamic Type.
    static func pass(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        pass(size: PassFont.size(style), weight: weight, relativeTo: style)
    }

    /// IBM Plex Sans at `size`, following Dynamic Type like `style`.
    static func pass(size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        PassFont.register()
        return .custom(PassFont.family, size: size, relativeTo: style).weight(weight)
    }

    /// A title: IBM Plex Sans, semibold, following Dynamic Type.
    static func passTitle(_ style: Font.TextStyle = .title2, weight: Font.Weight = .semibold) -> Font {
        pass(style, weight: weight)
    }

    /// IBM Plex Mono at a text style's size, for codes, passwords and keys: every character the same width.
    static func passMono(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        passMono(size: PassFont.size(style), weight: weight, relativeTo: style)
    }

    /// IBM Plex Mono at `size`, following Dynamic Type like `style`.
    static func passMono(size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        PassFont.register()
        return .custom(PassFont.mono, size: size, relativeTo: style).weight(weight)
    }
}
