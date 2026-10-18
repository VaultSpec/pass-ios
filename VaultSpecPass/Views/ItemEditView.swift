import SwiftUI

/// Create or edit a login or secure note. Fields this version doesn't know about are kept.
struct ItemEditView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let item: Item?
    let kind: ItemPayload.Kind
    var defaultVault: String?
    var onSaved: (Item) -> Void = { _ in }

    @State private var payload: ItemPayload
    @State private var urlText = ""
    @State private var vaultID = ""
    @State private var showPassword = false
    @State private var showingGenerator = false
    @State private var confirmingDelete = false
    @State private var working = false
    @State private var error: String?

    init(item: Item?, kind: ItemPayload.Kind, defaultVault: String?, onSaved: @escaping (Item) -> Void = { _ in }) {
        self.item = item
        self.kind = kind
        self.defaultVault = defaultVault
        self.onSaved = onSaved
        let payload = item?.payload ?? ItemPayload(kind: kind)
        _payload = State(initialValue: payload)
        _urlText = State(initialValue: payload.urls.joined(separator: "\n"))
    }

    private var editableVaults: [VaultInfo] { store.vaults.filter(\.canEdit) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(kind == .login ? "Title (e.g. GitHub)" : "Title", text: $payload.title)
                    Toggle("Favorite", systemImage: "star", isOn: $payload.favorite)
                }

                if kind == .login {
                    Section("Sign-in") {
                        TextField("Username or email", text: $payload.username)
                            .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        HStack {
                            Group {
                                if showPassword {
                                    TextField("Password", text: $payload.password).font(.body.monospaced())
                                } else {
                                    SecureField("Password", text: $payload.password)
                                }
                            }
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button(showPassword ? "Hide" : "Show", systemImage: showPassword ? "eye.slash" : "eye") {
                                showPassword.toggle()
                            }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                        if !payload.password.isEmpty { StrengthMeter(password: payload.password) }
                        Button("Generate Password", systemImage: "dice") { showingGenerator = true }
                    }
                    Section {
                        TextField("Website address", text: $urlText, axis: .vertical)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .lineLimit(1...4)
                    } header: { Text("Websites") } footer: { Text("One per line.") }
                    Section {
                        TextField("Setup key or otpauth:// link", text: $payload.totp)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().font(.body.monospaced())
                        if !payload.totp.isEmpty, OneTimeCode(payload.totp) == nil {
                            Text("That isn't a valid setup key.").font(.footnote).foregroundStyle(.red)
                        }
                    } header: { Text("One-Time Code") } footer: {
                        Text("Optional. VaultSpec Pass then shows the two-factor code next to the password.")
                    }
                }

                Section("Notes") {
                    TextField("Notes", text: $payload.notes, axis: .vertical).lineLimit(3...12)
                }

                if item == nil, editableVaults.count > 1 {
                    Section("Vault") {
                        Picker("Save in", selection: $vaultID) {
                            ForEach(editableVaults) { Text($0.name).tag($0.id) }
                        }
                    }
                }

                if let error {
                    Section { ErrorText(message: error) }
                }

                if item != nil {
                    Section {
                        Button("Delete Item", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle(item == nil ? (kind == .login ? "New Login" : "New Secure Note") : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Save", systemImage: "checkmark", action: save)
                            .buttonStyle(.glassProminent)
                            .disabled(payload.title.trimmingCharacters(in: .whitespaces).isEmpty && urlText.isEmpty)
                    }
                }
            }
            .sheet(isPresented: $showingGenerator) {
                GeneratorView { payload.password = $0; showPassword = true }
            }
            .confirmationDialog("Delete \(payload.displayTitle)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: delete)
            } message: {
                Text("It's removed from every device that can see this vault.")
            }
            .onAppear {
                vaultID = item?.vaultID ?? defaultVault.flatMap { id in editableVaults.first { $0.id == id }?.id }
                    ?? editableVaults.first?.id ?? ""
            }
        }
    }

    private func save() {
        payload.urls = urlText.split(whereSeparator: \.isNewline).map(String.init)
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let saved = try await store.save(payload, existing: item, vaultID: vaultID)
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

/// Password generator. With `onUse`, a "Use Password" button hands the result back.
struct GeneratorView: View {
    @Environment(\.dismiss) private var dismiss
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
        NavigationStack {
            Form {
                Section {
                    Text(password)
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .multilineTextAlignment(.center)
                        .contentTransition(.numericText())
                    StrengthMeter(password: password)
                    HStack {
                        Button("Regenerate", systemImage: "arrow.clockwise", action: regenerate)
                        Spacer()
                        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                            Clipboard.copy(password)
                            copied = true
                        }
                    }
                    .buttonStyle(.borderless)
                } footer: {
                    Text("\(Int(generator.entropy)) bits of entropy.")
                }
                Section("Options") {
                    LabeledContent("Length") {
                        HStack {
                            Slider(value: $length, in: 8...64, step: 1)
                            Text("\(Int(length))").monospacedDigit().frame(width: 30)
                        }
                    }
                    Toggle("Uppercase", isOn: $uppercase)
                    Toggle("Numbers", isOn: $digits)
                    Toggle("Symbols", isOn: $symbols)
                    Toggle("Avoid look-alikes (0 O 1 l I)", isOn: $avoidAmbiguous)
                }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle("Generator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                if let onUse {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Use Password", systemImage: "checkmark") { onUse(password); dismiss() }
                            .buttonStyle(.glassProminent)
                    }
                }
            }
            .onAppear(perform: regenerate)
            .onChange(of: generator) { regenerate() }
        }
    }

    private func regenerate() {
        withAnimation(.snappy) { password = generator.generate() }
        copied = false
    }
}
