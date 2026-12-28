import Foundation
import Testing
@testable import PassCore

/// spec/env-vectors.json (a copy of FE/spec/env-vectors.json): .env parsing and writing, secret references, and resolving them.
struct EnvironmentVectorTests {
    private static let vectors: [String: Any] = {
        let url = URL(fileURLWithPath: hostPath(#filePath))
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "spec/env-vectors.json")
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    private func pairs(_ value: Any?) -> [(key: String, value: String)] {
        (value as! [[String]]).map { ($0[0], $0[1]) }
    }

    @Test func parsesDotEnv() {
        for case let vector as [String: Any] in Self.vectors["dotenv_parse"] as! [Any] {
            let parsed = DotEnv.parse(vector["input"] as! String)
            let name = vector["name"] as! String
            #expect(parsed.variables.map { [$0.key, $0.value] } == pairs(vector["variables"]).map { [$0.key, $0.value] }, "\(name)")
            #expect(parsed.invalidLines == vector["invalid_lines"] as! [Int], "\(name)")
        }
    }

    @Test func writesDotEnvThatReadsBack() {
        for case let vector as [String: Any] in Self.vectors["dotenv_write"] as! [Any] {
            let variables = pairs(vector["variables"])
            let text = DotEnv.write(variables)
            #expect(text == vector["output"] as! String)
            let back = DotEnv.parse(text)
            #expect(back.invalidLines.isEmpty)
            #expect(back.variables.map { [$0.key, $0.value] } == variables.map { [$0.key, $0.value] })
        }
    }

    @Test func guessesWhichValuesAreSecret() {
        for case let row as [Any] in Self.vectors["looks_secret"] as! [Any] {
            #expect(DotEnv.looksSecret(key: row[0] as! String, value: row[1] as! String) == row[2] as! Bool, "\(row[0])")
        }
    }

    @Test func parsesReferences() throws {
        for case let vector as [String: Any] in Self.vectors["references"] as! [Any] {
            let text = vector["ref"] as! String
            if let expected = vector["error"] as? String {
                let error: SecretReference.ParseError = switch expected {
                case "wrong_shape": .wrongShape
                case "not_a_reference": .notAReference
                default: .badEncoding
                }
                #expect(throws: error, "\(text)") { try SecretReference(parsing: text) }
            } else {
                let ref = try? SecretReference(parsing: text)
                #expect(ref == SecretReference(vault: vector["vault"] as! String, item: vector["item"] as! String,
                                               field: vector["field"] as! String), "\(text)")
            }
        }
        for case let row as [Any] in Self.vectors["reference_writing"] as! [Any] {
            let parts = row[0] as! [String]
            let ref = SecretReference(vault: parts[0], item: parts[1], field: parts[2])
            #expect(ref.description == row[1] as! String)
            #expect(try SecretReference(parsing: ref.description) == ref)
        }
    }

    @Test func resolvesReferences() throws {
        let resolve = Self.vectors["resolve"] as! [String: Any]
        let vaults = (resolve["vaults"] as! [[String: String]]).map { SecretReference.Vault(id: $0["id"]!, name: $0["name"]!) }
        let items = try (resolve["items"] as! [[String: Any]]).map { raw in
            let data = try JSONSerialization.data(withJSONObject: raw["payload"]!)
            return SecretReference.Entry(id: raw["id"] as! String, vaultID: raw["vault"] as! String,
                                         payload: try JSONDecoder().decode(ItemPayload.self, from: data))
        }
        for case let vector as [String: Any] in resolve["cases"] as! [Any] {
            let text = vector["ref"] as! String
            let ref = try SecretReference(parsing: text)
            do {
                let found = try ref.resolve(vaults: vaults, items: items)
                #expect(vector["error"] == nil, "\(text) should fail")
                #expect(found.value == vector["value"] as? String, "\(text)")
                #expect(found.fieldName == vector["field"] as? String, "\(text)")
                #expect(found.secret == vector["secret"] as? Bool, "\(text)")
            } catch {
                #expect(error.code == vector["error"] as? String, "\(text): \(error)")
                if case .ambiguous(_, _, let ids) = error { #expect(ids == vector["ids"] as? [String], "\(text)") }
            }
        }
    }

    @Test func environmentVariablesRoundTrip() throws {
        var payload = ItemPayload(type: .environment)
        payload.variables = [EnvVariable(key: "PORT", value: "3000"), EnvVariable(key: "API_TOKEN", value: "t"),
                             EnvVariable(key: "PORT", value: "dup")]
        #expect(payload.variables.map(\.key) == ["PORT", "API_TOKEN"])
        #expect(payload.variables.map(\.secret) == [false, true])
        payload.setVariables([EnvVariable(key: "API_TOKEN", value: "t2", secret: true), EnvVariable(key: "NEW", value: "")])
        #expect(payload.variables.map { "\($0.key)=\($0.value)" } == ["PORT=3000", "API_TOKEN=t2", "NEW="])
        // Unknown properties on a variable survive edits
        let json = #"{"type":"environment","title":"x","favorite":false,"variables":[{"key":"A","value":"1","note":"from v2"}]}"#
        var newer = try JSONDecoder().decode(ItemPayload.self, from: Data(json.utf8))
        #expect(newer.variables.first?.secret == true)
        newer.setVariables([EnvVariable(key: "A", value: "2", secret: false)])
        let out = String(decoding: try JSONEncoder().encode(newer), as: UTF8.self)
        #expect(out.contains(#""note":"from v2""#))
        #expect(newer.subtitle == "1 variable")
    }
}
