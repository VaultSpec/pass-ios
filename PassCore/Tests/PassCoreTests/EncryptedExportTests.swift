import Foundation
import Testing
@testable import PassCore

/// Password-protected exports against spec/export-vectors.json, made by the web app and checked against an
/// independent implementation, so files move between the web, the Mac and other devices.
struct EncryptedExportTests {
    private static let spec = URL(fileURLWithPath: hostPath(#filePath))
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "spec")

    private static let fast = VSP.KdfParams(m: 1024, t: 2, p: 1)

    private func vector() throws -> (password: String, nfd: String, plaintext: String, file: Data) {
        let data = try Data(contentsOf: Self.spec.appending(path: "export-vectors.json"))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let v = try #require((root["vectors"] as? [[String: Any]])?.first)
        return (try #require(v["password"] as? String), try #require(v["password_nfd"] as? String),
                try #require(v["plaintext"] as? String), try JSONSerialization.data(withJSONObject: try #require(v["file"])))
    }

    @Test func opensTheSpecVectorWithEitherUnicodeForm() throws {
        let v = try vector()
        #expect(EncryptedExport.isEncrypted(v.file))
        for password in [v.password, v.nfd] {
            let opened = try EncryptedExport.open(v.file, password: password)
            #expect(opened.contents == .json)
            #expect(String(decoding: opened.data, as: UTF8.self) == v.plaintext)
        }
    }

    @Test func refusesWrongPasswordsChangedLabelsAndOddSettings() throws {
        let v = try vector()
        #expect(throws: EncryptedExport.Failure.wrongPassword) { try EncryptedExport.open(v.file, password: "not the password") }
        var file = try #require(JSONSerialization.jsonObject(with: v.file) as? [String: Any])
        file["contents"] = "zip"
        #expect(throws: EncryptedExport.Failure.wrongPassword) {
            try EncryptedExport.open(JSONSerialization.data(withJSONObject: file), password: v.password)
        }
        file["contents"] = "json"
        file["kdf"] = ["alg": "argon2id", "m": 4_000_000, "t": 3, "p": 4]
        #expect(throws: EncryptedExport.Failure.unsupported) {
            try EncryptedExport.open(JSONSerialization.data(withJSONObject: file), password: v.password)
        }
        #expect(throws: EncryptedExport.Failure.notEncrypted) { try EncryptedExport.open(Data(v.plaintext.utf8), password: v.password) }
    }

    @Test func roundTripsAnExportThatImportsLikeAPlainOne() throws {
        let v = try vector()
        let a = try EncryptedExport.seal(Data(v.plaintext.utf8), contents: .json, password: "export password 1", kdf: Self.fast)
        let b = try EncryptedExport.seal(Data(v.plaintext.utf8), contents: .json, password: "export password 1", kdf: Self.fast)
        #expect(a != b)   // fresh salt and nonce
        #expect(!String(decoding: a, as: UTF8.self).contains("Example"))
        let opened = try EncryptedExport.open(a, password: "export password 1")
        let result = try ImportSources.vaultSpecJSON.parse(ImportFile(name: "vaultspec-export.json", data: opened.data))
        #expect(result.groups.first?.items.first?.title == "Example")
        // Detected as a VaultSpec export, and explained if read without its password
        #expect(ImportSources.detect(ImportFile(name: "x-encrypted.json", data: a))?.source.id == "vaultspec")
        #expect(throws: ImportKit.Failure.self) { try ImportSources.vaultSpecJSON.parse(ImportFile(name: "x.json", data: a)) }
    }
}
