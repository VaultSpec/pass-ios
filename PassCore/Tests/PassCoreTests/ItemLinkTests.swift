import Foundation
import Testing
@testable import PassCore

/// Links to one item and password health, against the vectors every app shares (spec/, protocol §9 and §10).
struct ItemLinkTests {
    private static func vectors(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: hostPath(#filePath)).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "spec/\(name)"))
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
