import Foundation

/// A card's payment network. Stored in a card's `card_type` as `name` (protocol §6); detected from the
/// number's leading digits when not set.
public nonisolated enum CardNetwork: String, CaseIterable, Identifiable, Sendable {
    case visa, mastercard, rupay, amex, discover, diners, jcb

    public var id: String { rawValue }

    /// The value written to `card_type`.
    public var name: String {
        switch self {
        case .visa: "Visa"
        case .mastercard: "Mastercard"
        case .rupay: "RuPay"
        case .amex: "American Express"
        case .discover: "Discover"
        case .diners: "Diners Club"
        case .jcb: "JCB"
        }
    }

    /// Shown before the last four digits in lists.
    public var shortName: String { self == .amex ? "Amex" : name }

    /// What `card_type` or an imported "type"/"brand" field may say for this network.
    private var aliases: [String] {
        switch self {
        case .visa: ["visa", "visa debit", "visa credit", "visa electron"]
        case .mastercard: ["mastercard", "master card"]
        case .rupay: ["rupay", "ru pay"]
        case .amex: ["american express", "americanexpress", "amex"]
        case .discover: ["discover", "discover card"]
        case .diners: ["diners club", "diners", "dinersclub", "diners club international"]
        case .jcb: ["jcb"]
        }
    }

    /// The network a `card_type` value names, ignoring case, spacing and punctuation.
    public static func named(_ text: String) -> CardNetwork? {
        let key = text.lowercased().filter { $0.isLetter || $0 == " " }
            .split(separator: " ").joined(separator: " ")
        guard !key.isEmpty else { return nil }
        return allCases.first { network in network.aliases.contains(key) }
    }

    /// The network from a card number's prefix (IIN ranges). Reads only the leading digits; nothing is kept or logged.
    public static func detect(number: String) -> CardNetwork? {
        var digits = ""
        for c in number where c.isASCII && c.isNumber {
            digits.append(c)
            if digits.count == 6 { break }
        }
        guard !digits.isEmpty else { return nil }
        func prefix(_ n: Int) -> Int? { digits.count >= n ? Int(digits.prefix(n)) : nil }
        func starts(_ s: String) -> Bool { digits.hasPrefix(s) }

        if starts("4") { return .visa }
        if starts("34") || starts("37") { return .amex }
        if let p2 = prefix(2), (51...55).contains(p2) { return .mastercard }
        if let p4 = prefix(4), (2221...2720).contains(p4) { return .mastercard }
        if let p4 = prefix(4), (3528...3589).contains(p4) { return .jcb }
        if starts("36") || starts("38") || starts("39") { return .diners }
        if let p3 = prefix(3), (300...305).contains(p3) || p3 == 309 { return .diners }
        if starts("6011") { return .discover }
        if let p6 = prefix(6), (622126...622925).contains(p6) { return .discover }
        if let p3 = prefix(3), (644...649).contains(p3) { return .discover }
        // RuPay: 60, 6521-6522, 81, 82, 508 (after Discover's 6011).
        if let p4 = prefix(4), p4 == 6521 || p4 == 6522 { return .rupay }
        if starts("65") { return .discover }
        if starts("60") || starts("81") || starts("82") || starts("508") { return .rupay }
        return nil
    }
}

/// Indian banks with a bundled logo or monogram, for a card's or bank account's `bank_name`.
public nonisolated enum IndianBank: String, CaseIterable, Identifiable, Sendable {
    case sbi, hdfc, icici, axis, kotak, pnb, bankOfBaroda, canara, union, idfcFirst, yes, indusind, federal

    public var id: String { rawValue }

    /// The value written to `bank_name`.
    public var name: String {
        switch self {
        case .sbi: "State Bank of India"
        case .hdfc: "HDFC Bank"
        case .icici: "ICICI Bank"
        case .axis: "Axis Bank"
        case .kotak: "Kotak Mahindra Bank"
        case .pnb: "Punjab National Bank"
        case .bankOfBaroda: "Bank of Baroda"
        case .canara: "Canara Bank"
        case .union: "Union Bank of India"
        case .idfcFirst: "IDFC First Bank"
        case .yes: "Yes Bank"
        case .indusind: "IndusInd Bank"
        case .federal: "Federal Bank"
        }
    }

    /// Letters for the monogram when there's no logo.
    public var monogram: String {
        switch self {
        case .sbi: "SBI"
        case .hdfc: "HDFC"
        case .icici: "ICICI"
        case .axis: "AXIS"
        case .kotak: "kotak"
        case .pnb: "PNB"
        case .bankOfBaroda: "BoB"
        case .canara: "CB"
        case .union: "UBI"
        case .idfcFirst: "IDFC"
        case .yes: "YES"
        case .indusind: "IIB"
        case .federal: "FB"
        }
    }

    /// Exact names (normalised: lowercase letters and digits only) that mean this bank.
    private var names: [String] {
        switch self {
        case .sbi: ["sbi", "statebankofindia", "statebank", "sbicard", "sbicards"]
        case .hdfc: ["hdfc", "hdfcbank"]
        case .icici: ["icici", "icicibank"]
        case .axis: ["axis", "axisbank"]
        case .kotak: ["kotak", "kotakmahindra", "kotakmahindrabank", "kotakbank"]
        case .pnb: ["pnb", "punjabnationalbank"]
        case .bankOfBaroda: ["bob", "bankofbaroda", "baroda", "bobcard", "bobfinancial"]
        case .canara: ["canara", "canarabank"]
        case .union: ["union", "unionbank", "unionbankofindia", "ubi"]
        case .idfcFirst: ["idfc", "idfcfirst", "idfcfirstbank", "idfcbank"]
        case .yes: ["yes", "yesbank"]
        case .indusind: ["indusind", "indusindbank", "indus"]
        case .federal: ["federal", "federalbank"]
        }
    }

    /// Words that name this bank inside a longer title ("HDFC Millennia", "SBI SimplyCLICK"). Only distinctive ones.
    private var titleWords: [String] {
        switch self {
        case .sbi: ["sbi"]
        case .hdfc: ["hdfc"]
        case .icici: ["icici"]
        case .axis: ["axis"]
        case .kotak: ["kotak"]
        case .pnb: ["pnb"]
        case .bankOfBaroda: ["baroda"]
        case .canara: ["canara"]
        case .union: []
        case .idfcFirst: ["idfc"]
        case .yes: []
        case .indusind: ["indusind"]
        case .federal: []
        }
    }

    /// The bank a `bank_name` value names.
    public static func named(_ text: String) -> IndianBank? {
        let key = text.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !key.isEmpty else { return nil }
        return allCases.first { $0.names.contains(key) }
    }

    /// A bank named by a word in an item's title.
    public static func mentioned(in title: String) -> IndianBank? {
        let words = Set(title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        if let multi = allCases.first(where: { bank in
            bank.names.contains(title.lowercased().filter { $0.isLetter || $0.isNumber })
        }) { return multi }
        return allCases.first { bank in bank.titleWords.contains { words.contains($0) } }
    }
}

/// VaultSpec's own websites: vaultspec.me, pass.vaultspec.me, vaultspec.in and any `*.vaultspec.<tld>`.
public nonisolated enum VaultSpecDomain {
    /// Second-level labels under a country code (vaultspec.co.in).
    private static let secondLevel: Set<String> = ["co", "com", "org", "net", "ac", "gov", "edu"]

    /// Whether host (or a URL) belongs to VaultSpec.
    public static func matches(_ urlOrHost: String) -> Bool {
        guard let host = ItemPayload.host(urlOrHost)?.lowercased() else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, !labels.contains(where: \.isEmpty) else { return false }
        guard let index = labels.lastIndex(of: "vaultspec") else { return false }
        let suffix = labels[(index + 1)...]
        func isTLD(_ label: String) -> Bool { label.count >= 2 && label.allSatisfy { $0.isASCII && $0.isLetter } }
        switch suffix.count {
        case 1: return isTLD(suffix.first!)
        case 2: return secondLevel.contains(suffix.first!) && isTLD(suffix.last!)
        default: return false
        }
    }
}

public nonisolated extension ItemPayload {
    /// Labels of imported custom fields that hold a card's network ("type: Visa" from other password managers).
    private static let cardTypeLabels: Set<String> = ["type", "card type", "cardtype", "brand", "card brand", "network",
                                                      "card network", "scheme", "card scheme"]

    /// An imported custom field that only says the card's network, shown as Card Type instead (when `card_type` is blank).
    var legacyCardTypeField: CustomField? {
        guard type == .card, text("card_type").isEmpty else { return nil }
        return customFields.first { field in
            let label = field.label.lowercased().trimmingCharacters(in: .whitespaces)
            guard Self.cardTypeLabels.contains(label), !field.kind.secret else { return false }
            let value = field.value.trimmingCharacters(in: .whitespaces)
            // A bare "type" must name a network; the other labels can't mean anything else.
            return label == "type" ? CardNetwork.named(value) != nil : !value.isEmpty
        }
    }

    /// The item as the apps show and edit it: an imported "type: Visa" field becomes `card_type`. Unchanged otherwise.
    func promotingLegacyCardType() -> ItemPayload {
        guard let legacy = legacyCardTypeField else { return self }
        var copy = self
        let value = legacy.value.trimmingCharacters(in: .whitespaces)
        copy.setText("card_type", CardNetwork.named(value)?.name ?? value)
        copy.customFields = customFields.filter { $0.id != legacy.id }
        return copy
    }

    /// The card's network: from `card_type` (or an imported type field), else from the number.
    var cardNetwork: CardNetwork? {
        guard type == .card else { return nil }
        let stated = text("card_type").isEmpty ? (legacyCardTypeField?.value ?? "") : text("card_type")
        if let named = CardNetwork.named(stated) { return named }
        return CardNetwork.detect(number: text("number"))
    }

    /// The Indian bank of a card or bank account: from `bank_name`, else a card's title.
    var indianBank: IndianBank? {
        guard type == .card || type == .bankAccount else { return nil }
        if let named = IndianBank.named(text("bank_name")) { return named }
        return IndianBank.mentioned(in: title)
    }

    /// Whether one of the item's websites is VaultSpec's own.
    var isVaultSpecItem: Bool {
        let sites: [String] = switch type {
        case .login: urls
        case .server: [text("url")]
        case .apiCredential: [text("hostname")]
        default: urls
        }
        return sites.contains(where: VaultSpecDomain.matches)
    }
}
