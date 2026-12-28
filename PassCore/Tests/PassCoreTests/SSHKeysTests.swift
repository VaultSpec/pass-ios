import Foundation
import Testing
@testable import PassCore

/// Checks SSHKeys against spec/ssh-vectors.json (from the backend's reference, cross-checked with ssh-keygen).
struct SSHKeysTests {
    private static let spec = URL(fileURLWithPath: hostPath(#filePath))
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "spec")

    private func vectors() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.spec.appending(path: "ssh-vectors.json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Hex from Python's `f"{n:x}"`, which can have an odd number of digits.
    private func number(_ value: Any?) throws -> Data {
        let text = try #require(value as? String)
        return try #require(Data(hex: text.count % 2 == 1 ? "0" + text : text))
    }

    private func checkint(_ value: Any?) throws -> UInt32 {
        UInt32(try #require((value as? NSNumber)?.uint32Value))
    }

    @Test func writesEd25519LikeTheReference() throws {
        let v = try #require((try vectors()["generate"] as? [[String: Any]])?.first)
        let pair = SSHKeys.ed25519(seed: try number(v["seed"]), comment: try #require(v["comment"] as? String),
                                   checkint: try checkint(v["checkint"]))
        #expect(pair.privateKey == v["private_key"] as? String)
        #expect(pair.publicKey == v["public_key"] as? String)
        #expect(pair.fingerprint == v["fingerprint"] as? String)
        #expect(pair.keyType == "ssh-ed25519")
    }

    @Test func writesRSALikeTheReference() throws {
        let v = try #require((try vectors()["generate"] as? [[String: Any]])?[1])
        let pair = SSHKeys.rsa(n: try number(v["n"]), e: try number(v["e"]), d: try number(v["d"]), p: try number(v["p"]),
                               q: try number(v["q"]), iqmp: try number(v["iqmp"]), comment: try #require(v["comment"] as? String),
                               checkint: try checkint(v["checkint"]))
        #expect(pair.privateKey == v["private_key"] as? String)
        #expect(pair.publicKey == v["public_key"] as? String)
        #expect(pair.fingerprint == v["fingerprint"] as? String)
    }

    @Test func writesECDSALikeTheReference() throws {
        let all = try #require(try vectors()["generate"] as? [[String: Any]])
        let v = try #require(all.first { $0["key_type"] as? String == "ecdsa-sha2-nistp256" })
        let pair = try SSHKeys.ecdsaP256(scalar: try number(v["scalar"]), comment: try #require(v["comment"] as? String),
                                         checkint: try checkint(v["checkint"]))
        #expect(pair.privateKey == v["private_key"] as? String)
        #expect(pair.publicKey == v["public_key"] as? String)
        #expect(pair.fingerprint == v["fingerprint"] as? String)
        #expect(pair.keyType == "ecdsa-sha2-nistp256")
    }

    @Test func readsEveryFormat() throws {
        let cases = try #require(try vectors()["parse"] as? [[String: Any]])
        #expect(cases.count >= 9)
        for v in cases {
            let name = v["name"] as? String ?? ""
            let parsed = try SSHKeys.parse(try #require(v["private_key"] as? String))
            #expect(parsed.keyType == v["key_type"] as? String, "\(name)")
            #expect(parsed.bits == v["bits"] as? Int, "\(name)")
            #expect(parsed.encrypted == v["encrypted"] as? Bool, "\(name)")
            #expect(parsed.publicKey == v["public_key"] as? String, "\(name)")
            if let publicKey = v["public_key"] as? String {
                #expect(SSHKeys.matches(parsed, publicKey: publicKey) == true, "\(name)")
                #expect(SSHKeys.fingerprint(publicKey) == v["fingerprint"] as? String, "\(name)")
            }
        }
    }

    @Test func rejectsDamagedKeys() throws {
        for text in try #require(try vectors()["invalid"] as? [String]) {
            #expect(throws: SSHKeys.Failure.self, "\(text.prefix(40))") { try SSHKeys.parse(text) }
        }
    }

    @Test func spotsAPublicKeyFromAnotherKey() throws {
        let m = try #require(try vectors()["mismatch"] as? [String: String])
        let parsed = try SSHKeys.parse(try #require(m["private_key"]))
        #expect(SSHKeys.matches(parsed, publicKey: try #require(m["public_key"])) == false)
    }

    @Test func restoresLineBreaksOfFlattenedKeys() throws {
        let cases = try #require(try vectors()["normalize"] as? [[String: String]])
        #expect(cases.count == 3)
        for v in cases {
            let input = try #require(v["input"]), output = try #require(v["output"])
            #expect(SSHKeys.normalize(input) == output)
            #expect(SSHKeys.normalize(output) == output)
            #expect(try SSHKeys.parse(input) == SSHKeys.parse(output))
        }
    }

    @Test(arguments: SSHKeys.Algorithm.allCases)
    func generatedKeysReadBack(_ algorithm: SSHKeys.Algorithm) throws {
        let pair = try SSHKeys.generate(algorithm, comment: "test@vaultspec")
        let parsed = try SSHKeys.parse(pair.privateKey)
        #expect(!parsed.encrypted)
        #expect(parsed.publicKey == pair.publicKey)
        #expect(SSHKeys.matches(parsed, publicKey: pair.publicKey) == true)
        #expect(SSHKeys.describe(pair.publicKey) == algorithm.rawValue)
        #expect(SSHKeys.fingerprint("not a key") == nil)
    }
}
