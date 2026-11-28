import SwiftUI
import PassCore

/// Create or edit any protocol item type using FormPage cards (no system Form).
struct ItemEditView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let item: Item?
    let kind: ItemType
    var defaultVault: String?
    var onSaved: (Item) -> Void = { _ in }

    @State private var title: String
    @State private var values: [String: String]
    @State private var urls: [String]
    @State private var notes: String
    @State private var favorite: Bool
    @State private var customFields: [CustomField]
    @State private var variables: [EditableVariable]
    @State private var vaultID = ""
    @State private var showPasswordKeys: Set<String> = []
    @State private var generatorKey: String?
    @State private var showingGenerator = false
    @State private var confirmingDelete = false
    @State private var working = false
    @State private var error: String?
    @State private var addingSection = false
    @State private var newSectionName = ""
    // SSH keys: the public key filled in from the private key, so it follows later edits until the user changes it
    @State private var autoPublicKey = ""
    @State private var generatingKey = false
    @State private var confirmingReplaceKey = false
    @State private var importingKey = false
    @State private var keptFiles: [Attachment]
    @State private var newFiles: [PassStore.NewFile] = []
    @State private var pickingFiles = false
    /// The field a QR scan fills: a built-in key, or a custom field's id prefixed with "field:".
    @State private var scanTarget: String?

    /// - Parameter codeLink: an otpauth:// link to start a new item with (its issuer and account fill the title and fields).
    init(item: Item?, kind: ItemType, defaultVault: String?, codeLink: String? = nil, onSaved: @escaping (Item) -> Void = { _ in }) {
        self.item = item
        self.kind = kind
        self.defaultVault = defaultVault
        self.onSaved = onSaved
        let payload = item?.payload ?? ItemPayload(type: kind)
        _keptFiles = State(initialValue: payload.attachments)
        let fieldType = ItemType.of(payload.typeWire.isEmpty ? kind.wire : payload.typeWire)
        var initial: [String: String] = [:]
        for spec in fieldType.fields {
            initial[spec.key] = payload.text(spec.key)
        }
        var title = payload.title
        if let codeLink, item == nil {
            let label = OneTimeCode.label(of: codeLink)
            initial["totp"] = codeLink
            if fieldType.fields.contains(where: { $0.key == "issuer" }) { initial["issuer"] = label.issuer }
            if fieldType.fields.contains(where: { $0.key == "username" }) { initial["username"] = label.account }
            if title.isEmpty { title = label.issuer }
        }
        _title = State(initialValue: title)
        _values = State(initialValue: initial)
        _urls = State(initialValue: payload.urls.isEmpty ? [""] : payload.urls)
        _notes = State(initialValue: payload.notes)
        _favorite = State(initialValue: payload.favorite)
        _customFields = State(initialValue: payload.customFields)
        _variables = State(initialValue: EditableVariable.list(payload.variables))
    }

    private var editableVaults: [VaultInfo] { store.vaults.filter(\.canEdit) }
    private var editType: ItemType {
        let wire = item?.payload.typeWire ?? kind.wire
        return ItemType.of(wire.isEmpty ? kind.wire : wire)
    }

    private var sectionNames: [String] {
        var seen: [String] = [""]
        for field in customFields where !field.section.isEmpty && !seen.contains(field.section) {
            seen.append(field.section)
        }
        return seen
    }

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: 0) {
            HStack {
                RoundAction(symbol: "xmark", label: "Cancel", bordered: true) { dismiss() }
                    .disabled(working)
                Text(working && !newFiles.isEmpty ? "Uploading…" : item == nil ? "New \(kind.label)" : "Edit")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(p.text)
                    .frame(maxWidth: .infinity)
                if working {
                    ProgressView().frame(width: ControlSize.medium, height: ControlSize.medium)
                } else {
                    RoundAction(symbol: "checkmark", label: "Save", filled: true, action: save)
                        .disabled(cannotSave)
                        .opacity(cannotSave ? 0.4 : 1)
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 64)

            ScrollView {
                VStack(spacing: Space.lg) {
                    FormCard {
                        HStack(spacing: 14) {
                            if editType == .login {
                                ServiceIcon(queries: urls + [title], size: 56) {
                                    ServiceMonogram(name: title.isEmpty ? "L" : title, size: 56)
                                }
                            } else {
                                TypeTile(type: editType == .other ? kind : editType, size: 56)
                            }
                            TextField(editType == .login ? "Title (e.g. GitHub)" : "Title", text: $title)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(p.text)
                        }
                        .padding(Space.lg)
                        Divider().padding(.leading, Space.lg)
                        Toggle(isOn: $favorite) {
                            Label("Favorite", systemImage: "star")
                        }
                        .tint(p.accent)
                        .padding(Space.lg)
                    }

                    if editType == .sshKey {
                        let hasKey = !(values["private_key"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        HStack(spacing: Space.sm) {
                            SecondaryButton(title: hasKey ? "New Key" : "Generate Key", symbol: "key.fill") {
                                if hasKey { confirmingReplaceKey = true } else { generatingKey = true }
                            }
                            SecondaryButton(title: "Import File", symbol: "doc.badge.plus") { importingKey = true }
                        }
                    }

                    if !editType.fields.isEmpty {
                        formSection(editType.label) {
                            ForEach(Array(editType.fields.enumerated()), id: \.element.key) { index, spec in
                                if index > 0 { Divider().padding(.leading, Space.lg) }
                                builtinRow(spec)
                            }
                        }
                    }

                    if editType == .environment {
                        formSection("Variables") {
                            ForEach($variables) { $row in
                                if row.id != variables.first?.id { Divider().padding(.leading, Space.lg) }
                                VStack(spacing: 0) {
                                    FormRow(label: "Name", text: $row.variable.key, monospace: true) {
                                        RoundAction(symbol: row.variable.secret ? "lock.fill" : "lock.open",
                                                    label: row.variable.secret ? "Hidden. Show plainly" : "Shown plainly. Hide") {
                                            row.variable.secret.toggle()
                                        }
                                        RoundAction(symbol: "minus.circle", label: "Remove Variable") {
                                            variables.removeAll { $0.id == row.id }
                                        }
                                    }
                                    FormRow(label: "Value", text: $row.variable.value, secret: row.variable.secret, monospace: true)
                                }
                            }
                            if let problem = EnvironmentCheck.problem(variables) {
                                Text(problem).font(.footnote).foregroundStyle(.red)
                                    .padding(.horizontal, Space.lg).padding(.bottom, Space.sm)
                            }
                            FormAddRow(label: "Add Variable") {
                                variables.append(EditableVariable(variable: EnvVariable(key: "", value: "", secret: true)))
                            }
                        }
                    }

                    if editType == .login {
                        formSection("Websites") {
                            ForEach(urls.indices, id: \.self) { i in
                                if i > 0 { Divider().padding(.leading, Space.lg) }
                                FormRow(label: "Website", text: $urls[i], keyboard: .URL)
                            }
                            FormAddRow(label: "Add Website") { urls.append("") }
                        }
                    }

                    ForEach(sectionNames, id: \.self) { section in
                        formSection(section.isEmpty ? "Custom Fields" : section) {
                            let indices = customFields.indices.filter { customFields[$0].section == section }
                            ForEach(Array(indices.enumerated()), id: \.element) { offset, i in
                                if offset > 0 { Divider().padding(.leading, Space.lg) }
                                customRow(i)
                            }
                            Menu {
                                ForEach(FieldKind.custom, id: \.self) { fieldKind in
                                    Button(fieldKind.label, systemImage: fieldKind.symbol) {
                                        customFields.append(CustomField.new(kind: fieldKind, section: section))
                                    }
                                }
                            } label: {
                                HStack(spacing: Space.md) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(p.onAccent)
                                        .frame(width: 28, height: 28)
                                        .background(p.accent, in: Circle())
                                    Text("Add Field")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(p.text)
                                    Spacer()
                                }
                                .padding(.horizontal, Space.lg)
                                .padding(.vertical, Space.md)
                            }
                        }
                    }

                    FormAddRow(label: "Add Section") {
                        addingSection = true
                        newSectionName = ""
                    }
                    .passCard(radius: Radius.medium)

                    formSection("Notes") {
                        FormRow(label: "Notes", text: $notes, multiline: true)
                    }

                    formSection("Files") {
                        ForEach(keptFiles) { file in
                            AttachmentRow(name: file.name, mime: file.mime, detail: formatBytes(file.size)) {
                                removeButton(file.name) { keptFiles.removeAll { $0.id == file.id } }
                            }
                        }
                        ForEach(newFiles) { file in
                            AttachmentRow(name: file.name, mime: file.mime, detail: "\(formatBytes(file.data.count)) · new") {
                                removeButton(file.name) { newFiles.removeAll { $0.id == file.id } }
                            }
                        }
                        FormAddRow(label: "Add Files") { pickingFiles = true }
                            .disabled(working)
                            .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item],
                                          allowsMultipleSelection: true) { result in
                                addFiles(result)
                            }
                    }

                    if item == nil, editableVaults.count > 1 {
                        formSection("Vault") {
                            Picker("Save in", selection: $vaultID) {
                                ForEach(editableVaults) { Text($0.name).tag($0.id) }
                            }
                            .pickerStyle(.menu)
                            .tint(p.accentText)
                            .padding(Space.lg)
                        }
                    }

                    if let error { ErrorText(message: error) }

                    if item != nil {
                        Button(role: .destructive) { confirmingDelete = true } label: {
                            Label("Delete Item", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, Space.md)
                        }
                        .passCard(radius: Radius.medium)
                    }
                }
                .padding(Space.lg)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background { Backdrop() }
        .sheet(isPresented: Binding(get: { scanTarget != nil }, set: { if !$0 { scanTarget = nil } })) {
            if let target = scanTarget {
                QRScanSheet { link in scanned(link, into: target) }
            }
        }
        .sheet(isPresented: $showingGenerator) {
            GeneratorView { password in
                if let key = generatorKey {
                    values[key] = password
                    showPasswordKeys.insert(key)
                }
            }
        }
        .sheet(isPresented: $generatingKey) {
            GenerateSSHKeySheet(defaultComment: title.trimmingCharacters(in: .whitespaces)) { pair in
                values["private_key"] = pair.privateKey
                values["public_key"] = pair.publicKey
                values["passphrase"] = ""
                autoPublicKey = pair.publicKey
            }
        }
        .fileImporter(isPresented: $importingKey, allowedContentTypes: [.data, .text]) { result in
            do {
                setPrivateKey(try readSSHKeyFile(try result.get()))
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
        .confirmationDialog("Replace this key?", isPresented: $confirmingReplaceKey, titleVisibility: .visible) {
            Button("Replace", role: .destructive) { generatingKey = true }
        } message: {
            Text("The new key gets a new public key. Servers that trust the old one won't accept it until you add the new one.")
        }
        .alert("New Section", isPresented: $addingSection) {
            TextField("Section name", text: $newSectionName)
            Button("Cancel", role: .cancel) {}
            Button("Add") {
                let name = newSectionName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                customFields.append(CustomField.new(kind: .text, section: name))
            }
        } message: {
            Text("Fields you add will appear under this heading.")
        }
        .confirmationDialog("Delete \(displayTitle)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: delete)
        } message: {
            Text("It's removed from every device that can see this vault.")
        }
        .onAppear {
            vaultID = item?.vaultID ?? defaultVault.flatMap { id in editableVaults.first { $0.id == id }?.id }
                ?? editableVaults.first?.id ?? ""
        }
        .tint(p.accentText)
    }

    private var cannotSave: Bool {
        title.trimmingCharacters(in: .whitespaces).isEmpty
            && urls.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
            && values.values.allSatisfy(\.isEmpty)
            && notes.isEmpty
    }

    private var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { return t }
        return ItemPayload.host(urls.first ?? "") ?? kind.label
    }

    @ViewBuilder
    private func formSection(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        let p = PassColors.current(scheme)
        VStack(alignment: .leading, spacing: Space.sm) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(p.muted)
                .padding(.leading, Space.lg)
            FormCard { content() }
        }
    }

    @ViewBuilder
    private func builtinRow(_ spec: FieldSpec) -> some View {
        let isPrivateKey = editType == .sshKey && spec.key == "private_key"
        let binding = Binding(
            get: { values[spec.key] ?? "" },
            set: { if isPrivateKey { setPrivateKey($0) } else { values[spec.key] = $0 } }
        )
        switch spec.kind {
        case .concealed, .concealedMultiline:
            FormRow(label: spec.label, text: binding, secret: true, multiline: spec.kind == .concealedMultiline, monospace: true) {
                // An SSH key's passphrase is the one its file already has, so it isn't generated
                if spec.kind == .concealed, spec.key != "passphrase" {
                    RoundAction(symbol: "dice", label: "Generate") {
                        generatorKey = spec.key
                        showingGenerator = true
                    }
                }
            }
            if spec.kind == .concealed, !(values[spec.key] ?? "").isEmpty {
                StrengthMeter(password: values[spec.key] ?? "")
                    .padding(.horizontal, Space.lg)
                    .padding(.bottom, Space.md)
            }
        case .totp:
            FormRow(label: spec.label, text: binding, monospace: true) {
                RoundAction(symbol: "qrcode.viewfinder", label: "Scan QR Code") { scanTarget = spec.key }
            }
            if let problem = OneTimeCode.problem(values[spec.key] ?? "") {
                Text(problem)
                    .font(.footnote).foregroundStyle(Danger)
                    .padding(.horizontal, Space.lg)
                    .padding(.bottom, Space.sm)
            }
        case .multiline:
            FormRow(label: spec.label, text: binding, multiline: true, monospace: spec.key == "public_key")
            if editType == .sshKey, spec.key == "public_key" {
                SSHKeyStatusLine(status: SSHKeyStatus(privateKey: values["private_key"] ?? "", publicKey: values["public_key"] ?? ""))
            }
        case .monthYear:
            MonthYearPicker(label: spec.label, value: binding)
                .padding(.horizontal, Space.lg)
                .padding(.vertical, Space.md)
        case .email:
            FormRow(label: spec.label, text: binding, keyboard: .emailAddress)
        case .url:
            FormRow(label: spec.label, text: binding, keyboard: .URL)
        case .phone:
            FormRow(label: spec.label, text: binding, keyboard: .phonePad)
        case .number:
            FormRow(label: spec.label, text: binding, monospace: true, keyboard: .numberPad)
        case .date:
            FormRow(label: spec.label, text: binding)
        case .text:
            FormRow(label: spec.label, text: binding)
        }
    }

    @ViewBuilder
    private func customRow(_ index: Int) -> some View {
        let kind = customFields[index].kind
        VStack(alignment: .leading, spacing: 0) {
            FormRow(label: "Label", text: Binding(
                get: { customFields[index].label },
                set: { customFields[index].label = $0 }
            ))
            Divider().padding(.leading, Space.lg)
            switch kind {
            case .concealed, .concealedMultiline:
                FormRow(label: "Value", text: Binding(
                    get: { customFields[index].value },
                    set: { customFields[index].value = $0 }
                ), secret: true, multiline: kind == .concealedMultiline, monospace: true)
            case .monthYear:
                MonthYearPicker(label: "Value", value: Binding(
                    get: { customFields[index].value },
                    set: { customFields[index].value = $0 }
                ))
                .padding(.horizontal, Space.lg)
                .padding(.vertical, Space.md)
            case .multiline:
                FormRow(label: "Value", text: Binding(
                    get: { customFields[index].value },
                    set: { customFields[index].value = $0 }
                ), multiline: true)
            case .totp:
                let id = customFields[index].id
                FormRow(label: "Value", text: Binding(
                    get: { customFields[index].value },
                    set: { customFields[index].value = $0 }
                ), monospace: true) {
                    RoundAction(symbol: "qrcode.viewfinder", label: "Scan QR Code") { scanTarget = "field:" + id }
                }
                if let problem = OneTimeCode.problem(customFields[index].value) {
                    Text(problem).font(.footnote).foregroundStyle(Danger)
                        .padding(.horizontal, Space.lg).padding(.bottom, Space.sm)
                }
            default:
                FormRow(label: "Value", text: Binding(
                    get: { customFields[index].value },
                    set: { customFields[index].value = $0 }
                ))
            }
            Button("Remove", role: .destructive) {
                customFields.remove(at: index)
            }
            .font(.caption)
            .padding(.horizontal, Space.lg)
            .padding(.bottom, Space.md)
        }
    }

    /// A scanned otpauth:// link goes into the field that asked for it; empty title, issuer and account come from its label.
    private func scanned(_ link: String, into target: String) {
        if target.hasPrefix("field:") {
            let id = String(target.dropFirst(6))
            if let i = customFields.firstIndex(where: { $0.id == id }) { customFields[i].value = link }
        } else {
            values[target] = link
        }
        let label = OneTimeCode.label(of: link)
        if title.trimmingCharacters(in: .whitespaces).isEmpty, !label.issuer.isEmpty { title = label.issuer }
        if editType.fields.contains(where: { $0.key == "issuer" }), (values["issuer"] ?? "").isEmpty { values["issuer"] = label.issuer }
        if editType.fields.contains(where: { $0.key == "username" }), (values["username"] ?? "").isEmpty, !label.account.isEmpty {
            values["username"] = label.account
        }
    }

    /// A new private key text: fill in the public key from it unless the user typed their own.
    private func setPrivateKey(_ input: String) {
        let text = SSHKeys.normalize(input)
        values["private_key"] = text
        guard let derived = try? SSHKeys.parse(text).publicKey else { return }
        let current = values["public_key"] ?? ""
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || current == autoPublicKey {
            values["public_key"] = derived
            autoPublicKey = derived
        }
    }

    private func removeButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill").font(.title3).foregroundStyle(.red)
        }
        .buttonStyle(.plain)
        .disabled(working)
        .accessibilityLabel("Remove \(name)")
    }

    private func addFiles(_ result: Result<[URL], Error>) {
        do {
            let room = 50 - keptFiles.count - newFiles.count
            let urls = try result.get()
            if urls.count > room { throw PassStore.Failure.message("An item can have up to 50 files.") }
            for url in urls { newFiles.append(try readPickedFile(url)) }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        let codes = editType.fields.filter { $0.kind == .totp }.map { values[$0.key] ?? "" }
            + customFields.filter { $0.kind == .totp }.map(\.value)
        if let problem = codes.lazy.compactMap(OneTimeCode.problem).first {
            error = problem
            return
        }
        if editType == .environment, let problem = EnvironmentCheck.problem(variables) {
            error = problem
            return
        }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let base = item?.payload ?? ItemPayload(type: kind)
                var values = values
                // An SSH key's type is kept for display, read from its public key
                if editType == .sshKey { values["key_type"] = SSHKeys.keyType(values["public_key"] ?? "") ?? "" }
                var payload = base.edited(
                    title: title,
                    values: values,
                    urls: editType == .login ? urls : [],
                    notes: notes,
                    favorite: favorite,
                    customFields: customFields
                )
                if editType == .environment { payload.variables = EnvironmentCheck.cleaned(variables) }
                let removed = (item?.payload.attachments ?? []).filter { old in !keptFiles.contains { $0.id == old.id } }
                let saved = try await store.save(payload, existing: item, vaultID: vaultID, newFiles: newFiles, removed: removed)
                onSaved(saved)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func delete() {
        guard let item else { return }
        working = true
        Task {
            defer { working = false }
            do { try await store.delete(item); dismiss() } catch { self.error = error.localizedDescription }
        }
    }
}

/// Month & year stored as "YYYY-MM".
struct MonthYearPicker: View {
    let label: String
    @Binding var value: String
    @Environment(\.colorScheme) private var scheme

    private var date: Binding<Date> {
        Binding(
            get: {
                let parts = value.split(separator: "-")
                if parts.count == 2, let y = Int(parts[0]), let m = Int(parts[1]) {
                    return Calendar.current.date(from: DateComponents(year: y, month: m, day: 1)) ?? .now
                }
                return .now
            },
            set: {
                let comps = Calendar.current.dateComponents([.year, .month], from: $0)
                if let y = comps.year, let m = comps.month {
                    value = String(format: "%04d-%02d", y, m)
                }
            }
        )
    }

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(p.muted)
            DatePicker("", selection: date, displayedComponents: [.date])
                .labelsHidden()
                .tint(p.accentText)
        }
        .onAppear {
            if value.isEmpty {
                let comps = Calendar.current.dateComponents([.year, .month], from: .now)
                if let y = comps.year, let m = comps.month {
                    value = String(format: "%04d-%02d", y, m)
                }
            }
        }
    }
}

/// Password generator as a tab or sheet picker.
struct GeneratorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.navClearance) private var clearance
    var embedded = false
    var onUse: ((String) -> Void)?
    @AppStorage("generator.length") private var length = 20.0
    @AppStorage("generator.symbols") private var symbols = true
    @AppStorage("generator.digits") private var digits = true
    @AppStorage("generator.uppercase") private var uppercase = true
    @AppStorage("generator.avoidAmbiguous") private var avoidAmbiguous = true
    @State private var password = ""
    @State private var copied = false

    private var generator: PasswordGenerator {
        PasswordGenerator(length: Int(length), uppercase: uppercase, lowercase: true, digits: digits, symbols: symbols,
                          avoidAmbiguous: avoidAmbiguous)
    }

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: 0) {
            HStack {
                if !embedded || onUse != nil {
                    RoundAction(symbol: "xmark", label: "Close", bordered: true) { dismiss() }
                }
                VStack(spacing: 2) {
                    Text("Generator").font(.title3.weight(.semibold)).foregroundStyle(p.text)
                    Text(onUse != nil ? "Fill a field" : "Strong, unique secrets")
                        .font(.caption).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity)
                if !embedded || onUse != nil {
                    Color.clear.frame(width: ControlSize.medium, height: ControlSize.medium)
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 64)

            ScrollView {
                VStack(spacing: Space.lg) {
                    VStack(spacing: Space.lg) {
                        Text(password)
                            .font(.system(.title3, design: .monospaced).weight(.semibold))
                            .foregroundStyle(p.text)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                            .padding(.horizontal, Space.xl)
                            .padding(.top, Space.xl)
                            .contentTransition(.numericText())
                        VStack(spacing: Space.sm) {
                            StrengthMeter(password: password)
                            Text("\(Int(generator.entropy)) bits of entropy")
                                .font(.caption).foregroundStyle(p.muted)
                        }
                        .padding(.horizontal, Space.xl)
                        HStack(spacing: Space.sm) {
                            SecondaryButton(title: "Regenerate", symbol: "arrow.clockwise", action: regenerate)
                            SecondaryButton(title: copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc") {
                                Clipboard.copy(password)
                                copied = true
                            }
                        }
                        .padding([.horizontal, .bottom], Space.md)
                    }
                    .passCard(radius: Radius.large)

                    if let onUse {
                        PrimaryButton(title: "Use This Password") {
                            onUse(password)
                            dismiss()
                        }
                    }

                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("Options")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(p.muted)
                            .padding(.leading, Space.lg)
                        FormCard {
                            VStack(spacing: Space.md) {
                                HStack {
                                    Text("Length").foregroundStyle(p.text)
                                    Spacer()
                                    RoundAction(symbol: "minus", label: "Shorter", bordered: true) {
                                        length = max(8, length - 1)
                                    }
                                    Text("\(Int(length))")
                                        .font(.title3.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(p.accentText)
                                        .frame(width: 36)
                                    RoundAction(symbol: "plus", label: "Longer", bordered: true) {
                                        length = min(64, length + 1)
                                    }
                                }
                                Slider(value: $length, in: 8...64, step: 1).tint(p.accent)
                                Toggle("Uppercase", isOn: $uppercase).tint(p.accent)
                                Toggle("Numbers", isOn: $digits).tint(p.accent)
                                Toggle("Symbols", isOn: $symbols).tint(p.accent)
                                Toggle("Avoid look-alikes (0 O 1 l I)", isOn: $avoidAmbiguous).tint(p.accent)
                            }
                            .padding(Space.lg)
                            .foregroundStyle(p.text)
                        }
                    }
                }
                .padding(.horizontal, Space.lg)
                .padding(.bottom, clearance + Space.xxl)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
        .background { if !embedded || onUse != nil { Backdrop() } }
        .onAppear(perform: regenerate)
        .onChange(of: generator) { regenerate() }
    }

    private func regenerate() {
        withAnimation(.snappy) { password = generator.generate() }
        copied = false
    }
}
