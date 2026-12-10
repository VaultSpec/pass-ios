import Foundation

/// Readers for other password managers' export files (a port of FE/web/src/import/sources.ts, with the same
/// formats and rules). Each returns the items grouped by the vault or folder they came from; the import screen
/// decides whether those become separate vaults.
///
/// Anything a format has that VaultSpec has no built-in field for is kept as a custom field, so nothing is silently
/// dropped. File attachments are not part of these exports and aren't imported.
public nonisolated struct ImportFile: Sendable {
    public let name: String
    public let data: Data
    public init(name: String, data: Data) { self.name = name; self.data = data }
    public var text: String { String(decoding: data, as: UTF8.self) }
    var isZip: Bool { name.lowercased().hasSuffix(".zip") || name.lowercased().hasSuffix(".1pux") }
}

public nonisolated struct ImportFormat: Identifiable, Sendable {
    public let id: String
    public let label: String
    /// File name extensions without the dot.
    public let extensions: [String]
    public let steps: [String]
    let read: @Sendable (ImportFile) throws -> ImportResult

    public func parse(_ file: ImportFile) throws -> ImportResult { try read(file) }
}

public nonisolated struct ImportSource: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let monogram: String
    /// "#rrggbb"
    public let tint: String
    public let formats: [ImportFormat]
}

public nonisolated enum ImportSources {
    typealias K = ImportKit
    typealias Payload = ImportKit.Payload
    typealias Build = ImportKit.Build
    typealias Row = [String: String]

    // MARK: Browsers

    static func chromiumCSV(_ name: String) -> ImportFormat {
        ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                     steps: ["Open \(name) and go to Settings → Passwords (or Password Manager).", "Choose Export passwords and save the .csv file."]) { f in
            let text = f.text
            try K.requireColumns(text, ["url", "username", "password"], source: name)
            let c = K.Collector()
            for r in K.csvRecords(text) {
                c.add("", K.loginOrNote(Build(title: or(r["name"], r["url"]), notes: r["note"] ?? r["notes"], urls: [r["url"]]),
                                        username: r["username"], password: r["password"]))
            }
            return try c.result()
        }
    }

    static let firefoxCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                         steps: ["Open about:logins in Firefox.", "Click ••• → Export Passwords, then save the .csv file."]) { f in
        let text = f.text
        try K.requireColumns(text, ["url", "username", "password"], source: "Firefox")
        let c = K.Collector()
        for r in K.csvRecords(text) {
            let raw = r["url"] ?? ""
            let url = raw.hasPrefix("chrome://") ? "" : raw
            c.add("", K.loginOrNote(Build(title: or(K.hostTitle(url), r["httprealm"]), urls: [url]),
                                    username: r["username"], password: r["password"]))
        }
        return try c.result()
    }

    static let appleCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                       steps: ["On Mac, open the Passwords app (or Safari → Settings → Passwords).", "Choose File → Export All Passwords and save the .csv file."]) { f in
        let text = f.text
        try K.requireColumns(text, ["title", "url", "username", "password"], source: "Apple Passwords")
        let c = K.Collector()
        for r in K.csvRecords(text) {
            c.add("", K.loginOrNote(Build(title: r["title"], notes: r["notes"], urls: [r["url"]]),
                                    username: r["username"], password: r["password"], totp: r["otpauth"]))
        }
        return try c.result()
    }

    // MARK: 1Password

    static let opCategory: [String: ItemType] = [
        "001": .login, "002": .card, "003": .note, "004": .identity, "005": .password, "100": .softwareLicense,
        "101": .bankAccount, "102": .database, "103": .driverLicense, "105": .membership, "106": .passport,
        "109": .wifi, "110": .server, "111": .emailAccount, "112": .apiCredential, "114": .sshKey, "115": .cryptoWallet,
    ]

    /// 1Password section field ids → our built-in keys, per type.
    static let opFields: [ItemType: [String: String]] = [
        .card: ["cardholder": "cardholder", "ccnum": "number", "cvv": "cvv", "expiry": "expiry", "pin": "pin"],
        .identity: ["email": "email", "defphone": "phone", "cellphone": "phone", "company": "company", "address": "address", "birthdate": "birthday"],
        .bankAccount: ["bankName": "bank_name", "owner": "account_holder", "accountNo": "account_number", "routingNo": "routing_code", "swift": "swift", "telephonePin": "pin"],
        .database: ["database_type": "db_type", "hostname": "hostname", "port": "port", "database": "database", "username": "username", "password": "password"],
        .driverLicense: ["fullname": "full_name", "number": "license_number", "class": "license_class", "state": "authority", "expiry_date": "expires"],
        .membership: ["org_name": "organization", "member_name": "member_name", "membership_no": "member_id", "pin": "pin", "expiry_date": "expires"],
        .passport: ["fullname": "full_name", "number": "passport_number", "nationality": "nationality", "issue_date": "issued", "expiry_date": "expires"],
        .wifi: ["network_name": "ssid", "wireless_password": "password", "wireless_security": "security"],
        .server: ["url": "url", "username": "username", "password": "password"],
        .emailAccount: ["pop_username": "email", "pop_password": "password", "pop_server": "imap_server", "smtp_server": "smtp_server"],
        .apiCredential: ["username": "username", "credential": "credential", "type": "key_type", "hostname": "hostname", "expires": "expires"],
        .softwareLicense: ["reg_code": "license_key", "product_version": "version", "reg_name": "licensed_to", "reg_email": "registered_email", "expiry_date": "expires"],
        .cryptoWallet: ["recoveryPhrase": "recovery_phrase", "password": "password", "walletAddress": "address"],
    ]

    static func opValue(_ v: Any?, forCard: Bool = false) -> (value: String, kind: FieldKind)? {
        guard let v = v as? [String: Any], let (k, raw) = v.first, !(raw is NSNull), K.str(raw) != "" || raw is [String: Any] else { return nil }
        switch k {
        case "concealed", "creditCardNumber": return (K.str(raw), .concealed)
        case "totp": return (K.str(raw), .totp)
        case "url": return (K.str(raw), .url)
        case "phone": return (K.str(raw), .phone)
        case "email": return (raw is [String: Any] ? K.str(K.obj(raw)["email_address"]) : K.str(raw), .email)
        case "date":
            let date = Date(timeIntervalSince1970: (raw as? NSNumber)?.doubleValue ?? Double(K.str(raw)) ?? 0)
            return (date.formatted(.iso8601.year().month().day()), .date)
        case "monthYear":
            let s = Array(K.str(raw))
            guard s.count >= 6 else { return (String(s), .text) }
            return forCard ? ("\(String(s[4..<6]))/\(String(s[2..<4]))", .text) : ("\(String(s[0..<4]))-\(String(s[4..<6]))", .monthYear)
        case "address":
            let a = K.obj(raw)
            let city = [a["city"], a["state"], a["zip"]].map(K.str).filter { !$0.isEmpty }.joined(separator: " ")
            return ([K.str(a["street"]), city, K.str(a["country"])].filter { !$0.isEmpty }.joined(separator: "\n"), .multiline)
        case "sshKey": return (K.str(K.obj(raw)["privateKey"]), .concealedMultiline)
        case "reference", "file": return nil
        default: return raw is [String: Any] || raw is [Any] ? nil : (K.str(raw), .text)
        }
    }

    static func onePuxItem(_ it: [String: Any], _ c: K.Collector, group: String) {
        let overview = K.obj(it["overview"]), details = K.obj(it["details"])
        let category = K.str(it["categoryUuid"])
        let type = opCategory[category] ?? .note
        var values: [String: String?] = [:]
        var fields: [JSONValue?] = []
        let map = opFields[type] ?? [:]
        func has(_ key: String) -> Bool { !((values[key] ?? nil) ?? "").isEmpty }
        for lf in K.list(details["loginFields"]) {
            let designation = K.str(lf["designation"])
            if designation == "username", !has("username") { values["username"] = K.str(lf["value"]) }
            else if designation == "password", !has("password") { values["password"] = K.str(lf["value"]) }
        }
        if type == .password, K.flag(details["password"]) { values["password"] = K.str(details["password"]) }
        let sections = K.list(details["sections"])
        for section in sections {
            let title = K.str(section["title"])
            for sf in K.list(section["fields"]) {
                let id = K.str(sf["id"])
                guard let v = opValue(sf["value"], forCard: type == .card && id == "expiry") else { continue }
                if let ssh = K.obj(sf["value"])["sshKey"] as? [String: Any] {
                    values["private_key"] = v.value
                    let publicKey = K.str(K.obj(ssh["metadata"])["publicKey"])
                    if !publicKey.isEmpty { values["public_key"] = publicKey }
                    continue
                }
                if let key = map[id], !has(key) { values[key] = v.value; continue }
                if v.kind == .totp, type == .login, !has("totp") { values["totp"] = v.value; continue }
                if type == .identity, id == "firstname" || id == "lastname" { continue }
                fields.append(K.field(or(K.str(sf["title"]), id, "Field"), v.value, v.kind, section: title))
            }
        }
        if type == .identity {
            let all = sections.flatMap { K.list($0["fields"]) }
            func get(_ id: String) -> String { opValue(all.first { K.str($0["id"]) == id }?["value"])?.value ?? "" }
            values["full_name"] = [get("firstname"), get("initial"), get("lastname")].filter { !$0.isEmpty }.joined(separator: " ")
        }
        let urls = K.list(overview["urls"]).map { K.str($0["url"]) } + [K.str(overview["url"])]
        if category == "006" {
            c.notes.append("Documents were imported as notes; their files aren’t included in 1Password exports we can read.")
        }
        c.add(group, K.item(type, Build(title: K.str(overview["title"]), notes: K.str(details["notesPlain"]),
                                        favorite: ((it["favIndex"] as? NSNumber)?.doubleValue ?? 0) > 0,
                                        urls: type == .login ? urls : [], fields: fields, values: values)))
    }

    static let onePux = ImportFormat(id: "1pux", label: "1PUX (.1pux)", extensions: ["1pux", "zip"],
                                     steps: ["In the 1Password app, choose File → Export and pick your account.", "Choose the 1PUX format, enter your password, and save the file."]) { f in
        guard let text = K.zipText(try K.readZip(f.data), { $0.hasSuffix("export.data") }) else {
            throw K.Failure("This 1PUX file has no export.data inside.")
        }
        let data = K.obj(try K.parseJSON(text, source: "1Password"))
        let c = K.Collector()
        let accounts = K.list(data["accounts"])
        for account in accounts {
            for vault in K.list(account["vaults"]) {
                let name = or(K.str(K.obj(vault["attrs"])["name"]), "Vault")
                let group = accounts.count > 1 ? "\(name) (\(or(K.str(K.obj(account["attrs"])["accountName"]), "account")))" : name
                for it in K.list(vault["items"]) where K.str(it["state"]) != "trashed" {
                    onePuxItem(it, c, group: group)
                }
            }
        }
        return try c.result()
    }

    static let onePasswordCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                             steps: ["In the 1Password app, choose File → Export.", "Choose CSV and save the file. CSV includes logins and passwords only; 1PUX keeps everything."]) { f in
        let text = f.text
        let h = K.csvHeader(text)
        guard h.contains("title"), h.contains("password") else { throw K.Failure("This doesn’t look like a 1Password CSV export.") }
        let c = K.Collector()
        for r in K.csvRecords(text) {
            let more = split(r["urls"] ?? "", by: "\n,")
            c.add("", K.loginOrNote(Build(title: r["title"], notes: r["notes"], favorite: K.truthy(r["favorite"]),
                                          urls: [r["url"] ?? r["website"]] + more),
                                    username: r["username"], password: r["password"], totp: r["otpauth"]))
        }
        return try c.result()
    }

    // MARK: Bitwarden

    static func base64URL(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        while out.hasSuffix("=") { out.removeLast() }
        return out
    }

    /// Bitwarden stores credential ids as a GUID, or as "b64." + base64url for ids that aren't 16 bytes.
    static func bwCredentialID(_ id: String) -> String? {
        if id.hasPrefix("b64.") { return base64URL(String(id.dropFirst(4))) }
        let hex = id.replacingOccurrences(of: "-", with: "")
        guard hex.count == 32, let bytes = Data(hex: hex) else { return nil }
        return base64URL(bytes.base64EncodedString())
    }

    /// Passkeys Bitwarden exported (ES256 only; protocol.md §6, Passkeys).
    static func bwPasskeys(_ list: Any?) -> [JSONValue] {
        K.list(list).compactMap { k in
            let algorithm = K.str(k["keyAlgorithm"]), curve = K.str(k["keyCurve"])
            guard let credential = bwCredentialID(K.str(k["credentialId"])), !K.str(k["keyValue"]).isEmpty, !K.str(k["rpId"]).isEmpty,
                  algorithm.isEmpty || algorithm == "ECDSA", curve.isEmpty || curve == "P-256"
            else { return nil }
            var raw: [String: JSONValue] = [
                "id": .string(UUID().uuidString.lowercased()), "credential_id": .string(credential), "rp_id": .string(K.str(k["rpId"])),
                "user_handle": .string(base64URL(K.str(k["userHandle"]))), "user_name": .string(K.str(k["userName"])),
                "key": .string(base64URL(K.str(k["keyValue"]))),
            ]
            if !K.str(k["rpName"]).isEmpty { raw["rp_name"] = .string(K.str(k["rpName"])) }
            if !K.str(k["userDisplayName"]).isEmpty { raw["user_display_name"] = .string(K.str(k["userDisplayName"])) }
            if let created = isoDate(K.str(k["creationDate"])) { raw["created"] = .string(created) }
            return .object(raw)
        }
    }

    /// An ISO 8601 date as JavaScript's toISOString writes it (milliseconds, UTC), or nil.
    static func isoDate(_ s: String) -> String? {
        let plain = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = fractional.date(from: s) ?? plain.date(from: s) else { return nil }
        return fractional.string(from: date)
    }

    static func bwFields(_ fields: Any?) -> [JSONValue?] {
        K.list(fields).filter { K.str($0["type"]) != "3" }.map {
            K.field(or(K.str($0["name"]), "Field"), $0["value"], K.str($0["type"]) == "1" ? .concealed : .text)
        }
    }

    static func bwItem(_ it: [String: Any]) -> Payload? {
        var base = Build(title: K.str(it["name"]), notes: K.str(it["notes"]), favorite: K.flag(it["favorite"]), fields: bwFields(it["fields"]))
        switch K.str(it["type"]) {
        case "1":
            let login = K.obj(it["login"])
            let passkeys = bwPasskeys(login["fido2Credentials"])
            base.urls = K.list(login["uris"]).map { K.str($0["uri"]) }
            let user = K.str(login["username"]), pass = K.str(login["password"]), totp = K.str(login["totp"])
            if passkeys.isEmpty { return K.loginOrNote(base, username: user, password: pass, totp: totp) }
            base.values = ["username": user, "password": pass, "totp": totp]
            var p = K.item(.login, base)
            p["passkeys"] = .array(passkeys)
            return p
        case "2": return K.item(.note, base)
        case "3":
            let card = K.obj(it["card"])
            base.values = ["cardholder": K.str(card["cardholderName"]), "number": K.str(card["number"]),
                           "expiry": K.expiry(card["expMonth"], card["expYear"]), "cvv": K.str(card["code"])]
            base.fields.append(K.field("Brand", card["brand"]))
            return K.item(.card, base)
        case "4":
            let i = K.obj(it["identity"])
            func s(_ k: String) -> String { K.str(i[k]) }
            let place = [s("city"), s("state"), s("postalCode")].filter { !$0.isEmpty }.joined(separator: " ")
            base.values = [
                "full_name": [s("title"), s("firstName"), s("middleName"), s("lastName")].filter { !$0.isEmpty }.joined(separator: " "),
                "email": s("email"), "phone": s("phone"), "company": s("company"),
                "address": [s("address1"), s("address2"), s("address3"), place, s("country")].filter { !$0.isEmpty }.joined(separator: "\n"),
            ]
            base.fields += [K.field("Username", i["username"]), K.field("SSN", i["ssn"], .concealed),
                            K.field("Passport Number", i["passportNumber"]), K.field("License Number", i["licenseNumber"])]
            return K.item(.identity, base)
        case "5":
            let key = K.obj(it["sshKey"])
            base.values = ["private_key": K.str(key["privateKey"]), "public_key": K.str(key["publicKey"])]
            return K.item(.sshKey, base)
        default: return nil
        }
    }

    static let bitwardenJSON = ImportFormat(id: "json", label: "JSON (.json)", extensions: ["json"],
                                            steps: ["In Bitwarden, go to Tools → Export vault (or Settings → Vault → Export).", "Choose .json, leave it unencrypted, and save the file."]) { f in
        let data = K.obj(try K.parseJSON(f.text, source: "Bitwarden"))
        if K.flag(data["encrypted"]) {
            throw K.Failure("This export is password-protected. Export it again from Bitwarden without encryption, import it here, then delete the file.")
        }
        guard let items = data["items"] as? [Any] else { throw K.Failure("This doesn’t look like a Bitwarden JSON export.") }
        let folders = Dictionary(K.list(data["folders"]).map { (K.str($0["id"]), K.str($0["name"])) }, uniquingKeysWith: { a, _ in a })
        let collections = Dictionary(K.list(data["collections"]).map { (K.str($0["id"]), K.str($0["name"])) }, uniquingKeysWith: { a, _ in a })
        let c = K.Collector()
        for it in items.compactMap({ $0 as? [String: Any] }) {
            let folder = K.str(it["folderId"])
            let collection = (it["collectionIds"] as? [Any])?.first.map(K.str)
            c.add(!folder.isEmpty ? folders[folder] : collection.flatMap { collections[$0] } ?? "", bwItem(it))
        }
        return try c.result()
    }

    static let bitwardenCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                           steps: ["In Bitwarden, go to Tools → Export vault.", "Choose .csv and save the file. CSV includes logins and notes only; JSON keeps cards and identities."]) { f in
        let text = f.text
        try K.requireColumns(text, ["type", "name", "login_password"], source: "Bitwarden")
        let c = K.Collector()
        for r in K.csvRecords(text) {
            let fields: [JSONValue?] = (r["fields"] ?? "").components(separatedBy: "\n").map { line in
                guard let at = line.range(of: ": "), at.lowerBound > line.startIndex else { return nil }
                return K.field(String(line[..<at.lowerBound]), String(line[at.upperBound...]))
            }
            let base = Build(title: r["name"], notes: r["notes"], favorite: K.truthy(r["favorite"]), fields: fields)
            var withURLs = base
            withURLs.urls = split(r["login_uri"] ?? "", by: "\n,")
            let p = r["type"] == "note" ? K.item(.note, base)
                : K.loginOrNote(withURLs, username: r["login_username"], password: r["login_password"], totp: r["login_totp"])
            c.add(r["folder"] ?? r["collections"]?.components(separatedBy: ",").first, p)
        }
        return try c.result()
    }

    // MARK: LastPass

    static let lpNoteTypes: [String: (type: ItemType, map: [String: String])] = [
        "Credit Card": (.card, ["Name on Card": "cardholder", "Number": "number", "Security Code": "cvv", "Expiration Date": "expiry"]),
        "Bank Account": (.bankAccount, ["Bank Name": "bank_name", "Account Number": "account_number", "Routing Number": "routing_code", "SWIFT Code": "swift", "PIN": "pin"]),
        "Address": (.identity, ["Email": "email", "Phone": "phone", "Company": "company", "Birthday": "birthday"]),
        "Database": (.database, ["Type": "db_type", "Hostname": "hostname", "Port": "port", "Database": "database", "Username": "username", "Password": "password"]),
        "Server": (.server, ["Hostname": "url", "Username": "username", "Password": "password"]),
        "Wi-Fi Password": (.wifi, ["SSID": "ssid", "Password": "password", "Connection Type": "security"]),
        "Email Account": (.emailAccount, ["Username": "email", "Password": "password", "Server": "imap_server", "SMTP Server": "smtp_server"]),
        "Passport": (.passport, ["Name": "full_name", "Number": "passport_number", "Nationality": "nationality", "Issued Date": "issued", "Expiration Date": "expires"]),
        "Driver's License": (.driverLicense, ["Name": "full_name", "Number": "license_number", "License Class": "license_class", "State": "authority", "Expiration Date": "expires"]),
        "Membership": (.membership, ["Organization": "organization", "Member Name": "member_name", "Membership Number": "member_id", "PIN": "pin", "Expiration Date": "expires"]),
        "SSH Key": (.sshKey, ["Private Key": "private_key", "Public Key": "public_key", "Bit Strength": "", "Passphrase": "passphrase"]),
        "Software License": (.softwareLicense, ["License Key": "license_key", "Version": "version", "Licensee": "licensed_to", "Email Address": "registered_email", "Expiration Date": "expires"]),
    ]

    static func lastPassNote(title: String, extra: String, favorite: Bool) -> Payload {
        let lines = extra.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let first = lines.first, first.hasPrefix("NoteType:") else {
            return K.item(.note, Build(title: title, notes: extra, favorite: favorite))
        }
        let kind = String(first.dropFirst("NoteType:".count)).trimmed
        let spec = lpNoteTypes[kind]
        var values: [String: String] = [:]
        var fields: [JSONValue?] = []
        var notes = ""
        var i = 1
        while i < lines.count {
            defer { i += 1 }
            guard let at = lines[i].firstIndex(of: ":") else { continue }
            let key = String(lines[i][..<at]), value = String(lines[i][lines[i].index(after: at)...])
            if key == "Notes" { notes = ([value] + lines[(i + 1)...]).joined(separator: "\n"); break }
            if key == "Language" || value.trimmed.isEmpty { continue }
            if let ours = spec?.map[key], !ours.isEmpty { values[ours] = value }
            else if spec?.type == .identity, ["First Name", "Middle Name", "Last Name"].contains(key) {
                values["full_name"] = [values["full_name"] ?? "", value].filter { !$0.isEmpty }.joined(separator: " ")
            } else {
                let secret = key.range(of: "password|pin|code|number", options: [.regularExpression, .caseInsensitive]) != nil
                fields.append(K.field(key, value, secret ? .concealed : .text))
            }
        }
        if spec?.type == .card, let raw = values["expiry"], !raw.isEmpty {
            let parts = raw.components(separatedBy: ",")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "MMMM"
            if let date = formatter.date(from: parts[0].trimmed) {
                values["expiry"] = K.expiry(Calendar(identifier: .gregorian).component(.month, from: date), parts.count > 1 ? parts[1] : nil)
            }
        }
        return K.item(spec?.type ?? .note, Build(title: title, notes: notes, favorite: favorite,
                                                fields: spec != nil ? fields : [K.field("Type", kind)] + fields, values: values))
    }

    static let lastPassCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                          steps: ["In the LastPass browser extension, open Account → Fix a problem yourself → Advanced → Export.", "Save the export as a .csv file."]) { f in
        let text = f.text
        try K.requireColumns(text, ["url", "username", "password", "name", "grouping"], source: "LastPass")
        let c = K.Collector()
        for r in K.csvRecords(text) {
            let fav = K.truthy(r["fav"])
            let p = r["url"] == "http://sn"
                ? lastPassNote(title: r["name"] ?? "", extra: r["extra"] ?? "", favorite: fav)
                : K.loginOrNote(Build(title: r["name"], notes: r["extra"], favorite: fav, urls: [r["url"]]),
                                username: r["username"], password: r["password"], totp: r["totp"])
            c.add((r["grouping"] ?? "").replacingOccurrences(of: "\\", with: " / "), p)
        }
        return try c.result()
    }

    // MARK: Dashlane

    static func dashlaneCredentials(_ text: String, _ c: K.Collector) {
        for r in K.csvRecords(text) {
            let alternate = !(r["username2"] ?? "").isEmpty && !(r["username"] ?? "").isEmpty ? K.field("Alternate Username", r["username2"]) : nil
            c.add("", K.loginOrNote(Build(title: or(r["title"], K.hostTitle(r["url"] ?? "")), notes: r["note"], urls: [r["url"]],
                                          fields: [alternate, K.field("Category", r["category"])]),
                                    username: or(r["username"], r["username2"], r["username3"]), password: r["password"],
                                    totp: or(r["otpurl"], r["otpsecret"])))
        }
    }

    static let dashlane = ImportFormat(id: "csv", label: "CSV (.csv or .zip)", extensions: ["csv", "zip"],
                                       steps: ["In the Dashlane web app, go to Settings → Export data.", "Choose CSV and save the file. Dashlane may give you a .zip of several CSV files; pick the .zip."]) { f in
        let c = K.Collector()
        if f.name.lowercased().hasSuffix(".zip") {
            let files = try K.readZip(f.data)
            func get(_ n: String) -> String? { K.zipText(files) { $0.lowercased().hasSuffix(n) } }
            let creds = get("credentials.csv"), notes = get("securenotes.csv"), pay = get("payments.csv"), ids = get("ids.csv")
            if let creds { dashlaneCredentials(creds, c) }
            if let notes { for r in K.csvRecords(notes) { c.add("", K.item(.note, Build(title: r["title"], notes: r["note"]))) } }
            if let pay {
                for r in K.csvRecords(pay) {
                    c.add("", r["type"] == "bank"
                          ? K.item(.bankAccount, Build(title: r["account_name"], notes: r["note"], values: [
                              "bank_name": r["issuing_bank"], "account_holder": r["account_holder"],
                              "account_number": r["account_number"], "routing_code": r["routing_number"]]))
                          : K.item(.card, Build(title: r["account_name"], notes: r["note"], values: [
                              "cardholder": r["account_holder"], "number": r["cc_number"], "cvv": r["code"],
                              "expiry": K.expiry(r["expiration_month"], r["expiration_year"])])))
                }
            }
            if let ids {
                for r in K.csvRecords(ids) {
                    let type: ItemType = r["type"] == "passport" ? .passport : r["type"] == "driver_license" ? .driverLicense : .note
                    var b = Build(title: or(r["name"], r["type"]))
                    switch type {
                    case .passport: b.values = ["full_name": r["name"], "passport_number": r["number"], "issued": r["issue_date"], "expires": r["expiration_date"]]
                    case .driverLicense: b.values = ["full_name": r["name"], "license_number": r["number"], "authority": or(r["state"], r["place_of_issue"]), "expires": r["expiration_date"]]
                    default: b.fields = [K.field("Type", r["type"]), K.field("Number", r["number"], .concealed)]
                    }
                    c.add("", K.item(type, b))
                }
            }
            if creds == nil, notes == nil, pay == nil, ids == nil {
                throw K.Failure("This ZIP has none of Dashlane’s CSV files (credentials.csv, securenotes.csv…).")
            }
        } else {
            let text = f.text
            try K.requireColumns(text, ["username", "title", "password"], source: "Dashlane")
            dashlaneCredentials(text, c)
        }
        return try c.result()
    }

    // MARK: Proton Pass

    static func protonItem(_ it: [String: Any]) -> Payload? {
        let d = K.obj(it["data"]), ct = K.obj(d["content"]), meta = K.obj(d["metadata"])
        func s(_ k: String) -> String { K.str(ct[k]) }
        let fields: [JSONValue?] = K.list(d["extraFields"]).map { x in
            let data = K.obj(x["data"]), type = K.str(x["type"])
            return K.field(or(K.str(x["fieldName"]), "Field"), data["content"] ?? data["totpUri"],
                           type == "hidden" ? .concealed : type == "totp" ? .totp : .text)
        }
        var base = Build(title: K.str(meta["name"]), notes: K.str(meta["note"]), favorite: K.flag(it["pinned"]), fields: fields)
        switch K.str(d["type"]) {
        case "login":
            base.urls = (ct["urls"] as? [Any] ?? []).map(K.str)
            if !s("itemUsername").isEmpty, !s("itemEmail").isEmpty { base.fields.append(K.field("Email", s("itemEmail"), .email)) }
            return K.loginOrNote(base, username: or(s("itemUsername"), s("username"), s("itemEmail")), password: s("password"), totp: s("totpUri"))
        case "note": return K.item(.note, base)
        case "alias":
            let alias = K.str(it["aliasEmail"])
            base.values = ["username": alias]
            base.fields.append(K.field("Alias", alias, .email))
            return K.item(.login, base)
        case "creditCard":
            let parts = s("expirationDate").components(separatedBy: "-")
            let month = parts.count > 1 ? parts[1] : ""
            base.values = ["cardholder": s("cardholderName"), "number": s("number"), "cvv": s("verificationNumber"), "pin": s("pin"),
                           "expiry": month.isEmpty ? "" : K.expiry(month, parts[0])]
            return K.item(.card, base)
        case "identity":
            let place = [s("city"), s("stateOrProvince"), s("zipOrPostalCode")].filter { !$0.isEmpty }.joined(separator: " ")
            base.values = [
                "full_name": or(s("fullName"), [s("firstName"), s("middleName"), s("lastName")].filter { !$0.isEmpty }.joined(separator: " ")),
                "email": s("email"), "phone": s("phoneNumber"), "company": or(s("company"), s("organization")), "birthday": s("birthdate"),
                "address": [s("streetAddress"), place, s("countryOrRegion")].filter { !$0.isEmpty }.joined(separator: "\n"),
            ]
            return K.item(.identity, base)
        case "wifi":
            base.values = ["ssid": s("ssid"), "password": s("password"), "security": s("security")]
            return K.item(.wifi, base)
        case "sshKey":
            base.values = ["private_key": s("privateKey"), "public_key": s("publicKey")]
            return K.item(.sshKey, base)
        default: return K.item(.note, base)
        }
    }

    static let protonZip = ImportFormat(id: "zip", label: "ZIP or JSON (.zip, .json)", extensions: ["zip", "json"],
                                        steps: ["In Proton Pass, go to Settings → Export.", "Choose the unencrypted ZIP (JSON) format and save the file. PGP-encrypted exports can’t be read here."]) { f in
        let text = f.name.lowercased().hasSuffix(".zip") ? K.zipText(try K.readZip(f.data)) { $0.hasSuffix("data.json") } : f.text
        guard let text else { throw K.Failure("This ZIP has no data.json inside. Export again without PGP encryption.") }
        let data = K.obj(try K.parseJSON(text, source: "Proton Pass"))
        if K.flag(data["encrypted"]) { throw K.Failure("This export is encrypted. Export again from Proton Pass without PGP encryption.") }
        guard let vaults = data["vaults"] as? [String: Any] else { throw K.Failure("This doesn’t look like a Proton Pass export.") }
        let c = K.Collector()
        // JSON objects have no order once read; vaults come in name order.
        for vault in vaults.values.map(K.obj).sorted(by: { K.str($0["name"]) < K.str($1["name"]) }) {
            for it in K.list(vault["items"]) where K.str(it["state"]) != "2" {
                c.add(or(K.str(vault["name"]), "Vault"), protonItem(it))
            }
        }
        return try c.result()
    }

    static let protonCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                        steps: ["In Proton Pass, go to Settings → Export.", "Choose CSV and save the file."]) { f in
        let text = f.text
        try K.requireColumns(text, ["type", "name", "password", "vault"], source: "Proton Pass")
        let c = K.Collector()
        for r in K.csvRecords(text) {
            let p = r["type"] == "note" ? K.item(.note, Build(title: r["name"], notes: r["note"]))
                : K.loginOrNote(Build(title: r["name"], notes: r["note"], urls: (r["url"] ?? "").components(separatedBy: ",")),
                                username: or(r["username"], r["email"]), password: r["password"], totp: r["totp"])
            c.add(r["vault"], p)
        }
        return try c.result()
    }

    // MARK: Keeper

    static let keeperJSON = ImportFormat(id: "json", label: "JSON (.json)", extensions: ["json"],
                                         steps: ["In the Keeper web vault, go to Settings → Export.", "Choose JSON and save the file."]) { f in
        let data = K.obj(try K.parseJSON(f.text, source: "Keeper"))
        guard let records = data["records"] as? [Any] else { throw K.Failure("This doesn’t look like a Keeper JSON export.") }
        let c = K.Collector()
        for r in records.compactMap({ $0 as? [String: Any] }) {
            let custom = K.obj(r["custom_fields"])
            var totp = ""
            var fields: [JSONValue?] = []
            for k in custom.keys.sorted() {
                let v = custom[k]
                if k.hasPrefix("$oneTimeCode") { totp = K.str(v); continue }
                let label = k.replacingOccurrences(of: #"^\$\w+::?"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #":\d+$"#, with: "", options: .regularExpression)
                let value: Any? = v is [String: Any] || v is [Any]
                    ? (try? JSONSerialization.data(withJSONObject: v!, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } : v
                fields.append(K.field(label.isEmpty ? k : label, value))
            }
            let folder = K.list(r["folders"]).first
            let group = folder.map { [K.str($0["shared_folder"]), K.str($0["folder"])].filter { !$0.isEmpty }.joined(separator: " / ") } ?? ""
            c.add(group.replacingOccurrences(of: "\\", with: " / "),
                  K.loginOrNote(Build(title: K.str(r["title"]), notes: K.str(r["notes"]), urls: [K.str(r["login_url"])], fields: fields),
                                username: K.str(r["login"]), password: K.str(r["password"]), totp: totp))
        }
        return try c.result()
    }

    static let keeperCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                        steps: ["In the Keeper web vault, go to Settings → Export.", "Choose CSV and save the file."]) { f in
        let c = K.Collector()
        for r in K.parseCSV(f.text) {
            func at(_ i: Int) -> String { i < r.count ? r[i] : "" }
            let rest = Array(r.dropFirst(7))
            var fields: [JSONValue?] = []
            var totp = ""
            var i = 0
            while i + 1 < rest.count {
                if rest[i].range(of: #"^(\$oneTimeCode|TFC:Keeper)"#, options: [.regularExpression, .caseInsensitive]) != nil { totp = rest[i + 1] }
                else { fields.append(K.field(rest[i], rest[i + 1])) }
                i += 2
            }
            c.add([at(6), at(0)].filter { !$0.isEmpty }.joined(separator: " / ").replacingOccurrences(of: "\\", with: " / "),
                  K.loginOrNote(Build(title: at(1), notes: at(5), urls: [at(4)], fields: fields), username: at(2), password: at(3), totp: totp))
        }
        return try c.result()
    }

    // MARK: NordPass

    static let nordPassCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                          steps: ["In the NordPass app, go to Settings → Export Items.", "Save the .csv file."]) { f in
        let text = f.text
        try K.requireColumns(text, ["name", "url", "username", "password"], source: "NordPass")
        let c = K.Collector()
        for r in K.csvRecords(text) where r["type"] != "folder" {
            var base = Build(title: r["name"], notes: r["note"])
            let p: Payload
            switch r["type"] {
            case "credit_card":
                let parts = (r["expirydate"] ?? "").components(separatedBy: "/")
                base.values = ["cardholder": r["cardholdername"], "number": r["cardnumber"], "cvv": r["cvc"], "pin": r["pin"],
                               "expiry": parts[0].isEmpty ? "" : K.expiry(parts[0], parts.count > 1 ? parts[1] : nil)]
                base.fields = [K.field("ZIP Code", r["zipcode"])]
                p = K.item(.card, base)
            case "identity":
                let place = [r["city"], r["state"], r["zipcode"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                base.values = ["full_name": r["full_name"], "email": r["email"], "phone": r["phone_number"],
                               "address": [r["address1"] ?? "", r["address2"] ?? "", place, r["country"] ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")]
                p = K.item(.identity, base)
            case "note":
                p = K.item(.note, base)
            default:
                base.urls = [r["url"]] + split(r["additional_urls"] ?? "", by: "\n,")
                p = K.loginOrNote(base, username: r["username"], password: r["password"])
            }
            c.add(r["folder"], p)
        }
        return try c.result()
    }

    // MARK: KeePass

    static let keepassXCCSV = ImportFormat(id: "csv", label: "KeePassXC CSV (.csv)", extensions: ["csv"],
                                           steps: ["In KeePassXC, choose Database → Export → CSV File.", "Save the .csv file."]) { f in
        let text = f.text
        try K.requireColumns(text, ["group", "title", "username", "password"], source: "KeePassXC")
        let c = K.Collector()
        for r in K.csvRecords(text) {
            let group = r["group"] ?? ""
            if group.range(of: "(^|/)Recycle Bin$", options: [.regularExpression, .caseInsensitive]) != nil { continue }
            c.add(group.replacingOccurrences(of: "^Root/?", with: "", options: .regularExpression).replacingOccurrences(of: "/", with: " / "),
                  K.loginOrNote(Build(title: r["title"], notes: r["notes"], urls: [r["url"]]),
                                username: r["username"], password: r["password"], totp: r["totp"]))
        }
        return try c.result()
    }

    static let keepassXML = ImportFormat(id: "xml", label: "KeePass 2 XML (.xml)", extensions: ["xml"],
                                         steps: ["In KeePass 2, choose File → Export → KeePass XML (2.x).", "Save the .xml file."]) { f in
        guard let doc = XMLTree.parse(f.data) else { throw K.Failure("This isn’t a valid XML file.") }
        guard doc.name == "KeePassFile", let root = doc.child("Root")?.child("Group") else {
            throw K.Failure("This doesn’t look like a KeePass XML export.")
        }
        let recycle = doc.child("Meta")?.child("RecycleBinUUID")?.text ?? ""
        let known: Set = ["Title", "UserName", "Password", "URL", "Notes", "otp", "TimeOtp-Secret-Base32"]
        let c = K.Collector()
        func walk(_ group: XMLTree, _ path: [String]) {
            if !recycle.isEmpty, group.child("UUID")?.text == recycle { return }
            for entry in group.children("Entry") {
                var values: [(String, String)] = []
                for s in entry.children("String") { values.append((s.child("Key")?.text ?? "", s.child("Value")?.text ?? "")) }
                func get(_ k: String) -> String? { values.last { $0.0 == k }?.1 }
                let fields = values.filter { !known.contains($0.0) }.map { K.field($0.0, $0.1) }
                c.add(path.joined(separator: " / "),
                      K.loginOrNote(Build(title: get("Title"), notes: get("Notes"), urls: [get("URL")], fields: fields),
                                    username: get("UserName"), password: get("Password"), totp: or(get("otp"), get("TimeOtp-Secret-Base32"))))
            }
            for child in group.children("Group") { walk(child, path + [child.child("Name")?.text ?? "Group"]) }
        }
        walk(root, [])
        return try c.result()
    }

    // MARK: Enpass

    static let enpassJSON = ImportFormat(id: "json", label: "JSON (.json)", extensions: ["json"],
                                         steps: ["In Enpass, choose File → Export, pick the vault and the .json format.", "Save the file."]) { f in
        let data = K.obj(try K.parseJSON(f.text, source: "Enpass"))
        guard let items = data["items"] as? [Any] else { throw K.Failure("This doesn’t look like an Enpass JSON export.") }
        let folders = Dictionary(K.list(data["folders"]).map { (K.str($0["uuid"]), K.str($0["title"])) }, uniquingKeysWith: { a, _ in a })
        let c = K.Collector()
        for it in items.compactMap({ $0 as? [String: Any] }) where !K.flag(it["trashed"]) {
            var raw = K.list(it["fields"]).filter { !K.flag($0["deleted"]) && !K.str($0["value"]).isEmpty }
            func take(_ types: String...) -> String {
                guard let i = raw.firstIndex(where: { types.contains(K.str($0["type"])) }) else { return "" }
                return K.str(raw.remove(at: i)["value"])
            }
            var base = Build(title: K.str(it["title"]), notes: K.str(it["note"]), favorite: K.flag(it["favorite"]))
            let folder = (it["folders"] as? [Any] ?? []).compactMap { folders[K.str($0)] }.first { !$0.isEmpty }
            var p: Payload
            switch K.str(it["category"]) {
            case "creditcard":
                base.values = ["cardholder": take("ccName"), "number": take("ccNumber"), "cvv": take("ccCvc"), "expiry": take("ccExpiry"), "pin": take("ccPin")]
                p = K.item(.card, base)
            case "note":
                p = K.item(.note, base)
            default:
                let username = or(take("username"), take("email"))
                let password = take("password")
                base.urls = [take("url")]
                let totp = take("totp")
                p = K.loginOrNote(base, username: username, password: password, totp: totp)
            }
            let extra = raw.compactMap { K.field(or(K.str($0["label"]), "Field"), $0["value"], K.flag($0["sensitive"]) ? .concealed : .text) }
            let all = (p["fields"]?.array ?? []) + extra
            p["fields"] = all.isEmpty ? nil : .array(all)
            c.add(folder, p)
        }
        return try c.result()
    }

    // MARK: RoboForm

    static let roboFormCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                          steps: ["In RoboForm, open Options → Account & Data → Export.", "Choose CSV and save the file."]) { f in
        let text = f.text
        try K.requireColumns(text, ["name", "url", "login", "pwd"], source: "RoboForm")
        let c = K.Collector()
        for r in K.csvRecords(text) {
            let folder = (r["folder"] ?? "").replacingOccurrences(of: "^/", with: "", options: .regularExpression)
            c.add(folder.replacingOccurrences(of: "/", with: " / "),
                  K.loginOrNote(Build(title: r["name"], notes: r["note"], urls: [r["url"]]), username: r["login"], password: r["pwd"]))
        }
        return try c.result()
    }

    // MARK: VaultSpec Pass (round trip)

    static let vaultSpecJSON = ImportFormat(id: "json", label: "VaultSpec export (.json or .zip)", extensions: ["json", "zip"],
                                            steps: ["In VaultSpec Pass, choose File → Export (on the web: Settings → Export).", "Choose VaultSpec JSON (or ZIP with files) and save it. If you protected it with a password, you’ll be asked for it."]) { f in
        let text = f.name.lowercased().hasSuffix(".zip") ? K.zipText(try K.readZip(f.data)) { $0.hasSuffix("vaultspec-export.json") } : f.text
        guard let text else { throw K.Failure("This ZIP has no vaultspec-export.json inside.") }
        let data = K.obj(try K.parseJSON(text, source: "VaultSpec"))
        if K.str(data["format"]) == EncryptedExport.format {
            throw K.Failure("This export is password-protected. Enter its password to import it.")
        }
        guard K.str(data["format"]) == VaultExport.format, let vaults = data["vaults"] as? [Any] else {
            throw K.Failure("This isn’t a VaultSpec Pass export.")
        }
        let c = K.Collector()
        var files = 0
        for v in vaults.compactMap({ $0 as? [String: Any] }) {
            for raw in K.list(v["items"]) {
                guard case .object(var p) = JSONValue(any: raw) else { continue }
                if let attached = p["attachments"]?.array, !attached.isEmpty { files += attached.count }
                p["attachments"] = nil
                c.add(K.str(v["name"]), p)
            }
        }
        if files > 0 {
            c.notes.append("\(files) attached file\(files == 1 ? " isn’t" : "s aren’t") re-uploaded by import. Attach them again from the exported folder if you need them.")
        }
        return try c.result()
    }

    // MARK: Any CSV

    static let generic: [(String, [String])] = [
        ("title", ["title", "name", "account", "item name", "entry"]),
        ("username", ["username", "user name", "login", "user", "email", "login_username", "email address"]),
        ("password", ["password", "pass", "pwd", "login_password"]),
        ("url", ["url", "website", "web site", "uri", "login_uri", "login url", "site", "address"]),
        ("notes", ["notes", "note", "extra", "comments", "comment", "description"]),
        ("totp", ["totp", "otp", "otpauth", "one-time password", "2fa", "login_totp"]),
        ("group", ["folder", "group", "grouping", "vault", "category", "collection"]),
    ]

    static let genericCSV = ImportFormat(id: "csv", label: "CSV (.csv)", extensions: ["csv"],
                                         steps: ["Export your passwords from your current app as a CSV file with a header row.", "Columns like Title, Username, Password, URL, Notes and Folder are recognised; the rest become custom fields."]) { f in
        let text = f.text
        let header = K.csvHeader(text)
        var cols: [String: String] = [:]
        for (key, names) in generic { cols[key] = header.first { names.contains($0) } }
        guard cols["password"] != nil || cols["username"] != nil else {
            throw K.Failure("No Username or Password column was found. Make sure the first row has column names.")
        }
        let used = Set(cols.values)
        let c = K.Collector()
        for r in K.csvRecords(text) {
            func get(_ k: String) -> String { cols[k].flatMap { r[$0] } ?? "" }
            let url = get("url")
            let fields = header.filter { !used.contains($0) }.map { h in
                K.field(h.capitalizedWords, r[h])
            }
            c.add(get("group"), K.loginOrNote(Build(title: or(get("title"), K.hostTitle(url)), notes: get("notes"),
                                                    urls: [K.looksLikeURL(url) ? url : ""], fields: fields),
                                              username: get("username"), password: get("password"), totp: get("totp")))
        }
        return try c.result()
    }

    // MARK: The list

    public static let all: [ImportSource] = [
        ImportSource(id: "1password", name: "1Password", monogram: "1P", tint: "#3b6fd8", formats: [onePux, onePasswordCSV]),
        ImportSource(id: "bitwarden", name: "Bitwarden", monogram: "Bw", tint: "#175ddc", formats: [bitwardenJSON, bitwardenCSV]),
        ImportSource(id: "lastpass", name: "LastPass", monogram: "Lp", tint: "#d32d27", formats: [lastPassCSV]),
        ImportSource(id: "dashlane", name: "Dashlane", monogram: "Da", tint: "#3aa59c", formats: [dashlane]),
        ImportSource(id: "proton", name: "Proton Pass", monogram: "Pr", tint: "#6d4aff", formats: [protonZip, protonCSV]),
        ImportSource(id: "keeper", name: "Keeper", monogram: "Ke", tint: "#c49a00", formats: [keeperJSON, keeperCSV]),
        ImportSource(id: "nordpass", name: "NordPass", monogram: "Np", tint: "#1b9e8a", formats: [nordPassCSV]),
        ImportSource(id: "enpass", name: "Enpass", monogram: "En", tint: "#2a6bd1", formats: [enpassJSON]),
        ImportSource(id: "keepass", name: "KeePass / KeePassXC", monogram: "Kp", tint: "#4a8a3c", formats: [keepassXML, keepassXCCSV]),
        ImportSource(id: "roboform", name: "RoboForm", monogram: "Rf", tint: "#2f8f2f", formats: [roboFormCSV]),
        ImportSource(id: "chrome", name: "Google Chrome", monogram: "Ch", tint: "#1a73e8", formats: [chromiumCSV("Chrome")]),
        ImportSource(id: "edge", name: "Microsoft Edge", monogram: "Ed", tint: "#0c7bd6", formats: [chromiumCSV("Edge")]),
        ImportSource(id: "brave", name: "Brave", monogram: "Br", tint: "#e2522e", formats: [chromiumCSV("Brave")]),
        ImportSource(id: "opera", name: "Opera / Vivaldi / Arc", monogram: "Op", tint: "#c8202f", formats: [chromiumCSV("your browser")]),
        ImportSource(id: "firefox", name: "Firefox", monogram: "Ff", tint: "#e66000", formats: [firefoxCSV]),
        ImportSource(id: "apple", name: "Apple Passwords / Safari", monogram: "Ap", tint: "#9aa0aa", formats: [appleCSV]),
        ImportSource(id: "vaultspec", name: "VaultSpec Pass", monogram: "VS", tint: "#d83a16", formats: [vaultSpecJSON]),
        ImportSource(id: "other", name: "Other (CSV)", monogram: "CSV", tint: "#6e6e76", formats: [genericCSV]),
    ]

    public static func source(_ id: String) -> ImportSource? { all.first { $0.id == id } }

    /// Which app and format a dropped file most likely came from, by its name and contents; nil if unknown.
    public static func detect(_ file: ImportFile) -> (source: ImportSource, format: ImportFormat)? {
        func pick(_ id: String, _ format: String) -> (ImportSource, ImportFormat)? {
            guard let s = source(id), let f = s.formats.first(where: { $0.id == format }) else { return nil }
            return (s, f)
        }
        let name = file.name.lowercased()
        if name.hasSuffix(".1pux") { return pick("1password", "1pux") }
        if name.hasSuffix(".xml") { return pick("keepass", "xml") }
        if name.hasSuffix(".zip") {
            guard let files = try? K.readZip(file.data) else { return nil }
            let names = files.keys.map { $0.lowercased() }
            if names.contains(where: { $0.hasSuffix("export.data") }) { return pick("1password", "1pux") }
            if names.contains(where: { $0.hasSuffix("vaultspec-export.json") }) { return pick("vaultspec", "json") }
            if names.contains(where: { $0.hasSuffix("data.json") }) { return pick("proton", "zip") }
            if names.contains(where: { $0.hasSuffix("credentials.csv") || $0.hasSuffix("securenotes.csv") }) { return pick("dashlane", "csv") }
            return nil
        }
        if name.hasSuffix(".json") {
            let data = K.obj(try? K.parseJSON(file.text, source: ""))
            if K.str(data["format"]) == VaultExport.format || K.str(data["format"]) == EncryptedExport.format { return pick("vaultspec", "json") }
            if data["vaults"] is [String: Any] { return pick("proton", "zip") }
            if data["records"] is [Any] { return pick("keeper", "json") }
            if data["items"] is [Any] {
                return K.list(data["items"]).contains { $0["category"] != nil } ? pick("enpass", "json") : pick("bitwarden", "json")
            }
            return nil
        }
        guard name.hasSuffix(".csv") else { return nil }
        let h = Set(K.csvHeader(file.text))
        func has(_ columns: String...) -> Bool { columns.allSatisfy(h.contains) }
        if has("login_password", "type", "name") { return pick("bitwarden", "csv") }
        if has("grouping", "url", "username", "password", "name") { return pick("lastpass", "csv") }
        if has("vault", "type", "name", "password") { return pick("proton", "csv") }
        if has("group", "title", "username", "password") { return pick("keepass", "csv") }
        if has("login", "pwd") { return pick("roboform", "csv") }
        if has("additional_urls", "username", "password") { return pick("nordpass", "csv") }
        if has("username2", "title", "password") { return pick("dashlane", "csv") }
        if has("httprealm", "url", "username", "password") { return pick("firefox", "csv") }
        if has("title", "url", "username", "password", "otpauth") { return pick("apple", "csv") }
        if has("name", "url", "username", "password"), h.count <= 5 { return pick("chrome", "csv") }
        return pick("other", "csv")
    }

    // MARK: Helpers

    /// JavaScript's `a || b || c` for strings: the first that isn't blank.
    static func or(_ values: String?...) -> String { values.first { !($0 ?? "").isEmpty }.flatMap { $0 } ?? "" }

    static func split(_ s: String, by separators: String) -> [String?] {
        s.components(separatedBy: CharacterSet(charactersIn: separators))
    }
}

private extension String {
    /// "security question" → "Security Question"; only the first letter of each word changes.
    nonisolated var capitalizedWords: String {
        var out = "", start = true
        for ch in self {
            out += start ? ch.uppercased() : String(ch)
            start = ch.isWhitespace
        }
        return out
    }
}

extension JSONValue {
    /// A value from JSONSerialization.
    nonisolated init(any value: Any) {
        switch value {
        case let s as String: self = .string(s)
        case let n as NSNumber: self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case let a as [Any]: self = .array(a.map(JSONValue.init(any:)))
        case let o as [String: Any]: self = .object(o.mapValues(JSONValue.init(any:)))
        default: self = .null
        }
    }
}

/// A small XML element tree, for KeePass exports.
nonisolated final class XMLTree {
    let name: String
    var text = ""
    var elements: [XMLTree] = []

    init(name: String) { self.name = name }

    func child(_ name: String) -> XMLTree? { elements.first { $0.name == name } }
    func children(_ name: String) -> [XMLTree] { elements.filter { $0.name == name } }

    static func parse(_ data: Data) -> XMLTree? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse() else { return nil }
        return builder.root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLTree?
        var stack: [XMLTree] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            let node = XMLTree(name: name)
            if let parent = stack.last { parent.elements.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }

        func parser(_ parser: XMLParser, foundCDATA data: Data) { stack.last?.text += String(decoding: data, as: UTF8.self) }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
        }
    }
}
