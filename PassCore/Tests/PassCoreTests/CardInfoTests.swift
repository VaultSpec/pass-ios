import Foundation
import Testing
@testable import PassCore

struct CardNetworkTests {
    // Published test numbers for each network.
    @Test(arguments: [
        ("4111 1111 1111 1111", CardNetwork.visa),
        ("4012888888881881", .visa),
        ("5555555555554444", .mastercard),
        ("5105105105105100", .mastercard),
        ("2223003122003222", .mastercard),
        ("2720999999999999", .mastercard),
        ("6070-8100-0000-0006", .rupay),
        ("6521 5300 0000 0006", .rupay),
        ("8171 0000 0000 0004", .rupay),
        ("5085 0000 0000 0000", .rupay),
        ("378282246310005", .amex),
        ("371449635398431", .amex),
        ("6011111111111117", .discover),
        ("6445644564456445", .discover),
        ("6500000000000002", .discover),
        ("6221260000000000", .discover),
        ("30569309025904", .diners),
        ("38520000023237", .diners),
        ("36227206271667", .diners),
        ("3530111333300000", .jcb),
        ("3566002020360505", .jcb),
    ])
    func detectsTheNetworkFromThePrefix(number: String, network: CardNetwork) {
        #expect(CardNetwork.detect(number: number) == network)
    }

    @Test func unknownOrTooShortNumbersHaveNoNetwork() {
        #expect(CardNetwork.detect(number: "") == nil)
        #expect(CardNetwork.detect(number: "abcd") == nil)
        #expect(CardNetwork.detect(number: "9999 0000 0000 0000") == nil)
        #expect(CardNetwork.detect(number: "1234") == nil)
        // One digit is enough only where the prefix is unambiguous.
        #expect(CardNetwork.detect(number: "4") == .visa)
        #expect(CardNetwork.detect(number: "5") == nil)
    }

    @Test func namesMatchStoredCardTypes() {
        #expect(CardNetwork.named("Visa") == .visa)
        #expect(CardNetwork.named("  VISA  ") == .visa)
        #expect(CardNetwork.named("MasterCard") == .mastercard)
        #expect(CardNetwork.named("Rupay") == .rupay)
        #expect(CardNetwork.named("American Express") == .amex)
        #expect(CardNetwork.named("amex") == .amex)
        #expect(CardNetwork.named("Diners Club") == .diners)
        #expect(CardNetwork.named("Discover") == .discover)
        #expect(CardNetwork.named("JCB") == .jcb)
        #expect(CardNetwork.named("Debit") == nil)
        #expect(CardNetwork.named("") == nil)
        for network in CardNetwork.allCases { #expect(CardNetwork.named(network.name) == network) }
    }

    @Test func storedCardTypeOverridesTheNumber() throws {
        let card = try parse(#"{"type":"card","title":"Co-branded","number":"6070810000000006","card_type":"Visa"}"#)
        #expect(card.cardNetwork == .visa)
        #expect(card.subtitle == "Visa •••• 0006")
        let detected = try parse(#"{"type":"card","title":"Detected","number":"6070810000000006"}"#)
        #expect(detected.cardNetwork == .rupay)
        let unknownType = try parse(#"{"type":"card","title":"Other","number":"4111111111111111","card_type":"Maestro"}"#)
        #expect(unknownType.cardNetwork == .visa)
    }

    @Test func importedTypeFieldBecomesTheCardType() throws {
        let card = try parse(#"""
        {"type":"card","title":"Debit Card","number":"5555555555554444",
         "fields":[{"id":"t","label":"type","kind":"text","value":"Visa"},{"id":"z","label":"ZIP","kind":"text","value":"560001"}]}
        """#)
        #expect(card.legacyCardTypeField?.id == "t")
        #expect(card.cardNetwork == .visa)
        let shown = card.promotingLegacyCardType()
        #expect(shown.text("card_type") == "Visa")
        #expect(shown.customFields.map(\.id) == ["z"])
        #expect(shown.legacyCardTypeField == nil)
        // Once card_type is set, the payload is left alone.
        #expect(shown.promotingLegacyCardType() == shown)
    }

    @Test func aTypeFieldThatIsNotANetworkStays() throws {
        let card = try parse(#"""
        {"type":"card","title":"Card","fields":[{"id":"t","label":"Type","kind":"text","value":"Debit"}]}
        """#)
        #expect(card.legacyCardTypeField == nil)
        #expect(card.promotingLegacyCardType() == card)
        let brand = try parse(#"""
        {"type":"card","title":"Card","fields":[{"id":"b","label":"Brand","kind":"text","value":"Maestro"}]}
        """#)
        #expect(brand.promotingLegacyCardType().text("card_type") == "Maestro")
        let login = try parse(#"""
        {"type":"login","title":"Site","fields":[{"id":"t","label":"type","kind":"text","value":"Visa"}]}
        """#)
        #expect(login.legacyCardTypeField == nil)
    }

    private func parse(_ json: String) throws -> ItemPayload {
        try JSONDecoder().decode(ItemPayload.self, from: Data(json.utf8))
    }
}

struct IndianBankTests {
    @Test func bankNamesAndAliases() {
        #expect(IndianBank.named("State Bank of India") == .sbi)
        #expect(IndianBank.named("SBI") == .sbi)
        #expect(IndianBank.named("hdfc bank") == .hdfc)
        #expect(IndianBank.named("ICICI") == .icici)
        #expect(IndianBank.named("Kotak Mahindra Bank") == .kotak)
        #expect(IndianBank.named("IDFC FIRST Bank") == .idfcFirst)
        #expect(IndianBank.named("Bank of Baroda") == .bankOfBaroda)
        #expect(IndianBank.named("Yes Bank") == .yes)
        #expect(IndianBank.named("Chase") == nil)
        for bank in IndianBank.allCases { #expect(IndianBank.named(bank.name) == bank) }
    }

    @Test func titlesMentioningABank() {
        #expect(IndianBank.mentioned(in: "HDFC Millennia") == .hdfc)
        #expect(IndianBank.mentioned(in: "SBI SimplyCLICK") == .sbi)
        #expect(IndianBank.mentioned(in: "Axis Ace") == .axis)
        #expect(IndianBank.mentioned(in: "Yes Bank") == .yes)
        // Common words don't match.
        #expect(IndianBank.mentioned(in: "Yes, the travel card") == nil)
        #expect(IndianBank.mentioned(in: "Union Square rewards") == nil)
        #expect(IndianBank.mentioned(in: "Debit Card") == nil)
    }

    @Test func bankNameBeatsTheTitle() throws {
        let card = try JSONDecoder().decode(ItemPayload.self, from: Data(
            #"{"type":"card","title":"HDFC Millennia","bank_name":"Axis Bank"}"#.utf8))
        #expect(card.indianBank == .axis)
    }
}

struct VaultSpecDomainTests {
    @Test(arguments: [
        "vaultspec.me", "https://vaultspec.me", "https://pass.vaultspec.me/login", "vaultspec.in", "www.vaultspec.in",
        "https://accounts.vaultspec.me/", "VAULTSPEC.ME", "vaultspec.com", "app.vaultspec.co.in", "vaultspec.dev:8443",
    ])
    func vaultSpecSites(_ url: String) {
        #expect(VaultSpecDomain.matches(url))
    }

    @Test(arguments: [
        "", "vaultspec", "notvaultspec.me", "vaultspec-phish.me", "vaultspec.me.evil.com", "vaultspec.evil.com",
        "https://evil.com/vaultspec.me", "https://evil.com?u=vaultspec.me", "vaultspec.m3", "vault-spec.me", "github.com",
    ])
    func otherSites(_ url: String) {
        #expect(!VaultSpecDomain.matches(url))
    }

    @Test func itemsWithAVaultSpecWebsite() throws {
        let login = try JSONDecoder().decode(ItemPayload.self, from: Data(
            #"{"type":"login","title":"VaultSpec","urls":["https://github.com","https://pass.vaultspec.me"]}"#.utf8))
        #expect(login.isVaultSpecItem)
        let other = try JSONDecoder().decode(ItemPayload.self, from: Data(
            #"{"type":"login","title":"VaultSpec","urls":["https://github.com"]}"#.utf8))
        #expect(!other.isVaultSpecItem)
    }
}
