import SwiftUI
import PassCore

// One icon set for iPhone, iPad and Mac: item types, fields, field kinds and vaults.
//
// Glyphs are Phosphor Icons, duotone weight (MIT, https://phosphoricons.com), as template SVGs in
// Shared/ItemIcons.xcassets ("ph.<name>"), tinted with each type's or field's colour. Brand marks for card networks
// and banks come from the bundled Simple Icons pack (CC0, AppResources/brand_icons); the rest are monograms.
// See ICONS.md for sources.

/// A Phosphor duotone glyph in Shared/ItemIcons.xcassets.
enum PassIcon: String, CaseIterable {
    case key, password, note, plugsConnected = "plugs-connected", creditCard = "credit-card"
    case identificationCard = "identification-card", identificationBadge = "identification-badge", bank
    case wifiHigh = "wifi-high", terminalWindow = "terminal-window", bracketsCurly = "brackets-curly", database
    case hardDrives = "hard-drives", certificate, currencyBtc = "currency-btc", at, airplaneTilt = "airplane-tilt", car
    case currencyInr = "currency-inr", ticket, timer, squaresFour = "squares-four", user, envelopeSimple = "envelope-simple"
    case clockCountdown = "clock-countdown", globe, link, phone, hash, calendarBlank = "calendar-blank"
    case calendarDots = "calendar-dots", fingerprint, paperclip, textAa = "text-aa", textAlignLeft = "text-align-left"
    case lock, lockKey = "lock-key", usersThree = "users-three", house, briefcase, shoppingBag = "shopping-bag", code
    case shield, star, folder, cards

    /// Template image; colour it with foregroundStyle.
    var image: Image { Image("ph.\(rawValue)") }
}

/// The icon a sidebar row or menu shows: one of ours, or an SF Symbol for app chrome.
enum PassGlyph: Hashable, ExpressibleByStringLiteral {
    case icon(PassIcon)
    case system(String)

    init(stringLiteral value: String) { self = .system(value) }

    var image: Image {
        switch self {
        case .icon(let icon): icon.image
        case .system(let name): Image(systemName: name)
        }
    }

    /// Drawn at roughly the size an SF Symbol has at this point size.
    func view(size: CGFloat, weight: Font.Weight = .semibold) -> some View {
        Group {
            switch self {
            case .icon(let icon):
                icon.image.resizable().scaledToFit().frame(width: size * 1.2, height: size * 1.2)
            case .system(let name):
                Image(systemName: name).font(.system(size: size, weight: weight))
            }
        }
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ title: String, glyph: PassGlyph) {
        self.init { Text(title) } icon: { glyph.image }
    }
}

// MARK: - Item types

extension ItemType {
    var icon: PassIcon {
        switch self {
        case .login: .key
        case .password: .password
        case .note: .note
        case .apiCredential: .plugsConnected
        case .card: .creditCard
        case .identity: .identificationCard
        case .bankAccount: .bank
        case .wifi: .wifiHigh
        case .sshKey: .terminalWindow
        case .environment: .bracketsCurly
        case .database: .database
        case .server: .hardDrives
        case .softwareLicense: .certificate
        case .cryptoWallet: .currencyBtc
        case .emailAccount: .at
        case .passport: .airplaneTilt
        case .driverLicense: .car
        case .aadhaar: .identificationBadge
        case .pan: .currencyInr
        case .membership: .ticket
        case .oneTimeCode: .timer
        case .other: .squaresFour
        }
    }

    var glyph: PassGlyph { .icon(icon) }

    var tint: Color {
        switch self {
        case .login: Color(hex: 0x6EA8FF)
        case .password: Color(hex: 0x2DD4BF)
        case .note: Color(hex: 0xFBBF24)
        case .apiCredential: Color(hex: 0x34D399)
        case .card: Color(hex: 0xF472B6)
        case .identity: Color(hex: 0xA78BFA)
        case .bankAccount: Color(hex: 0xFB923C)
        case .wifi: Color(hex: 0x22D3EE)
        case .sshKey: Color(hex: 0xA3E635)
        case .environment: Color(hex: 0x86EFAC)
        case .database: Color(hex: 0xF87171)
        case .server: Color(hex: 0x818CF8)
        case .softwareLicense: Color(hex: 0xFACC15)
        case .cryptoWallet: Color(hex: 0xF59E0B)
        case .emailAccount: Color(hex: 0x38BDF8)
        case .passport: Color(hex: 0xC084FC)
        case .driverLicense: Color(hex: 0x4ADE80)
        case .aadhaar: Color(hex: 0xFB923C)
        case .pan: Color(hex: 0x60A5FA)
        case .membership: Color(hex: 0xFB7185)
        case .oneTimeCode: Color(hex: 0x5EEAD4)
        case .other: Color(hex: 0xA1A1AA)
        }
    }

    var plural: String {
        switch self {
        case .identity: "Identities"
        case .wifi: "Wi-Fi Networks"
        default: label + "s"
        }
    }
}

// MARK: - Fields

/// A logo shown in place of a field's icon.
enum FieldLogo: Equatable {
    case network(CardNetwork)
    case bank(IndianBank)
}

/// The colour and icon of a kind of detail, so an item reads at a glance: who you are (blue), secrets (ember),
/// codes (violet), where (green), how to reach you (teal), cards and numbers (indigo), dates (pink), notes (amber).
struct FieldStyle: Equatable {
    let icon: PassIcon
    let tint: Color
    var logo: FieldLogo?

    static let identity = FieldStyle(icon: .user, tint: Color(hex: 0x3B82F6))
    static let email = FieldStyle(icon: .envelopeSimple, tint: Color(hex: 0x3B82F6))
    static let secret = FieldStyle(icon: .key, tint: Color(hex: 0xF0602F))
    static let code = FieldStyle(icon: .clockCountdown, tint: Color(hex: 0xA25BF0))
    static let website = FieldStyle(icon: .globe, tint: Color(hex: 0x22B566))
    static let link = FieldStyle(icon: .link, tint: Color(hex: 0x22B566))
    static let phone = FieldStyle(icon: .phone, tint: Color(hex: 0x14B8A6))
    static let number = FieldStyle(icon: .hash, tint: Color(hex: 0x6366F1))
    static let card = FieldStyle(icon: .creditCard, tint: Color(hex: 0x6366F1))
    static let cardType = FieldStyle(icon: .cards, tint: Color(hex: 0x6366F1))
    static let bank = FieldStyle(icon: .bank, tint: Color(hex: 0xFB923C))
    static let date = FieldStyle(icon: .calendarBlank, tint: Color(hex: 0xE8508E))
    static let notes = FieldStyle(icon: .note, tint: Color(hex: 0xE0A21B))
    static let passkey = FieldStyle(icon: .fingerprint, tint: Color(hex: 0xF0602F))
    static let files = FieldStyle(icon: .paperclip, tint: Color(hex: 0x8E8E98))
    static let text = FieldStyle(icon: .textAa, tint: Color(hex: 0x8E8E98))

    /// A built-in field (by its key) or a custom field (key empty). With its value, a card type or bank shows its logo.
    static func of(key: String = "", kind: FieldKind, value: String = "") -> FieldStyle {
        switch key {
        case "username", "account_holder", "cardholder", "full_name", "father_name", "member_name", "licensed_to":
            if kind == .text { return .identity }
        case "number": return .card
        case "card_type":
            var style = FieldStyle.cardType
            style.logo = CardNetwork.named(value).map(FieldLogo.network)
            return style
        case "bank_name":
            var style = FieldStyle.bank
            style.logo = IndianBank.named(value).map(FieldLogo.bank)
            return style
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

extension FieldKind {
    var icon: PassIcon {
        switch self {
        case .concealed, .concealedMultiline: .key
        case .totp: .clockCountdown
        case .url: .link
        case .email: .envelopeSimple
        case .phone: .phone
        case .date: .calendarBlank
        case .monthYear: .calendarDots
        case .multiline: .textAlignLeft
        case .text: .textAa
        case .number: .hash
        }
    }
}

// MARK: - Vaults

/// Icons a vault can have, stored by name in its encrypted metadata ("icon"). Same names as Android.
enum VaultIcon {
    static let all: [(name: String, icon: PassIcon)] = [
        ("vault", .lock), ("personal", .user), ("home", .house), ("family", .usersThree),
        ("work", .briefcase), ("finance", .bank), ("travel", .airplaneTilt), ("shopping", .shoppingBag),
        ("code", .code), ("shield", .shield), ("star", .star), ("folder", .folder),
    ]

    static func icon(_ name: String) -> PassIcon { all.first { $0.name == name }?.icon ?? .folder }
    static func glyph(_ name: String) -> PassGlyph { .icon(icon(name)) }
}

// MARK: - Card networks and banks

extension CardNetwork {
    /// Simple Icons slug in the bundled pack, if it has this network.
    var brandSlug: String? {
        switch self {
        case .visa: "visa"
        case .mastercard: "mastercard"
        case .amex: "americanexpress"
        case .discover: "discover"
        case .diners: "dinersclub"
        case .jcb: "jcb"
        case .rupay: nil
        }
    }

    /// Brand colour, for the wordmark when there's no bundled logo.
    var color: Color {
        switch self {
        case .visa: Color(hex: 0x1A1F71)
        case .mastercard: Color(hex: 0xEB001B)
        case .rupay: Color(hex: 0xF37021)
        case .amex: Color(hex: 0x2E77BC)
        case .discover: Color(hex: 0xFF6000)
        case .diners: Color(hex: 0x004C97)
        case .jcb: Color(hex: 0x0B4EA2)
        }
    }

    var brandIcon: BrandIcon? { brandSlug.flatMap(BrandIconPack.find) }
}

extension IndianBank {
    /// Simple Icons slug in the bundled pack, if it has this bank's mark.
    var brandSlug: String? {
        switch self {
        case .hdfc: "hdfcbank"
        case .icici: "icicibank"
        case .axis: "axisbank"
        default: nil
        }
    }

    /// The bank's brand colour, behind its mark or monogram.
    var color: Color {
        switch self {
        case .sbi: Color(hex: 0x22409A)
        case .hdfc: Color(hex: 0x004B8D)
        case .icici: Color(hex: 0xAE282E)
        case .axis: Color(hex: 0x971A4D)
        case .kotak: Color(hex: 0xED1C24)
        case .pnb: Color(hex: 0xA6192E)
        case .bankOfBaroda: Color(hex: 0xF15A22)
        case .canara: Color(hex: 0x0091D5)
        case .union: Color(hex: 0x1C4DA1)
        case .idfcFirst: Color(hex: 0x9C1D26)
        case .yes: Color(hex: 0x0047BA)
        case .indusind: Color(hex: 0x8B1D41)
        case .federal: Color(hex: 0x0B3C7D)
        }
    }

    var brandIcon: BrandIcon? { brandSlug.flatMap(BrandIconPack.find) }
}

// MARK: - Views

/// The type's duotone icon on a dark disc.
struct TypeTile: View {
    let type: ItemType
    var size: CGFloat = 48
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        type.icon.image
            .resizable()
            .scaledToFit()
            .foregroundStyle(type.tint)
            .frame(width: size * 0.5, height: size * 0.5)
            .frame(width: size, height: size)
            .background(p.well, in: Circle())
            .overlay { Circle().strokeBorder(edgeStroke(p), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

/// VaultSpec's own items show the Pass icon; logins a brand logo (or monogram); cards their bank and network;
/// everything else its type disc.
struct ItemIcon: View {
    let payload: ItemPayload
    var size: CGFloat = 48

    var body: some View {
        if payload.isVaultSpecItem {
            LogoBadge(size: size)
        } else {
            switch payload.type {
            case .login:
                ServiceIcon(queries: payload.urls + [payload.title], size: size) {
                    ServiceMonogram(name: payload.displayTitle, size: size)
                }
            case .card:
                CardIcon(network: payload.cardNetwork, bank: payload.indianBank, size: size)
            case .bankAccount:
                if let bank = payload.indianBank { BankLogo(bank: bank, size: size) } else { TypeTile(type: .bankAccount, size: size) }
            default:
                TypeTile(type: payload.type, size: size)
            }
        }
    }
}

/// A card: its bank's logo with the network on a small card in the corner, or the network alone, or the card icon.
struct CardIcon: View {
    let network: CardNetwork?
    let bank: IndianBank?
    var size: CGFloat = 48

    init(network: CardNetwork?, bank: IndianBank?, size: CGFloat = 48) {
        self.network = network; self.bank = bank; self.size = size
    }

    /// For an editor: the values being typed.
    init(values: [String: String], title: String, size: CGFloat) {
        self.init(network: CardNetwork.named(values["card_type"] ?? "") ?? CardNetwork.detect(number: values["number"] ?? ""),
                  bank: IndianBank.named(values["bank_name"] ?? "") ?? IndianBank.mentioned(in: title), size: size)
    }

    var body: some View {
        if let bank {
            BankLogo(bank: bank, size: size)
                .overlay(alignment: .bottomTrailing) {
                    if let network {
                        NetworkChip(network: network, height: size * 0.36)
                            .offset(x: size * 0.08, y: size * 0.04)
                    }
                }
                .accessibilityHidden(true)
        } else if let network {
            NetworkLogo(network: network, size: size)
        } else {
            TypeTile(type: .card, size: size)
        }
    }
}

/// A card network's logo in its colours on a white disc, like on the card (the wordmark when no logo is bundled).
struct NetworkLogo: View {
    let network: CardNetwork
    var size: CGFloat = 48
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        Group {
            if let icon = network.brandIcon {
                BrandGlyph(icon: icon, color: network.color)
                    .frame(width: size * 0.54, height: size * 0.42)
            } else {
                NetworkWordmark(network: network, height: size * 0.26, onLight: true)
            }
        }
        .frame(width: size, height: size)
        .background(.white, in: Circle())
        .overlay { Circle().strokeBorder(p.dark ? Color.clear : p.outline, lineWidth: 1) }
        .accessibilityHidden(true)
    }
}

/// The network on a small white card, for the corner of a bank logo.
struct NetworkChip: View {
    let network: CardNetwork
    var height: CGFloat = 18

    var body: some View {
        Group {
            if let icon = network.brandIcon {
                BrandGlyph(icon: icon, color: network.color)
                    .frame(width: height * 1.12, height: height * 0.5)
            } else {
                NetworkWordmark(network: network, height: height * 0.5, onLight: true)
            }
        }
        .frame(width: height * 1.6, height: height)
        .background(.white, in: RoundedRectangle(cornerRadius: height * 0.22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: height * 0.22, style: .continuous)
                .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
    }
}

/// The network's name set in its colours, for networks without a bundled logo (RuPay).
private struct NetworkWordmark: View {
    let network: CardNetwork
    var height: CGFloat
    var onLight = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = !onLight && scheme == .dark
        HStack(spacing: 0) {
            if network == .rupay {
                Text("Ru").foregroundStyle(dark ? Color(hex: 0x8FB2FF) : Color(hex: 0x1B3F8F))
                Text("Pay").foregroundStyle(network.color)
            } else {
                Text(network.shortName).foregroundStyle(network.color)
            }
        }
        .font(.system(size: height, weight: .heavy).italic())
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .padding(.horizontal, height * 0.2)
    }
}

/// A bank's mark (or monogram) in white on its brand colour.
struct BankLogo: View {
    let bank: IndianBank
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let icon = bank.brandIcon {
                BrandGlyph(icon: icon, color: .white)
                    .frame(width: size * 0.5, height: size * 0.5)
            } else {
                Text(bank.monogram)
                    .font(.system(size: size * (bank.monogram.count <= 3 ? 0.32 : 0.26), weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, size * 0.12)
            }
        }
        .frame(width: size, height: size)
        .background {
            Circle().fill(LinearGradient(colors: [bank.color.mix(with: .white, by: 0.12), bank.color],
                                         startPoint: .top, endPoint: .bottom))
        }
        .overlay { Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1) }
        .accessibilityHidden(true)
    }
}

/// A bundled brand path filled with one colour, its drawn shape fitted and centred in the frame (wordmarks such as
/// Visa use the full width).
struct BrandGlyph: View {
    let icon: BrandIcon
    let color: Color

    var body: some View {
        Canvas { context, canvasSize in
            let bounds = icon.path.boundingBoxOfPath
            guard bounds.width > 0, bounds.height > 0 else { return }
            let scale = min(canvasSize.width / bounds.width, canvasSize.height / bounds.height)
            var transform = CGAffineTransform(translationX: (canvasSize.width - bounds.width * scale) / 2,
                                              y: (canvasSize.height - bounds.height * scale) / 2)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -bounds.minX, y: -bounds.minY)
            if let scaled = icon.path.copy(using: &transform) {
                context.fill(Path(scaled), with: .color(color))
            }
        }
    }
}

/// Pick a card network or Indian bank for a card's `card_type` or `bank_name`; typing anything else still works.
struct CardChoiceMenu<MenuLabel: View>: View {
    let key: String
    @Binding var text: String
    @ViewBuilder var label: () -> MenuLabel

    static func applies(to key: String, in type: ItemType) -> Bool {
        (type == .card && key == "card_type") || ((type == .card || type == .bankAccount) && key == "bank_name")
    }

    var body: some View {
        Menu {
            if key == "card_type" {
                ForEach(CardNetwork.allCases) { network in
                    Button(network.name) { text = network.name }
                }
            } else {
                ForEach(IndianBank.allCases) { bank in
                    Button(bank.name) { text = bank.name }
                }
            }
            if !text.isEmpty {
                Divider()
                Button("Clear", role: .destructive) { text = "" }
            }
        } label: {
            label()
        }
        .accessibilityLabel(key == "card_type" ? "Choose Card Type" : "Choose Bank")
    }
}
