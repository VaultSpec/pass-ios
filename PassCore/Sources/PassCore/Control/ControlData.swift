import Foundation

/// Answers to vsp requests from the unlocked vault's contents. No approvals and no saving here: the app
/// does those, so this part can be tested on its own.
public nonisolated struct ControlData: Sendable {
    public let vaults: [VaultInfo]
    public let items: [Item]

    public init(vaults: [VaultInfo], items: [Item]) {
        self.vaults = vaults
        self.items = items
    }

    private func vaultName(_ id: String) -> String { vaults.first { $0.id == id }?.name ?? id }

    private func row(_ item: Item) -> Control.ItemRow {
        Control.ItemRow(id: item.id, vaultID: item.vaultID, vault: vaultName(item.vaultID), title: item.payload.displayTitle,
                        type: item.payload.typeWire.isEmpty ? "item" : item.payload.typeWire, subtitle: item.payload.subtitle)
    }

    public var vaultRows: [Control.VaultRow] {
        vaults.map { Control.VaultRow(id: $0.id, name: $0.name, canEdit: $0.canEdit) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Finding

    private var referenceVaults: [SecretReference.Vault] { vaults.map { .init(id: $0.id, name: $0.name) } }
    private var entries: [SecretReference.Entry] { items.map { .init(id: $0.id, vaultID: $0.vaultID, payload: $0.payload) } }

    static func failure(_ error: SecretReference.ResolveError) -> Control.Failure {
        switch error {
        case .ambiguous: Control.Failure(.ambiguous, error.localizedDescription)
        default: Control.Failure(.notFound, error.localizedDescription)
        }
    }

    /// A vault by ID or name.
    public func vault(_ name: String) throws(Control.Failure) -> VaultInfo {
        let byID = vaults.filter { $0.id == name }
        let byName = vaults.filter { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
        for stage in [byID, byName] where !stage.isEmpty {
            guard stage.count == 1 else {
                throw Self.failure(.ambiguous(what: "vault", name: name, ids: stage.map(\.id)))
            }
            return stage[0]
        }
        throw Self.failure(.vaultNotFound(name))
    }

    /// An item by ID or title, in one vault or in all of them.
    public func item(vault: String?, item name: String) throws(Control.Failure) -> Item {
        let pool: [Item]
        if let vault { let v = try self.vault(vault); pool = items.filter { $0.vaultID == v.id } } else { pool = items }
        let byID = pool.filter { $0.id == name }
        let byTitle = pool.filter { $0.payload.title.compare(name, options: .caseInsensitive) == .orderedSame }
        for stage in [byID, byTitle] where !stage.isEmpty {
            guard stage.count == 1 else {
                let ids = stage.map { "\(vaultName($0.vaultID))/\($0.id)" }
                throw Self.failure(.ambiguous(what: "item", name: name, ids: ids))
            }
            return stage[0]
        }
        throw Self.failure(.itemNotFound(name))
    }

    // MARK: Answers

    public func itemRows(_ params: Control.Params) throws(Control.Failure) -> [Control.ItemRow] {
        var pool = items
        if let vault = params.vault { let v = try self.vault(vault); pool = pool.filter { $0.vaultID == v.id } }
        if let type = params.type?.lowercased(), !type.isEmpty {
            pool = pool.filter { $0.payload.typeWire == type || $0.payload.type.label.lowercased() == type }
        }
        if let query = params.query, !query.isEmpty { pool = pool.filter { $0.payload.matches(query) } }
        return pool.map(row).sorted { ($0.vault, $0.title.lowercased()) < ($1.vault, $1.title.lowercased()) }
    }

    public func detail(_ params: Control.Params) throws(Control.Failure) -> Control.ItemDetail {
        guard let name = params.item else { throw Control.Failure(.invalid, "Name an item.") }
        let item = try self.item(vault: params.vault, item: name)
        let p = item.payload
        var fields = p.filledFields.map { spec, value in
            Control.Field(name: spec.key, label: spec.label, value: value, secret: spec.kind.secret, kind: spec.kind.rawValue)
        }
        fields += p.customFields.map {
            Control.Field(name: $0.label.isEmpty ? $0.id : $0.label, label: $0.label, value: $0.value,
                          secret: $0.kind.secret, kind: $0.kind.rawValue)
        }
        if !p.notes.isEmpty {
            fields.append(Control.Field(name: "notes", label: "Notes", value: p.notes, secret: false, kind: "multiline"))
        }
        let variables = p.type == .environment ? p.variables.map { Control.Variable(key: $0.key, value: $0.value, secret: $0.secret) } : nil
        return Control.ItemDetail(row: row(item), fields: fields, variables: variables, urls: p.urls)
    }

    public func resolve(_ refs: [String]) -> [Control.Resolved] {
        refs.map { text in
            do {
                let ref = try SecretReference(parsing: text)
                let found = try ref.resolve(vaults: referenceVaults, items: entries)
                return Control.Resolved(ref: text, value: found.value, secret: found.secret)
            } catch let error as SecretReference.ResolveError {
                return Control.Resolved(ref: text, error: Self.failure(error))
            } catch {
                return Control.Resolved(ref: text, error: Control.Failure(.invalid, "“\(text)” isn't a reference like vs://vault/item/field."))
            }
        }
    }

    public func totp(_ params: Control.Params, at date: Date = .now) throws(Control.Failure) -> Control.TOTP {
        guard let name = params.item else { throw Control.Failure(.invalid, "Name an item.") }
        let item = try self.item(vault: params.vault, item: name)
        guard let setup = item.payload.oneTimeSetup, let code = OneTimeCode(setup) else {
            throw Control.Failure(.notFound, "“\(item.payload.displayTitle)” has no one-time code.")
        }
        let left = code.period - Int(date.timeIntervalSince1970) % code.period
        return Control.TOTP(code: code.code(at: date), secondsLeft: left)
    }

    /// The items whose secrets an answer gives away, for their organisation's activity log.
    public func handedOver(_ params: Control.Params, _ result: Control.Result) -> [Item] {
        var ids: Set<String> = []
        for found in result.resolved ?? [] where found.value != nil && found.secret == true {
            if let ref = try? SecretReference(parsing: found.ref), let r = try? ref.resolve(vaults: referenceVaults, items: entries) { ids.insert(r.itemID) }
        }
        if let item = result.item, item.fields.contains(where: { $0.secret && !$0.value.isEmpty }) || item.variables?.contains(where: { $0.secret == true && !$0.value.isEmpty }) == true {
            ids.insert(item.row.id)
        }
        if result.totp != nil || result.variables?.isEmpty == false, let name = params.item, let item = try? item(vault: params.vault, item: name) { ids.insert(item.id) }
        return items.filter { ids.contains($0.id) }
    }

    // MARK: Writing

    private static func checked(_ variables: [Control.Variable]?) throws(Control.Failure) -> [EnvVariable] {
        guard let variables, !variables.isEmpty else { throw Control.Failure(.invalid, "Give at least one KEY=value.") }
        var out: [EnvVariable] = []
        for v in variables {
            guard EnvVariable.isValidKey(v.key) else {
                throw Control.Failure(.invalid, "“\(v.key)” isn't a valid name. Use letters, digits and _ . -, not starting with a digit.")
            }
            out.append(EnvVariable(key: v.key, value: v.value, secret: v.secret))
        }
        return out
    }

    /// The Environment item with these variables added or changed, ready to save.
    public func envSet(_ params: Control.Params) throws(Control.Failure) -> (existing: Item, payload: ItemPayload) {
        guard let name = params.item else { throw Control.Failure(.invalid, "Name an Environment item.") }
        let item = try self.item(vault: params.vault, item: name)
        guard item.payload.type == .environment else {
            throw Control.Failure(.invalid, "“\(item.payload.displayTitle)” isn't an Environment item.")
        }
        guard vaults.first(where: { $0.id == item.vaultID })?.canEdit == true else {
            throw Control.Failure(.readOnly, "You can't change items in “\(vaultName(item.vaultID))”.")
        }
        var payload = item.payload
        var updates = try Self.checked(params.variables)
        // Changing a value keeps whether it's secret, unless the request says.
        for index in updates.indices {
            if params.variables?[index].secret == nil, let old = payload.variable(updates[index].key) {
                updates[index].secret = old.secret
            }
        }
        payload.setVariables(updates)
        return (item, payload)
    }

    /// A new Environment item, ready to save in the vault returned.
    public func envCreate(_ params: Control.Params) throws(Control.Failure) -> (vaultID: String, payload: ItemPayload) {
        guard let title = params.title?.trimmingCharacters(in: .whitespaces), !title.isEmpty else {
            throw Control.Failure(.invalid, "Give the Environment a title.")
        }
        let vault: VaultInfo
        if let name = params.vault { vault = try self.vault(name) } else {
            guard let first = vaults.first(where: \.canEdit) else { throw Control.Failure(.readOnly, "There's no vault you can add to.") }
            vault = first
        }
        guard vault.canEdit else { throw Control.Failure(.readOnly, "You can't add items to “\(vault.name)”.") }
        if items.contains(where: { $0.vaultID == vault.id && $0.payload.title.compare(title, options: .caseInsensitive) == .orderedSame }) {
            throw Control.Failure(.invalid, "“\(vault.name)” already has an item named “\(title)”.")
        }
        var payload = ItemPayload(type: .environment)
        payload.title = title
        payload.setText("project", params.project ?? "")
        payload.setText("stage", params.stage ?? "")
        if let variables = params.variables, !variables.isEmpty { payload.variables = try Self.checked(variables) }
        return (vault.id, payload)
    }

    // MARK: Any item

    /// Keys `item_create` and `item_edit` accept for a type: its built-in fields, plus notes.
    public static func editableKeys(_ type: ItemType) -> [String] { type.fields.map(\.key) + ["notes"] }

    private func editableVault(_ id: String) throws(Control.Failure) -> VaultInfo {
        guard let vault = vaults.first(where: { $0.id == id }) else { throw Control.Failure(.notFound, "No vault \(id).") }
        guard vault.canEdit else { throw Control.Failure(.readOnly, "You can't change items in “\(vault.name)”.") }
        return vault
    }

    private static func apply(_ fields: [String: String]?, urls: [String]?, to payload: inout ItemPayload) throws(Control.Failure) {
        let type = payload.type
        let allowed = Set(editableKeys(type))
        for (key, value) in fields ?? [:] {
            guard allowed.contains(key) else {
                throw Control.Failure(.invalid, "\(type.label) items have no field “\(key)”. Fields: \(editableKeys(type).joined(separator: ", ")).")
            }
            if let spec = type.fields.first(where: { $0.key == key }), spec.kind == .totp, !value.isEmpty,
               let problem = OneTimeCode.problem(value) {
                throw Control.Failure(.invalid, problem)
            }
            payload.setText(key, value)
        }
        if let urls {
            guard type == .login || urls.isEmpty else { throw Control.Failure(.invalid, "Only Login items have websites.") }
            payload.urls = urls.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if type == .sshKey, fields?["public_key"] != nil {
            payload.setText("key_type", SSHKeys.keyType(payload.text("public_key")) ?? "")
        }
    }

    /// A new item, ready to save in the vault returned.
    public func itemCreate(_ params: Control.Params) throws(Control.Failure) -> (vaultID: String, payload: ItemPayload) {
        guard let wire = params.type?.lowercased(), !wire.isEmpty else {
            throw Control.Failure(.invalid, "Give a --type. Types: \(ItemType.creatable.map(\.wire).joined(separator: ", ")).")
        }
        let type = ItemType.creatable.first { $0.wire == wire || $0.label.lowercased() == wire }
        guard let type else {
            throw Control.Failure(.invalid, "Unknown type “\(wire)”. Types: \(ItemType.creatable.map(\.wire).joined(separator: ", ")).")
        }
        guard let title = params.title?.trimmingCharacters(in: .whitespaces), !title.isEmpty else {
            throw Control.Failure(.invalid, "Give the item a --title.")
        }
        let vault: VaultInfo
        if let name = params.vault { vault = try self.vault(name) } else {
            guard let first = vaults.first(where: \.canEdit) else { throw Control.Failure(.readOnly, "There's no vault you can add to.") }
            vault = first
        }
        _ = try editableVault(vault.id)
        if items.contains(where: { $0.vaultID == vault.id && $0.payload.title.compare(title, options: .caseInsensitive) == .orderedSame }) {
            throw Control.Failure(.invalid, "“\(vault.name)” already has an item named “\(title)”.")
        }
        var payload = ItemPayload(type: type)
        payload.title = title
        try Self.apply(params.fields, urls: params.urls, to: &payload)
        return (vault.id, payload)
    }

    /// The item with these changes, ready to save.
    public func itemEdit(_ params: Control.Params) throws(Control.Failure) -> (existing: Item, payload: ItemPayload) {
        guard let name = params.item else { throw Control.Failure(.invalid, "Name an item.") }
        let item = try self.item(vault: params.vault, item: name)
        let vault = try editableVault(item.vaultID)
        var payload = item.payload
        if let title = params.title?.trimmingCharacters(in: .whitespaces) {
            guard !title.isEmpty else { throw Control.Failure(.invalid, "A title can't be empty.") }
            if items.contains(where: { $0.id != item.id && $0.vaultID == vault.id
                && $0.payload.title.compare(title, options: .caseInsensitive) == .orderedSame }) {
                throw Control.Failure(.invalid, "“\(vault.name)” already has an item named “\(title)”.")
            }
            payload.title = title
        }
        try Self.apply(params.fields, urls: params.urls, to: &payload)
        guard payload != item.payload else { throw Control.Failure(.invalid, "Nothing to change.") }
        return (item, payload)
    }

    /// The item to delete, if it may be.
    public func itemDelete(_ params: Control.Params) throws(Control.Failure) -> Item {
        guard let name = params.item else { throw Control.Failure(.invalid, "Name an item.") }
        let item = try self.item(vault: params.vault, item: name)
        _ = try editableVault(item.vaultID)
        return item
    }

    public func rowOf(_ item: Item) -> Control.ItemRow { row(item) }

    public var sshKeys: [Control.SSHKeyRow] {
        items.filter { $0.payload.type == .sshKey }.compactMap { item in
            let key = item.payload.text("public_key").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let fingerprint = SSHKeys.fingerprint(key) else { return nil }
            return Control.SSHKeyRow(row: row(item), publicKey: key, fingerprint: fingerprint, keyType: SSHKeys.describe(key) ?? "")
        }
        .sorted { ($0.row.vault, $0.row.title.lowercased()) < ($1.row.vault, $1.row.title.lowercased()) }
    }
}
