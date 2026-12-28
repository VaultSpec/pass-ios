import Foundation
import Testing
@testable import PassCore

/// Links to one item and password health, against the vectors every app shares (spec/, protocol §9 and §10).
struct ItemLinkTests {
    private static func vectors(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: hostPath(#filePath)).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "spec/\(name)"))
    }

    @Test func matchesTheReference() throws {
        struct V: Decodable {
            let link_id, secret, account_key, url, access, access_hash: String
            let payload: ItemPayload, data: VSP.Envelope, owner: ItemLinkCrypto.Owner, owner_box: VSP.Envelope
        }
        let v = try JSONDecoder().decode(V.self, from: Self.vectors("item-link-vectors.json"))
        let secret = try #require(Data(base64URL: v.secret)), account = try #require(Data(base64URL: v.account_key))
        #expect(ItemLinkCrypto.access(secret).base64URL == v.access && ItemLinkCrypto.accessHash(secret).base64URL == v.access_hash)
        #expect(ItemLinkCrypto.url(v.link_id, v.secret) == v.url)
        #expect(try VSP.decryptJSON(ItemPayload.self, ItemLinkCrypto.key(secret), v.data, aad: ItemLinkCrypto.aad(v.link_id)) == v.payload)
        #expect(try VSP.decryptJSON(ItemLinkCrypto.Owner.self, ItemLinkCrypto.ownerKey(account), v.owner_box, aad: ItemLinkCrypto.ownerAAD(v.link_id)) == v.owner)
        #expect(throws: (any Error).self) { try VSP.open(ItemLinkCrypto.key(secret), v.data, aad: ItemLinkCrypto.aad("other")) }
    }

    @Test func leavesOutPasskeysFilesAndCodes() throws {
        let json = #"""
        {"type":"login","title":"X","password":"p","favorite":true,"totp":"otpauth://totp/x?secret=JBSWY3DPEHPK3PXP","passkeys":[{"rp_id":"x"}],"attachments":[{"id":"a"}],
         "fields":[{"id":"1","label":"Backup","kind":"totp","value":"JBSWY3DPEHPK3PXP"},{"id":"2","label":"Hint","kind":"text","value":"h"}]}
        """#
        let p = try JSONDecoder().decode(ItemPayload.self, from: Data(json.utf8))
        let plain = p.sharedCopy(codes: false), full = p.sharedCopy(codes: true)
        #expect(Set(plain.fields.keys) == ["type", "title", "password", "fields"] && plain.fields["fields"]?.array?.count == 1)
        #expect(full.totp == p.totp && full.fields["fields"]?.array?.count == 2 && full.fields["passkeys"] == nil && full.fields["attachments"] == nil)
        #expect(p.asksAboutCodes)
        var code = ItemPayload(type: .oneTimeCode)
        code.totp = "JBSWY3DPEHPK3PXP"
        #expect(!code.asksAboutCodes && code.sharedCopy(codes: false).totp == code.totp)
    }

    @Test func periodsAndAddresses() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 10)))
        let day = 86_400.0
        #expect(LinkPeriod.once.end(now, now: now) == now.addingTimeInterval(30 * day) && LinkPeriod.twoWeeks.end(now, now: now) == now.addingTimeInterval(14 * day))
        let last = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 23, minute: 59, second: 59)))
        #expect(LinkPeriod.custom.end(last.addingTimeInterval(-3600), now: now, calendar: calendar) == last)
        #expect(LinkPeriod.custom.end(now.addingTimeInterval(400 * day), now: now, calendar: calendar) == now.addingTimeInterval(90 * day))
        #expect([7 * day, 5400, 60, 0].map { LinkPeriod.left(until: now.addingTimeInterval($0), now: now, calendar: calendar) }
                == ["in 7 days", "in 1 hour", "in less than an hour", "ended"])
        #expect(LinkPeriod.emails("A@x.com, b@y.com\na@x.com") == ["a@x.com", "b@y.com"] && LinkPeriod.emails("sam") == nil && LinkPeriod.emails(" ") == [])
    }

    @Test func scoresPasswordsLikeTheOtherApps() throws {
        struct V: Decodable { let password: String; let length: Int; let strength: String }
        for v in try JSONDecoder().decode([V].self, from: Self.vectors("strength-vectors.json")) {
            #expect(Strength.guessLength(v.password) == v.length && Strength(v.password).label.lowercased() == v.strength, "\(v.password)")
        }
    }

    @Test func findsWhatToChangeWorstFirst() {
        func login(_ id: String, _ password: String) -> Item {
            var p = ItemPayload(type: .login)
            p.password = password
            return Item(id: id, vaultID: "v", version: 1, payload: p)
        }
        let health = VaultHealth([login("weak", "hunter2"), login("a", "kX9$mQ2vLpzz!"), login("b", "kX9$mQ2vLpzz!"), login("ok", "vN8!rQe4#Lw2Yp6T"), login("seen", "Tr0ub4dor&3xy")])
        let problems = health.problems(breached: ["seen": 12, "gone": 3])
        #expect(problems.map(\.id) == ["seen", "a", "b", "weak"] && problems[1].reusedWith == ["b"])
        #expect(health.checked == 5 && health.score(problems) == 20 && VaultHealth([]).score([]) == nil)
    }
}
