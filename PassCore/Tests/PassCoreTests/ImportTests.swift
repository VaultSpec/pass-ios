#if os(macOS) // the vsp CLI, the importer's zip files and browser links are Mac-only
import Foundation
import Testing
@testable import PassCore

/// The importers, with the same cases as FE/web/src/import/sources.test.ts, and the exports read back.
nonisolated struct ImportTests {
    private func format(_ source: String, _ id: String? = nil) throws -> ImportFormat {
        let s = try #require(ImportSources.source(source))
        return try #require(id.map { id in s.formats.first { $0.id == id } } ?? s.formats.first)
    }

    private func text(_ name: String, _ text: String) -> ImportFile { ImportFile(name: name, data: Data(text.utf8)) }

    private func json(_ name: String, _ value: Any) throws -> ImportFile {
        ImportFile(name: name, data: try JSONSerialization.data(withJSONObject: value))
    }

    /// A real (deflated) ZIP made with /usr/bin/zip.
    private func zip(_ name: String, _ files: [String: String]) throws -> ImportFile {
        let folder = FileManager.default.temporaryDirectory.appending(path: "import-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for (path, content) in files {
            let url = folder.appending(path: "in/\(path)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        let out = folder.appending(path: "out.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-r", "-9", out.path] + files.keys.sorted()
        process.currentDirectoryURL = folder.appending(path: "in")
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return ImportFile(name: name, data: try Data(contentsOf: out))
    }

    private func all(_ r: ImportResult) -> [ItemPayload] { r.groups.flatMap(\.items) }
    private func groups(_ r: ImportResult) -> [String: Int] {
        Dictionary(r.groups.map { ($0.name, $0.items.count) }, uniquingKeysWith: +)
    }
    private func field(_ p: ItemPayload, _ label: String) -> String? { p.customFields.first { $0.label == label }?.value }

    @Test func csvHandlesQuotesCommasAndNewlines() {
        #expect(ImportKit.parseCSV("a,b\n\"x, y\",\"line1\nline2 \"\"q\"\"\"\r\n") == [["a", "b"], ["x, y", "line1\nline2 \"q\""]])
    }

    @Test func chrome() throws {
        let r = try format("chrome").parse(text("c.csv", "name,url,username,password,note\nGitHub,https://github.com/login,alex,pw1,hello\n"))
        #expect(all(r).map(\.fields) == [[
            "type": "login", "title": "GitHub", "favorite": false, "notes": "hello", "username": "alex", "password": "pw1",
            "urls": .array(["https://github.com/login"]),
        ]])
    }

    @Test func rejectsTheWrongFile() throws {
        #expect { try format("chrome").parse(text("c.csv", "foo,bar\n1,2\n")) } throws: {
            ($0 as? ImportKit.Failure)?.message.contains("doesn’t look like") == true
        }
    }

    @Test func firefox() throws {
        let r = try format("firefox").parse(text("f.csv", "\"url\",\"username\",\"password\",\"httpRealm\",\"formActionOrigin\",\"guid\",\"timeCreated\",\"timeLastUsed\",\"timePasswordChanged\"\n\"https://www.example.com\",\"bob\",\"s3cret\",,\"https://www.example.com\",\"{x}\",\"1\",\"2\",\"3\"\n"))
        let p = try #require(all(r).first)
        #expect(p.type == .login && p.title == "example.com" && p.username == "bob" && p.password == "s3cret")
    }

    @Test func applePasswords() throws {
        let r = try format("apple").parse(text("a.csv", "Title,URL,Username,Password,Notes,OTPAuth\nBank,https://bank.com,me,pw,,otpauth://totp/x?secret=JBSWY3DPEHPK3PXP\n"))
        #expect(all(r).first?.totp == "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP")
    }

    @Test func bitwardenJSONWithFoldersBecomesSeveralGroups() throws {
        let data: [String: Any] = [
            "encrypted": false,
            "folders": [["id": "f1", "name": "Work"], ["id": "f2", "name": "Home"]],
            "items": [
                ["type": 1, "name": "Jira", "folderId": "f1", "favorite": true, "login": ["username": "a", "password": "b", "uris": [["uri": "https://jira.com"]]], "fields": [["name": "PIN", "value": "1234", "type": 1]]],
                ["type": 2, "name": "Wi-Fi", "folderId": "f2", "notes": "pass: x"],
                ["type": 3, "name": "Visa", "card": ["cardholderName": "A B", "number": "4111111111111111", "expMonth": "8", "expYear": "2029", "code": "123", "brand": "Visa"]],
                ["type": 4, "name": "Me", "identity": ["firstName": "Alex", "lastName": "Doe", "email": "a@x.com", "address1": "1 Main", "city": "Pune"]],
                ["type": 5, "name": "Server key", "sshKey": ["privateKey": "-----BEGIN OPENSSH PRIVATE KEY-----", "publicKey": "ssh-ed25519 AAAA"]],
            ],
        ]
        let r = try format("bitwarden", "json").parse(try json("b.json", data))
        #expect(groups(r) == ["Work": 1, "Home": 1, "": 3])
        let items = all(r)
        #expect(items[0].type == .login && items[0].favorite && items[0].urls == ["https://jira.com"])
        let pin = try #require(items[0].customFields.first)
        #expect(pin.label == "PIN" && pin.kind == .concealed && pin.value == "1234")
        let card = try #require(items.first { $0.type == .card })
        #expect(card.text("expiry") == "08/29" && card.text("cvv") == "123" && field(card, "Brand") == "Visa")
        let me = try #require(items.first { $0.type == .identity })
        #expect(me.text("full_name") == "Alex Doe" && me.text("address") == "1 Main\nPune")
        #expect(items.first { $0.type == .sshKey }?.text("public_key") == "ssh-ed25519 AAAA")
    }

    @Test func bitwardenPasskeysComeAlongOnTheirLogins() throws {
        let pk: [String: Any] = ["credentialId": "00112233-4455-6677-8899-aabbccddeeff", "keyType": "public-key", "keyAlgorithm": "ECDSA", "keyCurve": "P-256",
                                 "keyValue": "MIGHAgEAMBMG", "rpId": "github.com", "rpName": "GitHub", "userHandle": "dXNlcg", "userName": "alex", "creationDate": "2025-04-01T10:00:00Z"]
        var p384 = pk; p384["keyCurve"] = "P-384"
        var other = pk; other["credentialId"] = "b64.AAEC+/8="; other["rpId"] = "x.com"
        let data: [String: Any] = ["encrypted": false, "items": [
            ["type": 1, "name": "GitHub", "login": ["uris": [["uri": "https://github.com"]], "fido2Credentials": [pk, p384]]],
            ["type": 1, "name": "Other", "login": ["fido2Credentials": [other]]],
        ]]
        let items = all(try format("bitwarden", "json").parse(try json("b.json", data)))
        let gh = items[0].passkeys
        #expect(items[0].type == .login && gh.count == 1)
        #expect(gh.first?.raw.filter { $0.key != "id" } == [
            "credential_id": "ABEiM0RVZneImaq7zN3u_w", "rp_id": "github.com", "rp_name": "GitHub", "user_handle": "dXNlcg",
            "user_name": "alex", "key": "MIGHAgEAMBMG", "created": "2025-04-01T10:00:00.000Z",
        ])
        #expect(items[1].type == .login && items[1].passkeys.first?.credentialID == "AAEC-_8" && items[1].passkeys.first?.rpID == "x.com")
    }

    @Test func bitwardenEncryptedExportIsRefused() throws {
        #expect { try format("bitwarden", "json").parse(text("b.json", #"{"encrypted":true,"items":[]}"#)) } throws: {
            ($0 as? ImportKit.Failure)?.message.contains("password-protected") == true
        }
    }

    @Test func bitwardenCSV() throws {
        let r = try format("bitwarden", "csv").parse(text("b.csv", "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\nSocial,1,login,X,,\"Recovery: abc\",0,https://x.com,me,pw,\n,,note,Secret,body,,,,,,\n"))
        #expect(groups(r) == ["Social": 1, "": 1])
        #expect(all(r)[0].favorite && field(all(r)[0], "Recovery") == "abc")
    }

    @Test func lastPassIncludingAStructuredCardNote() throws {
        let csv = "url,username,password,totp,extra,name,grouping,fav\n"
            + "https://a.com,u,p,,,A,Work\\Dev,1\n"
            + "http://sn,,,,\"NoteType:Credit Card\nLanguage:en-US\nName on Card:Alex\nType:Visa\nNumber:4111\nSecurity Code:999\nStart Date:,\nExpiration Date:August,2029\nNotes:my card\nline 2\",Card,Finance,0\n"
        let r = try format("lastpass").parse(text("l.csv", csv))
        #expect(groups(r) == ["Work / Dev": 1, "Finance": 1])
        let card = all(r)[1]
        #expect(card.type == .card && card.text("cardholder") == "Alex" && card.text("number") == "4111" && card.text("cvv") == "999")
        #expect(card.text("expiry") == "08/29" && card.notes == "my card\nline 2" && field(card, "Type") == "Visa")
    }

    @Test func onePasswordKeepsVaultsAndMapsCategories() throws {
        let data: [String: Any] = ["accounts": [[
            "attrs": ["accountName": "Me"],
            "vaults": [
                ["attrs": ["name": "Private"], "items": [
                    ["categoryUuid": "001", "favIndex": 1, "state": "active", "overview": ["title": "GitHub", "urls": [["url": "https://github.com"]]],
                     "details": ["loginFields": [["designation": "username", "value": "alex"], ["designation": "password", "value": "pw"]], "notesPlain": "n",
                                 "sections": [["title": "", "fields": [["title": "one-time password", "id": "TOTP_1", "value": ["totp": "otpauth://totp/a?secret=AAAA"]]]]]]],
                    ["categoryUuid": "002", "state": "active", "overview": ["title": "Visa"], "details": ["sections": [["title": "", "fields": [
                        ["id": "cardholder", "title": "cardholder name", "value": ["string": "Alex"]],
                        ["id": "ccnum", "title": "number", "value": ["creditCardNumber": "4111"]],
                        ["id": "expiry", "title": "expiry date", "value": ["monthYear": 202908]],
                        ["id": "bank", "title": "issuing bank", "value": ["string": "HDFC"]],
                    ]]]]],
                ]],
                ["attrs": ["name": "Work"], "items": [
                    ["categoryUuid": "003", "state": "active", "overview": ["title": "Notes"], "details": ["notesPlain": "hi"]],
                    ["categoryUuid": "001", "state": "trashed", "overview": ["title": "Old"], "details": [:]],
                ]],
            ],
        ]]]
        let export = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        let r = try format("1password", "1pux").parse(try zip("x.1pux", ["export.data": export, "export.attributes": "{}"]))
        #expect(groups(r) == ["Private": 2, "Work": 1])
        let login = all(r)[0], card = all(r)[1]
        #expect(login.type == .login && login.username == "alex" && login.password == "pw" && login.totp == "otpauth://totp/a?secret=AAAA")
        #expect(login.favorite && login.urls == ["https://github.com"])
        #expect(card.type == .card && card.text("cardholder") == "Alex" && card.text("number") == "4111" && card.text("expiry") == "08/29")
        #expect(card.customFields.first?.label == "issuing bank" && card.customFields.first?.value == "HDFC")
    }

    @Test func protonPassZip() throws {
        let data: [String: Any] = ["encrypted": false, "vaults": [
            "a": ["name": "Personal", "items": [
                ["state": 1, "pinned": true, "data": ["type": "login", "metadata": ["name": "Mail", "note": ""], "content": ["itemEmail": "a@p.me", "itemUsername": "", "password": "x", "urls": ["https://proton.me"], "totpUri": ""], "extraFields": []]],
                ["state": 2, "data": ["type": "note", "metadata": ["name": "trashed"], "content": [:]]],
            ]],
            "b": ["name": "Work", "items": [
                ["state": 1, "data": ["type": "creditCard", "metadata": ["name": "Amex"], "content": ["cardholderName": "A", "number": "37", "verificationNumber": "1", "expirationDate": "2030-01", "pin": ""]]],
            ]],
        ]]
        let export = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        let r = try format("proton", "zip").parse(try zip("p.zip", ["Proton Pass/data.json": export]))
        #expect(groups(r) == ["Personal": 1, "Work": 1])
        #expect(all(r)[0].username == "a@p.me" && all(r)[0].favorite)
        #expect(all(r)[1].type == .card && all(r)[1].text("expiry") == "01/30")
    }

    @Test func dashlaneZip() throws {
        let r = try format("dashlane").parse(try zip("d.zip", [
            "credentials.csv": "username,username2,username3,title,password,note,url,category,otpSecret\nme,,,Site,pw,,https://s.com,,\n",
            "securenotes.csv": "title,note\nN,body\n",
            "payments.csv": "type,account_name,account_holder,cc_number,code,expiration_month,expiration_year,routing_number,account_number,country,issuing_bank,note\npayment_card,Visa,Alex,4111,123,8,2029,,,,,\n",
        ]))
        #expect(all(r).map(\.type) == [.login, .note, .card])
    }

    @Test func nordPass() throws {
        let r = try format("nordpass").parse(text("n.csv", "name,url,additional_urls,username,password,note,cardholdername,cardnumber,cvc,pin,expirydate,zipcode,folder,full_name,phone_number,email,address1,address2,city,country,state,type,custom_fields\nWork,,,,,,,,,,,,,,,,,,,,,folder,\nSlack,https://slack.com,,me,pw,,,,,,,,Work,,,,,,,,,password,\nCard,,,,,,Alex,4111,123,,08/29,,,,,,,,,,,credit_card,\n"))
        #expect(groups(r) == ["Work": 1, "": 1])
        #expect(all(r)[1].type == .card && all(r)[1].text("expiry") == "08/29")
    }

    @Test func keePassXCCSVSkipsTheRecycleBin() throws {
        let r = try format("keepass", "csv").parse(text("k.csv", "\"Group\",\"Title\",\"Username\",\"Password\",\"URL\",\"Notes\",\"TOTP\",\"Icon\",\"Last Modified\",\"Created\"\n\"Root/Email\",\"Gmail\",\"me\",\"pw\",\"https://gmail.com\",\"\",\"\",\"0\",\"\",\"\"\n\"Root/Recycle Bin\",\"Gone\",\"x\",\"y\",\"\",\"\",\"\",\"0\",\"\",\"\"\n\"Root\",\"Top\",\"a\",\"b\",\"\",\"\",\"\",\"0\",\"\",\"\"\n"))
        #expect(groups(r) == ["Email": 1, "": 1])
    }

    @Test func keePassXMLWalksGroupsAndSkipsTheRecycleBin() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <KeePassFile><Meta><RecycleBinUUID>BIN</RecycleBinUUID></Meta><Root><Group><UUID>ROOT</UUID><Name>Root</Name>
          <Entry><String><Key>Title</Key><Value>Top</Value></String><String><Key>UserName</Key><Value>a</Value></String>
            <String><Key>Password</Key><Value>b &amp; c</Value></String><String><Key>Recovery</Key><Value>xyz</Value></String></Entry>
          <Group><UUID>G1</UUID><Name>Email</Name><Entry><String><Key>Title</Key><Value>Gmail</Value></String>
            <String><Key>UserName</Key><Value>me</Value></String><String><Key>URL</Key><Value>https://gmail.com</Value></String></Entry></Group>
          <Group><UUID>BIN</UUID><Name>Recycle Bin</Name><Entry><String><Key>Title</Key><Value>Gone</Value></String>
            <String><Key>Password</Key><Value>x</Value></String></Entry></Group>
        </Group></Root></KeePassFile>
        """
        let r = try format("keepass", "xml").parse(text("k.xml", xml))
        #expect(groups(r) == ["": 1, "Email": 1])
        #expect(all(r)[0].password == "b & c" && field(all(r)[0], "Recovery") == "xyz")
        #expect(all(r)[1].urls == ["https://gmail.com"])
    }

    @Test func keeperCSVWithoutAHeaderKeepsCustomFields() throws {
        let r = try format("keeper", "csv").parse(text("k.csv", "Work,AWS,me,pw,https://aws.amazon.com,notes,,Account ID,1234,TFC:Keeper,otpauth://totp/x?secret=AAAA\n"))
        #expect(all(r)[0].totp == "otpauth://totp/x?secret=AAAA" && field(all(r)[0], "Account ID") == "1234")
    }

    @Test func enpassJSON() throws {
        let data: [String: Any] = ["folders": [["uuid": "f", "title": "Bank"]], "items": [
            ["title": "HDFC", "category": "login", "folders": ["f"], "favorite": 1, "fields": [
                ["label": "Username", "type": "username", "value": "me"], ["label": "Password", "type": "password", "value": "pw", "sensitive": 1],
                ["label": "Website", "type": "url", "value": "https://hdfc.com"], ["label": "Customer ID", "type": "text", "value": "42"],
            ]],
        ]]
        let r = try format("enpass").parse(try json("e.json", data))
        #expect(groups(r) == ["Bank": 1])
        let p = all(r)[0]
        #expect(p.username == "me" && p.password == "pw" && p.favorite && p.customFields.map(\.label) == ["Customer ID"])
    }

    @Test func genericCSVMapsColumnsByNameAndKeepsTheRest() throws {
        let r = try format("other").parse(text("g.csv", "Account,Login,Pass,Website,Folder,Security question\nBank,me,pw,bank.com,Money,Pet name\n"))
        #expect(groups(r) == ["Money": 1])
        let p = all(r)[0]
        #expect(p.title == "Bank" && p.username == "me" && p.password == "pw" && p.urls == ["bank.com"])
        #expect(field(p, "Security Question") == "Pet name")
    }

    @Test func vaultSpecRoundTripDropsFileReferences() throws {
        let data: [String: Any] = ["format": "vaultspec-pass-export", "version": 1, "exported_at": "", "vaults": [
            ["name": "A", "items": [["type": "note", "title": "x", "attachments": [["id": "1", "name": "f.pdf", "mime": "application/pdf", "size": 3]]]]],
            ["name": "B", "items": [["type": "login", "title": "y", "username": "u"]]],
        ]]
        let r = try format("vaultspec").parse(try json("v.json", data))
        #expect(groups(r) == ["A": 1, "B": 1])
        #expect(all(r)[0].fields["attachments"] == nil)
        #expect(r.notes.first?.contains("1 attached file") == true)
    }

    @Test func zipsWithStoredFilesRead() throws {
        // zip -0 stores instead of deflating
        let folder = FileManager.default.temporaryDirectory.appending(path: "import-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: folder.appending(path: "a.txt"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-0", "out.zip", "a.txt"]
        process.currentDirectoryURL = folder
        try process.run()
        process.waitUntilExit()
        let files = try ImportKit.readZip(try Data(contentsOf: folder.appending(path: "out.zip")))
        #expect(files["a.txt"] == Data("hello".utf8))
        #expect(throws: ImportKit.Failure.self) { try ImportKit.readZip(Data("not a zip".utf8)) }
    }

    @Test func dropsAreMatchedToTheirApp() throws {
        func detect(_ f: ImportFile) -> String? { ImportSources.detect(f).map { "\($0.source.id)/\($0.format.id)" } }
        #expect(detect(text("Passwords.csv", "Title,URL,Username,Password,Notes,OTPAuth\n")) == "apple/csv")
        #expect(detect(text("Chrome Passwords.csv", "name,url,username,password,note\n")) == "chrome/csv")
        #expect(detect(text("bw.csv", "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n")) == "bitwarden/csv")
        #expect(detect(text("x.csv", "Account,Login,Pass\n")) == "other/csv")
        #expect(detect(text("b.json", #"{"encrypted":false,"items":[]}"#)) == "bitwarden/json")
        #expect(detect(text("v.json", #"{"format":"vaultspec-pass-export","vaults":[]}"#)) == "vaultspec/json")
        #expect(detect(text("export.1pux", "")) == "1password/1pux")
        #expect(detect(try zip("p.zip", ["Proton Pass/data.json": "{}"])) == "proton/zip")
        #expect(detect(text("notes.txt", "hi")) == nil)
    }

    // MARK: Export

    private let vaults = [VaultInfo(id: "v1", name: "Personal", role: "owner", key: Data(count: 32), icon: "house"),
                          VaultInfo(id: "v2", name: "Work", role: "owner", key: Data(count: 32))]

    private func items() -> [Item] {
        var login = ItemPayload(type: .login)
        login = login.edited(title: "GitHub", values: ["username": "alex", "password": "p,w\"1", "totp": ""], urls: ["https://github.com"],
                             notes: "line 1\nline 2", favorite: true, customFields: [CustomField.new(kind: .text).with(label: "PIN", value: "1234")])
        var card = ItemPayload(type: .card)
        card = card.edited(title: "Visa", values: ["number": "4111", "expiry": "08/29"], urls: [], notes: "", favorite: false, customFields: [])
        return [Item(id: "i1", vaultID: "v1", version: 1, payload: login), Item(id: "i2", vaultID: "v2", version: 1, payload: card),
                Item(id: "i3", vaultID: "elsewhere", version: 1, payload: card)]
    }

    @Test func jsonExportImportsBack() throws {
        let original = items()
        let data = try VaultExport.json(vaults: vaults, items: original)
        let r = try format("vaultspec").parse(ImportFile(name: "x.json", data: data))
        #expect(groups(r) == ["Personal": 1, "Work": 1])
        #expect(all(r)[0] == original[0].payload)
        #expect(all(r)[1].text("number") == "4111")
        #expect(ImportSources.detect(ImportFile(name: "x.json", data: data))?.source.id == "vaultspec")
    }

    @Test func csvExportReadsBackAsGenericCSV() throws {
        let csv = VaultExport.csv(vaults: vaults, items: items())
        let rows = ImportKit.parseCSV(csv)
        #expect(rows.count == 3)
        #expect(rows[0] == ["folder", "type", "name", "url", "username", "password", "totp", "notes", "fields", "favorite"])
        #expect(rows[1] == ["Personal", "login", "GitHub", "https://github.com", "alex", "p,w\"1", "", "line 1\nline 2", "PIN: 1234", "1"])
        #expect(rows[2][8].contains("Card Number: 4111") && rows[2][8].contains("Expiry (MM/YY): 08/29"))
        let back = try format("other").parse(text("x.csv", csv))
        #expect(groups(back) == ["Personal": 1, "Work": 1])
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}
#endif
