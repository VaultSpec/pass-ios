import SwiftUI
import UniformTypeIdentifiers
import PassCore

/// Create or edit any item type in a sheet: the type's fields, websites, custom fields, files and notes.
struct MacItemEditor: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let request: Browser.EditRequest
    var onSaved: (Item) -> Void

    @State private var title: String
    @State private var values: [String: String]
    @State private var urls: [String]
    @State private var notes: String
    @State private var favorite: Bool
    @State private var customFields: [CustomField]
    @State private var vaultID: String
    @State private var keptFiles: [Attachment]
    @State private var newFiles: [PassStore.NewFile] = []
    @State private var pickingFiles = false
    @State private var working = false
    @State private var error: String?
    @State private var generatorFor: String?
    @State private var variables: [EditableVariable]

    init(request: Browser.EditRequest, onSaved: @escaping (Item) -> Void) {
        self.request = request
        self.onSaved = onSaved
        let payload = request.existing?.payload ?? ItemPayload(type: request.type)
        var initial: [String: String] = [:]
        for spec in Self.type(of: request).fields { initial[spec.key] = payload.text(spec.key) }
        _title = State(initialValue: payload.title)
        _values = State(initialValue: initial)
        _urls = State(initialValue: payload.urls.isEmpty ? [""] : payload.urls)
        _notes = State(initialValue: payload.notes)
        _favorite = State(initialValue: payload.favorite)
        _customFields = State(initialValue: payload.customFields)
        _keptFiles = State(initialValue: payload.attachments)
        _variables = State(initialValue: EditableVariable.list(payload.variables))
        _vaultID = State(initialValue: request.existing?.vaultID ?? request.vaultID ?? "")
    }

    private static func type(of request: Browser.EditRequest) -> ItemType {
        let wire = request.existing?.payload.typeWire ?? request.type.wire
        return ItemType.of(wire.isEmpty ? request.type.wire : wire)
    }

    private var editType: ItemType { Self.type(of: request) }
    private var editableVaults: [VaultInfo] { store.vaults.filter(\.canEdit) }
    private var isNew: Bool { request.existing == nil }

    private var codeProblem: String? {
        let codes = editType.fields.filter { $0.kind == .totp }.map { values[$0.key] ?? "" }
            + customFields.filter { $0.kind == .totp }.map(\.value)
        return codes.lazy.compactMap(OneTimeCode.problem).first
    }

    private var cannotSave: Bool {
        working || vaultID.isEmpty || codeProblem != nil || EnvironmentCheck.problem(variables) != nil
            || (title.trimmingCharacters(in: .whitespaces).isEmpty && values.values.allSatisfy(\.isEmpty)
                && urls.allSatisfy(\.isEmpty) && notes.isEmpty && EnvironmentCheck.cleaned(variables).isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 12) {
                        TypeTile(type: editType == .other ? request.type : editType, size: 36)
                        TextField("Title", text: $title, prompt: Text(editType == .login ? "e.g. GitHub" : editType.label))
                            .font(.title3)
                            .textFieldStyle(.plain)
                    }
                    if isNew && editableVaults.count > 1 {
                        Picker("Vault", selection: $vaultID) {
                            ForEach(editableVaults) { vault in
                                Label(vault.name, systemImage: VaultIcon.symbol(vault.icon)).tag(vault.id)
                            }
                        }
                    }
                }

                Section {
                    ForEach(editType.fields, id: \.key) { spec in field(spec) }
                    if let codeProblem { Text(codeProblem).foregroundStyle(.red).font(.callout) }
                }

                if editType == .environment {
                    EnvVariablesEditor(variables: $variables)
                }

                if editType == .login {
                    Section("Websites") {
                        ForEach(urls.indices, id: \.self) { index in
                            HStack {
                                TextField("Website", text: $urls[index], prompt: Text("example.com"))
                                    .labelsHidden()
                                    .textContentType(.URL)
                                if urls.count > 1 {
                                    Button { urls.remove(at: index) } label: { Image(systemName: "minus.circle") }
                                        .buttonStyle(.borderless)
                                        .help("Remove website")
                                }
                            }
                        }
                        Button("Add Website", systemImage: "plus") { urls.append("") }
                            .buttonStyle(.borderless)
                    }
                }

                Section("Custom Fields") {
                    ForEach($customFields) { $custom in
                        HStack(alignment: .firstTextBaseline) {
                            TextField("Label", text: $custom.label).frame(width: 140).labelsHidden()
                            if custom.kind.secret {
                                SecureField("Value", text: $custom.value).labelsHidden()
                            } else {
                                TextField("Value", text: $custom.value).labelsHidden()
                            }
                            Button { customFields.removeAll { $0.id == custom.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .help("Remove field")
                        }
                    }
                    Menu("Add Field", systemImage: "plus") {
                        ForEach(FieldKind.custom, id: \.self) { kind in
                            Button(kind.label) { customFields.append(.new(kind: kind)) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                Section("Files") {
                    ForEach(keptFiles) { file in
                        HStack {
                            Label(file.name, systemImage: "doc")
                            Spacer()
                            Text(formatBytes(file.size)).foregroundStyle(.secondary)
                            Button { keptFiles.removeAll { $0.id == file.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    ForEach(newFiles) { file in
                        HStack {
                            Label(file.name, systemImage: "doc.badge.plus")
                            Spacer()
                            Text(formatBytes(file.data.count)).foregroundStyle(.secondary)
                            Button { newFiles.removeAll { $0.id == file.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("Attach Files…", systemImage: "paperclip") { pickingFiles = true }
                        .buttonStyle(.borderless)
                }

                Section("Notes") {
                    TextEditor(text: $notes)
                        .font(.body)
                        .frame(minHeight: 80)
                        .scrollContentBackground(.hidden)
                }

                Section {
                    Toggle("Favorite", isOn: $favorite)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).lineLimit(2)
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(cannotSave)
            }
            .padding(14)
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 520, idealHeight: 680)
        .navigationTitle(isNew ? "New \(request.type.label)" : "Edit \(request.existing?.payload.displayTitle ?? "")")
        .onAppear {
            if vaultID.isEmpty || !editableVaults.contains(where: { $0.id == vaultID }) {
                vaultID = editableVaults.first?.id ?? ""
            }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { continue }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                newFiles.append(.init(name: url.lastPathComponent, mime: mime, data: data))
            }
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    @ViewBuilder
    private func field(_ spec: FieldSpec) -> some View {
        let text = binding(spec.key)
        switch spec.kind {
        case .concealed:
            HStack {
                RevealableField(label: spec.label, text: text)
                Button { generatorFor = spec.key } label: { Image(systemName: "wand.and.sparkles") }
                    .buttonStyle(.borderless)
                    .help("Generate a password")
                    .popover(isPresented: Binding(get: { generatorFor == spec.key },
                                                  set: { if !$0 { generatorFor = nil } })) {
                        GeneratorPopover { value in
                            values[spec.key] = value
                            generatorFor = nil
                        }
                    }
            }
            if spec.key == "password", !(values[spec.key] ?? "").isEmpty {
                StrengthMeter(password: values[spec.key] ?? "")
            }
        case .multiline, .concealedMultiline:
            VStack(alignment: .leading, spacing: 4) {
                Text(spec.label).foregroundStyle(.secondary)
                TextEditor(text: text)
                    .font(spec.key.contains("key") ? .body.monospaced() : .body)
                    .frame(minHeight: 70)
                    .scrollContentBackground(.hidden)
            }
        case .monthYear:
            TextField(spec.label, text: text, prompt: Text("YYYY-MM"))
        case .totp:
            TextField(spec.label, text: text, prompt: Text("Setup key or otpauth:// link"))
                .font(.body.monospaced())
        case .number:
            TextField(spec.label, text: text).font(.body.monospaced())
        case .email:
            TextField(spec.label, text: text).textContentType(.emailAddress)
        case .url:
            TextField(spec.label, text: text).textContentType(.URL)
        default:
            TextField(spec.label, text: text)
                .textContentType(spec.key == "username" ? .username : nil)
        }
    }

    private func save() {
        guard !cannotSave else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let base = request.existing?.payload ?? ItemPayload(type: request.type)
                var values = values
                if editType == .sshKey { values["key_type"] = SSHKeys.keyType(values["public_key"] ?? "") ?? "" }
                var payload = base.edited(title: title, values: values, urls: editType == .login ? urls : [],
                                          notes: notes, favorite: favorite, customFields: customFields)
                if editType == .environment { payload.variables = EnvironmentCheck.cleaned(variables) }
                let removed = (request.existing?.payload.attachments ?? []).filter { old in
                    !keptFiles.contains { $0.id == old.id }
                }
                let saved = try await store.save(payload, existing: request.existing, vaultID: vaultID,
                                                 newFiles: newFiles, removed: removed)
                onSaved(saved)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// A secure field with an eye button to show what's typed.
private struct RevealableField: View {
    let label: String
    @Binding var text: String
    @State private var shown = false

    var body: some View {
        HStack {
            Group {
                if shown {
                    TextField(label, text: $text).font(.body.monospaced())
                } else {
                    SecureField(label, text: $text)
                }
            }
            Button { shown.toggle() } label: { Image(systemName: shown ? "eye.slash" : "eye") }
                .buttonStyle(.borderless)
                .help(shown ? "Conceal" : "Reveal")
        }
    }
}

/// Random password options with a live preview.
struct GeneratorPopover: View {
    var use: (String) -> Void
    @AppStorage("mac.generator.length") private var length = 20.0
    @AppStorage("mac.generator.digits") private var digits = true
    @AppStorage("mac.generator.symbols") private var symbols = true
    @AppStorage("mac.generator.uppercase") private var uppercase = true
    @AppStorage("mac.generator.avoidAmbiguous") private var avoidAmbiguous = true
    @State private var value = ""

    private var generator: PasswordGenerator {
        PasswordGenerator(length: Int(length), uppercase: uppercase, lowercase: true, digits: digits, symbols: symbols,
                          avoidAmbiguous: avoidAmbiguous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(value)
                    .font(.system(.title3, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { value = generator.generate() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Generate another")
            }
            StrengthMeter(password: value)
            LabeledContent("Length: \(Int(length))") {
                Slider(value: $length, in: 8...64, step: 1).frame(width: 180)
            }
            Toggle("Uppercase letters", isOn: $uppercase)
            Toggle("Numbers", isOn: $digits)
            Toggle("Symbols", isOn: $symbols)
            Toggle("Avoid look-alike characters", isOn: $avoidAmbiguous)
            HStack {
                Text("\(Int(generator.entropy)) bits").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Use Password") { use(value) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { value = generator.generate() }
        .onChange(of: generator) { value = generator.generate() }
    }
}
