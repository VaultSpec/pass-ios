import SwiftUI
import QuickLook
import PassCore

/// The selected item: every field with copy and reveal, live one-time codes, websites, files and notes.
struct MacItemDetail: View {
    @Environment(PassStore.self) private var store
    let item: Item
    @Bindable var browser: Browser
    @State private var revealed: Set<String> = []
    @State private var preview: URL?
    @State private var opening: String?
    @State private var error: String?
    @State private var sharing: AgentGrant?

    private var vault: VaultInfo? { store.vaults.first { $0.id == item.vaultID } }
    private var canEdit: Bool { vault?.canEdit == true }

    var body: some View {
        let p = item.payload.promotingLegacyCardType()
        Form {
            Section {
                VStack(spacing: 10) {
                    ItemIcon(payload: p, size: 64)
                    Text(p.displayTitle)
                        .font(.pass(.title, weight: .bold))
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        Text(p.type.label)
                            .foregroundStyle(p.type.tint)
                        if let vault {
                            Text("·")
                            Label(vault.name, glyph: VaultIcon.glyph(vault.icon)).labelStyle(.titleAndIcon)
                        }
                    }
                    .font(.pass(.callout, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .overlay(alignment: .topTrailing) {
                    if canEdit {
                        Button { toggleFavorite() } label: {
                            Image(systemName: p.favorite ? "star.fill" : "star")
                                .font(.title3)
                                .foregroundStyle(p.favorite ? AnyShapeStyle(Favorite) : AnyShapeStyle(.secondary))
                        }
                        .buttonStyle(.borderless)
                        .help(p.favorite ? "Remove from Favorites" : "Add to Favorites")
                    }
                }
            }

            let fields = p.filledFields
            if !fields.isEmpty || !p.urls.isEmpty {
                Section {
                    ForEach(Array(fields.enumerated()), id: \.offset) { _, pair in
                        builtIn(pair.0, pair.1)
                    }
                    ForEach(Array(p.urls.enumerated()), id: \.offset) { index, url in
                        FieldRow(label: index == 0 ? "Website" : "Website \(index + 1)", value: url, browser: browser,
                                 secret: false, style: .website) {
                            if let link = websiteURL(url) {
                                Button { NSWorkspace.shared.open(link) } label: { Image(systemName: "arrow.up.forward.square") }
                                    .buttonStyle(.borderless)
                                    .help("Open in your browser")
                            }
                        }
                    }
                }
            }

            if p.type == .sshKey { sshSection(p) }
            if p.type == .environment {
                EnvVariablesSection(payload: p, vaultName: vault?.name ?? "", browser: browser, revealed: $revealed)
            }

            if !p.passkeys.isEmpty {
                Section {
                    ForEach(p.passkeys) { key in
                        LabeledContent {
                            Text(key.rpID).foregroundStyle(.secondary)
                        } label: {
                            Label(key.userDisplayName.isEmpty ? (key.userName.isEmpty ? "Passkey" : key.userName)
                                  : key.userDisplayName, systemImage: "person.badge.key")
                        }
                    }
                } header: {
                    FieldLabel(text: p.passkeys.count == 1 ? "Passkey" : "Passkeys", style: .passkey, glyph: 18)
                }
            }

            ForEach(Array(p.customSections.enumerated()), id: \.offset) { _, section in
                Section(section.0) {
                    ForEach(section.1) { custom in customRow(custom) }
                }
                .font(.pass(.body))
            }

            if !p.attachments.isEmpty {
                Section {
                    ForEach(p.attachments) { file in
                        LabeledContent {
                            HStack {
                                Text(formatBytes(file.size)).foregroundStyle(.secondary)
                                if opening == file.id { ProgressView().controlSize(.small) }
                                Button("Quick Look") { open(file) { preview = $0 } }
                                Button("Save…") { open(file) { save($0, name: file.name) } }
                            }
                        } label: {
                            Label(file.name, systemImage: "doc")
                        }
                    }
                } header: {
                    FieldLabel(text: "Files", style: .files, glyph: 18)
                }
            }

            if !p.notes.isEmpty {
                Section {
                    Text(p.notes).font(.pass(.body)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } header: {
                    FieldLabel(text: "Notes", style: .notes, glyph: 18)
                }
            }

            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .font(.pass(.body))
        .quickLookPreview($preview)
        .sheet(item: $sharing) { AgentGrantEditor(grant: $0).environment(store).environment(AppServices.shared.control) }
        .toolbar {
            if AppServices.shared.control.enabled {
                ToolbarItem {
                    Button("Agent Access", systemImage: "apple.terminal") {
                        let grants = AppServices.shared.control.agents.state.grants
                        sharing = grants.first { $0.itemID == item.id } ?? AgentGrant(vaultID: item.vaultID, itemID: item.id)
                    }
                    .help("Choose what coding agents can do with this item")
                }
            }
            if store.canShare(item) {
                ToolbarItem {
                    Button("Share", systemImage: "square.and.arrow.up") { browser.sharingItem = item }
                        .help("Send someone a link to this item")
                }
            }
            if canEdit {
                ToolbarItem {
                    Button("Edit") { browser.editing = .init(existing: item, type: p.type) }
                        .help("Edit (⌘E)")
                }
            }
        }
        .environment(\.revealAll, browser.revealAll)
        .environment(\.reportSecret) { store.report($0, item) }
        .onChange(of: browser.revealAll) { _, all in if all, !item.payload.filledFields.allSatisfy({ !$0.0.kind.secret }) { store.report(.viewed, item) } }
    }

    @ViewBuilder
    private func builtIn(_ spec: FieldSpec, _ value: String) -> some View {
        switch spec.kind {
        case .totp:
            CodeRow(label: spec.label, setup: value, browser: browser)
        case .concealed, .concealedMultiline:
            let display = spec.key == "number" ? ItemPayload.groupCardNumber(value) : value
            FieldRow(label: spec.label, value: value, display: display, browser: browser, secret: true,
                     monospaced: true, revealed: binding(spec.key), style: .of(key: spec.key, kind: spec.kind))
        default:
            FieldRow(label: spec.label, value: value, browser: browser, secret: false,
                     monospaced: spec.kind == .number, style: .of(key: spec.key, kind: spec.kind, value: value))
        }
    }

    @ViewBuilder
    private func customRow(_ custom: CustomField) -> some View {
        switch custom.kind {
        case .totp:
            CodeRow(label: custom.label, setup: custom.value, browser: browser)
        case .concealed, .concealedMultiline:
            FieldRow(label: custom.label, value: custom.value, browser: browser, secret: true, monospaced: true,
                     revealed: binding("custom:\(custom.id)"), style: .of(kind: custom.kind))
        default:
            FieldRow(label: custom.label, value: custom.value, browser: browser, secret: false, style: .of(kind: custom.kind))
        }
    }

    @ViewBuilder
    private func sshSection(_ p: ItemPayload) -> some View {
        let publicKey = p.text("public_key").trimmingCharacters(in: .whitespacesAndNewlines)
        if !publicKey.isEmpty {
            Section("Key") {
                if let info = SSHKeys.describe(publicKey) {
                    LabeledContent("Type", value: info)
                }
                if let fingerprint = SSHKeys.fingerprint(publicKey) {
                    FieldRow(label: "Fingerprint", value: fingerprint, browser: browser, secret: false, monospaced: true,
                             style: .secret)
                }
            }
        }
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { revealed.contains(key) },
                set: { if $0 { revealed.insert(key) } else { revealed.remove(key) } })
    }

    private func toggleFavorite() {
        var payload = item.payload
        payload.favorite.toggle()
        Task {
            do { _ = try await store.save(payload, existing: item, vaultID: item.vaultID) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func open(_ file: Attachment, then: @escaping (URL) -> Void) {
        guard opening == nil else { return }
        opening = file.id
        error = nil
        Task {
            defer { opening = nil }
            do { then(try await store.open(file, in: item)) } catch { self.error = error.localizedDescription }
        }
    }

    private func save(_ url: URL, name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: url, to: target)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

extension EnvironmentValues {
    /// Reveal every concealed field (Item ▸ Reveal Fields).
    @Entry var revealAll = false
    /// Says that a secret of the item on screen was shown or copied.
    @Entry var reportSecret: @MainActor (Reported) -> Void = { _ in }
}

/// A label and value; hover shows copy (and reveal for secrets). Double-click copies.
struct FieldRow<Accessory: View>: View {
    let label: String
    let value: String
    var display: String?
    let browser: Browser
    let secret: Bool
    var monospaced = false
    var revealed: Binding<Bool>?
    var style: FieldStyle = .text
    @ViewBuilder var accessory: () -> Accessory
    @State private var hovering = false
    @Environment(\.revealAll) private var revealAll
    @Environment(\.reportSecret) private var reportSecret

    init(label: String, value: String, display: String? = nil, browser: Browser, secret: Bool, monospaced: Bool = false,
         revealed: Binding<Bool>? = nil, style: FieldStyle = .text,
         @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.label = label; self.value = value; self.display = display; self.browser = browser; self.secret = secret
        self.monospaced = monospaced; self.revealed = revealed; self.style = style; self.accessory = accessory
    }

    private var shown: Bool { !secret || revealAll || revealed?.wrappedValue == true }

    var body: some View {
        StackedField(label: label, style: style) {
            Text(shown ? (display ?? value) : String(repeating: "•", count: min(14, max(8, value.count))))
                .font(shown && monospaced ? .body.monospaced() : .pass(.body))
                .textSelection(.enabled)
                .lineLimit(6)
                .privacySensitive(secret)
        } trailing: {
            HStack(spacing: 8) {
                accessory()
                if let revealed, secret {
                    Button { revealed.wrappedValue.toggle(); if revealed.wrappedValue { reportSecret(.viewed) } } label: {
                        Image(systemName: shown ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(shown ? "Conceal" : "Reveal")
                    .opacity(hovering || shown ? 1 : 0)
                }
                Button { copy() } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy \(label)")
                    .opacity(hovering ? 1 : 0)
            }
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { copy() }
        .accessibilityAction(named: "Copy") { copy() }
    }

    private func copy() {
        browser.copy(value, label: label, secret: secret)
        if secret || style == .code { reportSecret(.copied) }
    }
}

/// A live one-time code with its countdown.
private struct CodeRow: View {
    let label: String
    let setup: String
    let browser: Browser

    var body: some View {
        if let code = OneTimeCode(setup) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let current = code.code(at: context.date)
                FieldRow(label: label, value: current, display: OneTimeCode.formatted(current), browser: browser,
                         secret: false, monospaced: true, style: .code) {
                    CountdownRing(remaining: code.secondsRemaining(at: context.date), period: code.period, size: 22)
                }
            }
        } else {
            FieldRow(label: label, value: setup, browser: browser, secret: true, style: .code)
        }
    }
}
