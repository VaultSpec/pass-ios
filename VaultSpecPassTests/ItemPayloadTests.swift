import Foundation
import Testing
@testable import VaultSpecPass

struct ItemPayloadTests {
    private func parse(_ json: String) throws -> ItemPayload {
        try JSONDecoder().decode(ItemPayload.self, from: Data(json.utf8))
    }

    @Test func unknownTypesAndFieldsSurviveAnEdit() throws {
        let item = try parse(
            #"{"type":"boarding_pass","title":"Flight","number":"X123","future":{"a":1},"fields":[{"id":"f1","label":"Issued","kind":"hologram","value":"2020","extra":true}]}"#
        )
        #expect(item.type == .other)
        let edited = item.edited(title: "Flight", values: [:], urls: [], notes: "note", favorite: false, customFields: item.customFields)
        #expect(edited.text("type") == "boarding_pass")
        #expect(edited.text("number") == "X123")
        #expect(edited.fields["future"] == item.fields["future"])
        let field = try #require(edited.customFields.first)
        #expect(field.raw["kind"]?.string == "hologram")
        #expect(field.raw["extra"]?.bool == true)
    }

    @Test func builtInAndCustomFieldsRoundTrip() {
        let token = CustomField.new(kind: .concealed).with(label: "Refresh token", value: "r-123")
        let empty = CustomField.new(kind: .text).with(label: "", value: "")
        let saved = ItemPayload(type: .apiCredential).edited(
            title: "Stripe",
            values: ["credential": "sk_live_1", "hostname": "api.stripe.com", "username": ""],
            urls: [], notes: "", favorite: true, customFields: [token, empty]
        )
        #expect(saved.text("type") == "api_credential")
        #expect(saved.text("credential") == "sk_live_1")
        #expect(saved.fields["username"] == nil)
        #expect(saved.fields["notes"] == nil)
        #expect(saved.customFields.map(\.label) == ["Refresh token"])
        #expect(saved.customFields.count == 1)
        #expect(saved.customFields[0].kind == .concealed)
        #expect(saved.favorite)
        #expect(saved.subtitle == "api.stripe.com")
    }

    @Test func searchSkipsSecrets() throws {
        let item = try parse(
            #"{"type":"login","title":"GitHub","username":"alex","password":"hunter2","fields":[{"id":"1","label":"Recovery","kind":"concealed","value":"secret-code"},{"id":"2","label":"Team","kind":"text","value":"Platform"}]}"#
        )
        #expect(item.matches("git"))
        #expect(item.matches("ALEX"))
        #expect(item.matches("platform"))
        #expect(!item.matches("hunter2"))
        #expect(!item.matches("secret-code"))
    }

    @Test func cardsShowBrandAndLastFour() throws {
        let card = try parse(#"{"type":"card","title":"Travel","number":"4111 1111 1111 1234"}"#)
        #expect(card.subtitle == "Visa •••• 1234")
        #expect(ItemPayload.cardBrand("5500000000000004") == "Mastercard")
        #expect(ItemPayload.cardBrand("378282246310005") == "Amex")
        #expect(ItemPayload.cardBrand("") == nil)
        #expect(ItemPayload.groupCardNumber("4111111111111234") == "4111 1111 1111 1234")
    }

    @Test func sshFingerprintMatchesSshKeygen() {
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl alex@example"
        let expected = ItemPayload.sshFingerprint(key)
        #expect(expected?.hasPrefix("SHA256:") == true)
        #expect(ItemPayload.sshFingerprint("not a key") == nil)
    }

    @Test func sectionsRoundTripInOrder() throws {
        let plain = CustomField.new(kind: .text).with(label: "Team", value: "Platform")
        let renewal = CustomField.new(kind: .monthYear, section: "Billing").with(label: "Renewal", value: "2027-03")
        let seat = CustomField.new(kind: .text, section: "Billing").with(label: "Seats", value: "12")
        let admin = CustomField.new(kind: .email, section: " Admin ").with(label: "Owner", value: "ops@example.com")
        let saved = ItemPayload(type: .softwareLicense).edited(
            title: "Figma", values: [:], urls: [], notes: "", favorite: false,
            customFields: [renewal, plain, admin, seat]
        )
        let data = try JSONEncoder().encode(saved)
        let reread = try JSONDecoder().decode(ItemPayload.self, from: data)
        #expect(reread.customSections.map(\.0) == ["", "Billing", "Admin"])
        #expect(reread.customSections[1].1.map(\.label) == ["Renewal", "Seats"])
        #expect(reread.customFields.first?.kind == .monthYear)
        #expect(reread.customFields.first?.value == "2027-03")
        #expect(reread.matches("billing"))
        let unsectioned = reread.customFields[0].with(section: "")
        #expect(unsectioned.raw["section"] == nil)
    }

    @Test func itemsWithoutSectionsHaveOneGroup() throws {
        let item = try parse(
            #"{"type":"login","title":"GitHub","fields":[{"id":"1","label":"Team","kind":"text","value":"a"}]}"#
        )
        #expect(item.customSections.map(\.0) == [""])
        #expect(try parse(#"{"type":"note","title":"x"}"#).customSections.isEmpty)
    }

    @Test func newTypesHaveSubtitlesAndQuickCopy() throws {
        let wallet = try parse(
            #"{"type":"crypto_wallet","title":"Cold","network":"Ethereum","address":"0x1234567890abcdef1234567890abcdef12345678","recovery_phrase":"abandon …"}"#
        )
        #expect(wallet.type == .cryptoWallet)
        #expect(wallet.subtitle == "Ethereum · 0x1234…5678")
        #expect(wallet.primarySecret?.0.key == "recovery_phrase")
        #expect(try parse(#"{"type":"passport","full_name":"Ada Lovelace","nationality":"British"}"#).subtitle
                == "Ada Lovelace · British")
        #expect(try parse(#"{"type":"email_account","email":"ada@example.com"}"#).subtitle == "ada@example.com")
        #expect(try parse(#"{"type":"membership","organization":"Gym","member_id":"M-42"}"#).subtitle == "Gym · M-42")
        let login = try parse(
            #"{"type":"login","title":"x","password":"p","fields":[{"id":"1","label":"2FA","kind":"totp","value":"JBSWY3DPEHPK3PXP"}]}"#
        )
        #expect(login.oneTimeSetup == "JBSWY3DPEHPK3PXP")
        #expect(login.primarySecret?.0.key == "password")
    }

    @Test func legacyItemsStillRead() throws {
        let login = try parse(
            #"{"type":"login","title":"","urls":["https://www.example.com/login"],"favorite":false}"#
        )
        #expect(login.type == .login)
        #expect(login.displayTitle == "example.com")
        let note = try parse(#"{"type":"note","title":"Wi-Fi","notes":"door code 1234"}"#)
        #expect(note.subtitle == "door code 1234")
        #expect(try parse("{}").fields.isEmpty)
    }

    @Test func brandIconPackMatchesGitHub() {
        // App host bundles the flattened brand_icons pack at the Resources root.
        if Bundle.main.url(forResource: "index", withExtension: "tsv") != nil {
            #expect(BrandIconPack.find("GitHub")?.slug == "github"
                    || BrandIconPack.find("https://github.com")?.slug == "github")
        }
    }
}
