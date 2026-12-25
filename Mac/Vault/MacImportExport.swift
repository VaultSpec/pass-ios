import LocalAuthentication
import PassCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Import

/// File ▸ Import, or a file dropped on the main window: pick the app it came from, read the file here, and
/// encrypt its items into a vault. The file never leaves this Mac.
struct MacImportView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// A dropped file, if the import started with one.
    let dropped: ImportFile?
    /// The vault to show when done.
    var onFinished: (String) -> Void = { _ in }

    private enum Stage: Equatable { case choose, file, groups, importing, done }

    @State private var stage = Stage.choose
    @State private var source: ImportSource?
    @State private var formatID = ""
    @State private var file: ImportFile?
    @State private var destination = Self.newVault
    @State private var newVaultName = ""
    @State private var parsed: ImportResult?
    @State private var separate = true
    @State private var groupNames: [String: String] = [:]
    @State private var progress = (done: 0, total: 0, label: "")
    @State private var outcome = (imported: 0, failed: 0, vaults: 0, firstVault: "")
    @State private var error: String?
    @State private var picking = false
    @State private var dropTargeted = false
    /// The export password, when the file is a password-protected VaultSpec export.
    @State private var filePassword = ""
    @State private var decrypting = false

    private static let newVault = "\u{0}new"

    private var format: ImportFormat? { source?.formats.first { $0.id == formatID } ?? source?.formats.first }
    private var editableVaults: [VaultInfo] { store.vaults.filter(\.canEdit) }
    private var sealed: Bool { file.map { EncryptedExport.isEncrypted($0.data) } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            switch stage {
            case .choose: chooseSource
            case .file: fileStep
            case .groups: groupsStep
            case .importing: importingStep
            case .done: doneStep
            }
        }
        .padding(20)
        .frame(width: 600, height: 560, alignment: .top)
        .fileImporter(isPresented: $picking, allowedContentTypes: allowedTypes) { result in
            if case .success(let url) = result { load(url) }
        }
        .onAppear {
            guard let dropped else { return }
            if let match = ImportSources.detect(dropped) {
                pick(match.source, format: match.format.id)
                file = dropped
            } else {
                error = "Couldn’t tell which app “\(dropped.name)” came from. Choose it below."
                file = dropped
            }
        }
        .interactiveDismissDisabled(stage == .importing)
    }

    // MARK: Steps

    private var header: some View {
        HStack(spacing: 10) {
            if stage == .file || stage == .groups {
                Button { back() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless)
                    .help("Choose another app")
                    .accessibilityLabel("Back")
            }
            Text(stage == .done ? "Import Finished" : "Import").font(.passTitle(.title2))
            Spacer()
        }
    }

    private var chooseSource: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bring your passwords from another app. The file is read and encrypted on this Mac; it is never uploaded.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { errorLabel(error) }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 8)], spacing: 8) {
                    ForEach(ImportSources.all) { s in
                        Button { pick(s, format: nil) } label: {
                            HStack(spacing: 10) {
                                Monogram(source: s, size: 30)
                                Text(s.name).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(8)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Text("You can also drop an export file on the main window.").font(.pass(.callout)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    @ViewBuilder
    private var fileStep: some View {
        if let source, let format {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Monogram(source: source, size: 34)
                    Text(source.name).font(.passTitle(.title3))
                }
                if source.formats.count > 1 {
                    Picker("File format", selection: $formatID) {
                        ForEach(source.formats) { Text($0.label).tag($0.id) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: formatID) { if let file, !accepts(file) { self.file = nil }; error = nil }
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(format.steps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1)").font(.pass(.callout).monospacedDigit().weight(.semibold)).foregroundStyle(.secondary)
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                fileWell
                if sealed {
                    LabeledContent("Export password") {
                        SecureField("The password chosen when exporting", text: $filePassword)
                            .textFieldStyle(.roundedBorder).labelsHidden().frame(maxWidth: 260)
                            .onSubmit(read)
                    }
                    Text("This export is password-protected. It’s decrypted on this Mac.")
                        .font(.pass(.callout)).foregroundStyle(.secondary)
                }
                LabeledContent("Import into") {
                    Picker("Import into", selection: $destination) {
                        Text("New vault").tag(Self.newVault)
                        Divider()
                        ForEach(editableVaults) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }
                if destination == Self.newVault {
                    LabeledContent("Vault name") {
                        TextField("Vault name", text: $newVaultName).textFieldStyle(.roundedBorder).labelsHidden().frame(maxWidth: 260)
                    }
                }
                Text("If the file has several vaults or folders, you’ll choose whether to keep them separate next.")
                    .font(.pass(.callout)).foregroundStyle(.secondary)
                if let error { errorLabel(error) }
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    if decrypting { ProgressView().controlSize(.small) }
                    Button("Import", action: read)
                        .keyboardShortcut(.defaultAction)
                        .disabled(file == nil || decrypting || (sealed && filePassword.isEmpty)
                                  || (destination == Self.newVault && newVaultName.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
        }
    }

    private var fileWell: some View {
        Button { picking = true } label: {
            HStack(spacing: 12) {
                Image(systemName: file == nil ? "square.and.arrow.down" : "doc.fill")
                    .font(.title2).foregroundStyle(.tint).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file?.name ?? "Choose the export file…").font(.pass(.body, weight: .medium)).lineLimit(1)
                    Text(file.map { ByteCountFormatter.string(fromByteCount: Int64($0.data.count), countStyle: .file) }
                         ?? "Or drop it here. \(format?.extensions.map { ".\($0)" }.joined(separator: ", ") ?? "")")
                        .font(.pass(.callout)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if file != nil { Text("Change…").foregroundStyle(.tint) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(.quaternary.opacity(dropTargeted ? 0.9 : 0.4), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(dropTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            load(url)
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    @ViewBuilder
    private var groupsStep: some View {
        if let parsed {
            let named = parsed.named
            let loose = parsed.groups.filter { $0.name.isEmpty }.reduce(0) { $0 + $1.items.count }
            VStack(alignment: .leading, spacing: 14) {
                Text("\(parsed.total) items in \(named.count) vaults or folders").font(.passTitle(.title3))
                Picker("Where they go", selection: $separate) {
                    Text("Create separate vaults").tag(true)
                    Text("Put everything in one vault").tag(false)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if separate {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(named, id: \.name) { g in
                                HStack {
                                    TextField(g.name, text: Binding(get: { groupNames[g.name] ?? g.name }, set: { groupNames[g.name] = $0 }))
                                        .textFieldStyle(.roundedBorder)
                                    Text("\(g.items.count) item\(g.items.count == 1 ? "" : "s")")
                                        .foregroundStyle(.secondary).monospacedDigit().frame(width: 80, alignment: .trailing)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                    if loose > 0 {
                        Text("\(loose) item\(loose == 1 ? "" : "s") outside any folder go into \(destinationName).")
                            .font(.pass(.callout)).foregroundStyle(.secondary)
                    }
                } else {
                    Text("All \(parsed.total) items go into \(destinationName).").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Import \(parsed.total) Items") { run(parsed) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(separate && named.contains { (groupNames[$0.name] ?? $0.name).trimmingCharacters(in: .whitespaces).isEmpty })
                }
            }
        }
    }

    private var importingStep: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                .frame(maxWidth: 380)
            Text(progress.label).foregroundStyle(.secondary)
            Text("\(progress.done) of \(progress.total)").font(.pass(.callout).monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 24) {
                stat(outcome.imported, "Imported")
                if outcome.vaults > 0 { stat(outcome.vaults, outcome.vaults == 1 ? "New vault" : "New vaults") }
                if outcome.failed > 0 { stat(outcome.failed, "Failed") }
                if let parsed, parsed.skipped > 0 { stat(parsed.skipped, "Skipped (unsupported)") }
            }
            ForEach(parsed?.notes ?? [], id: \.self) { note in
                Label(note, systemImage: "info.circle").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if outcome.failed > 0 {
                errorLabel("Some items couldn’t be saved. Check your connection and import the file again; items already imported will be duplicated.")
            }
            if !sealed {
                Label("Delete the export file now: it isn’t encrypted, and everything is in your vault.", systemImage: "trash")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Done") {
                    if !outcome.firstVault.isEmpty { onFinished(outcome.firstVault) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func stat(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(.pass(size: 28, weight: .semibold).monospacedDigit())
            Text(label).font(.pass(.callout)).foregroundStyle(.secondary)
        }
    }

    private func errorLabel(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.red).font(.pass(.callout)).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Actions

    private var destinationName: String {
        destination == Self.newVault ? "“\(newVaultName.trimmingCharacters(in: .whitespaces))”"
            : "“\(store.vaults.first { $0.id == destination }?.name ?? "the vault")”"
    }

    private var allowedTypes: [UTType] {
        (format?.extensions ?? []).compactMap { UTType(filenameExtension: $0) } + [.data]
    }

    private func accepts(_ file: ImportFile) -> Bool {
        format?.extensions.contains { file.name.lowercased().hasSuffix(".\($0)") } ?? false
    }

    private func pick(_ s: ImportSource, format id: String?) {
        source = s
        formatID = id ?? s.formats[0].id
        if let file, !accepts(file) { self.file = nil }
        newVaultName = "\(s.name.components(separatedBy: " /").first ?? s.name) Import"
        error = nil
        stage = .file
    }

    private func back() {
        error = nil
        stage = stage == .groups ? .file : .choose
    }

    private func load(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 200 * 1024 * 1024 else { error = "That file is too large to be a password export."; return }
            let loaded = ImportFile(name: url.lastPathComponent, data: try Data(contentsOf: url))
            error = nil
            if stage == .choose, let match = ImportSources.detect(loaded) { pick(match.source, format: match.format.id) }
            if let s = source, !accepts(loaded),
               let other = s.formats.first(where: { f in f.extensions.contains { loaded.name.lowercased().hasSuffix(".\($0)") } }) {
                formatID = other.id
            }
            file = loaded
            filePassword = ""
        } catch {
            self.error = "Couldn’t read “\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    private func read() {
        guard let file, let format, !decrypting else { return }
        error = nil
        if sealed {
            guard !filePassword.isEmpty, let reader = ImportSources.source("vaultspec")?.formats.first else { return }
            let password = filePassword
            decrypting = true
            Task {
                defer { decrypting = false }
                do {
                    // Argon2id takes about a second: keep it off the main thread
                    let opened = try await Task.detached { try EncryptedExport.open(file.data, password: password) }.value
                    show(try reader.parse(ImportFile(name: "vaultspec-export.\(opened.contents.rawValue)", data: opened.data)))
                } catch let failure as ImportKit.Failure {
                    error = failure.message
                } catch {
                    self.error = error.localizedDescription
                }
            }
            return
        }
        do {
            show(try format.parse(file))
        } catch let failure as ImportKit.Failure {
            error = failure.message
        } catch {
            self.error = "This file couldn’t be read. \(error.localizedDescription)"
        }
    }

    /// Several vaults or folders: let the person choose how to bring them in; otherwise import straight away.
    private func show(_ result: ImportResult) {
        if result.named.count > 1 {
            parsed = result
            groupNames = [:]
            separate = true
            stage = .groups
        } else {
            run(result, separate: false)
        }
    }

    private func run(_ result: ImportResult) { run(result, separate: separate) }

    private func run(_ result: ImportResult, separate: Bool) {
        parsed = result
        let total = result.total
        progress = (0, total, "Preparing…")
        stage = .importing
        Task {
            var done = 0, failed = 0, created = 0
            var plan: [(vault: String, items: [ItemPayload], label: String)] = []
            do {
                var target = destination
                let needsTarget = !separate || result.groups.contains { $0.name.isEmpty && !$0.items.isEmpty }
                if needsTarget, target == Self.newVault {
                    target = try await store.createVault(named: newVaultName.trimmingCharacters(in: .whitespaces), icon: "folder")
                    created += 1
                }
                for g in result.groups where !g.items.isEmpty {
                    if separate, !g.name.isEmpty {
                        let name = (groupNames[g.name] ?? g.name).trimmingCharacters(in: .whitespaces)
                        progress.label = "Creating “\(name)”…"
                        plan.append((try await store.createVault(named: name.isEmpty ? g.name : name, icon: "folder"), g.items, name))
                        created += 1
                    } else {
                        plan.append((target, g.items, store.vaults.first { $0.id == target }?.name ?? "vault"))
                    }
                }
                for step in plan {
                    let start = done
                    progress.label = "Encrypting into \(step.label)…"
                    failed += try await store.importItems(step.items, into: step.vault) { n in
                        done = start + n
                        progress.done = done
                    }
                }
                outcome = (total - failed, failed, created, plan.first?.vault ?? "")
                stage = .done
            } catch {
                self.error = error.localizedDescription
                stage = .file
                await store.sync()
            }
        }
    }
}

/// An app's monogram on its colour, as on the web import screen.
private struct Monogram: View {
    let source: ImportSource
    let size: CGFloat

    var body: some View {
        Text(source.monogram)
            .font(.pass(size: size * (source.monogram.count > 2 ? 0.3 : 0.38), weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: source.tint), in: .rect(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

private extension Color {
    init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0x6E6E76
        self.init(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

// MARK: - Export

/// File ▸ Export: chosen vaults as VaultSpec JSON (protected with a password by default) or CSV, after Touch ID or
/// the Mac's password.
struct MacExportView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var onExported: (String) -> Void = { _ in }

    @State private var kind = VaultExport.Kind.json
    @State private var chosen: Set<String> = []
    @State private var working = false
    @State private var error: String?
    @State private var protect = true
    @State private var filePassword = ""
    @State private var filePassword2 = ""

    private var allowed: [VaultInfo] { store.vaults.filter { !store.rules.noExport.contains($0.orgID ?? "") } }
    private var vaults: [VaultInfo] { allowed.filter { chosen.contains($0.id) } }
    private var encrypted: Bool { protect && kind == .json }
    private var passwordProblem: String? {
        guard encrypted else { return nil }
        if filePassword.count < EncryptedExport.minPasswordLength { return "Use at least \(EncryptedExport.minPasswordLength) characters." }
        if filePassword != filePassword2 { return filePassword2.isEmpty ? "Confirm the password." : "The passwords don’t match." }
        return nil
    }
    private var items: [Item] { { let ids = Set(vaults.map(\.id)); return store.items.filter { ids.contains($0.vaultID) } }() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export").font(.passTitle(.title2))
            Picker("Format", selection: $kind) {
                Text("VaultSpec JSON").tag(VaultExport.Kind.json)
                Text("CSV").tag(VaultExport.Kind.csv)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(kind == .json
                 ? "Every item type and field, grouped by vault. Imports back into VaultSpec Pass on any device or account."
                 : "One row per item, readable by most password managers and spreadsheets. Extra fields go in a “fields” column; passkeys and file attachments aren’t included.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("Vaults").foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(allowed) { vault in
                            let count = store.items.filter { $0.vaultID == vault.id }.count
                            Toggle(isOn: Binding(get: { chosen.contains(vault.id) },
                                                 set: { if $0 { chosen.insert(vault.id) } else { chosen.remove(vault.id) } })) {
                                HStack {
                                    Label(vault.name, glyph: VaultIcon.glyph(vault.icon))
                                    Spacer()
                                    Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                .frame(maxHeight: 180)
                if allowed.count < store.vaults.count {
                    Text("\(store.orgs.filter { store.rules.noExport.contains($0.id) }.map(\.name).formatted(.list(type: .and))) doesn’t allow exporting its vaults.")
                        .font(.pass(.callout)).foregroundStyle(.secondary)
                }
            }

            if kind == .json {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $protect) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Protect with a password")
                            Text("Encrypted with AES-256-GCM. Imports back into VaultSpec Pass on any device or account.")
                                .font(.pass(.callout)).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                    if protect {
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                            GridRow {
                                Text("Export password").gridColumnAlignment(.trailing)
                                SecureField("At least \(EncryptedExport.minPasswordLength) characters", text: $filePassword)
                                    .textContentType(.newPassword)
                            }
                            GridRow {
                                Text("Confirm")
                                SecureField("Type it again", text: $filePassword2).textContentType(.newPassword)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .padding(.leading, 20)
                    }
                }
            }

            Label {
                Text(kind == .csv
                     ? "The file isn’t encrypted, and CSV is plain text: anything that opens it, including spreadsheets, cloud sync and backups, can read every password. Delete it as soon as you’ve used it."
                     : encrypted
                     ? "Keep the export password somewhere other than this vault. Without it, nobody, including us, can open the file."
                     : "The file isn’t encrypted: anyone who opens it can read every password in it. Keep it somewhere safe and delete it once you’ve used it.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: encrypted ? "lock.fill" : "exclamationmark.triangle.fill").foregroundStyle(encrypted ? Color.secondary : .orange)
            }
            .padding(10)
            .background((encrypted ? Color.secondary : .orange).opacity(0.1), in: .rect(cornerRadius: 8))

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.pass(.callout))
            }
            HStack {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export \(items.count) Item\(items.count == 1 ? "" : "s")…", action: export)
                    .keyboardShortcut(.defaultAction)
                    .disabled(items.isEmpty || working || passwordProblem != nil)
                    .help(passwordProblem ?? "")
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { chosen = Set(allowed.map(\.id)) }
    }

    private func export() {
        if let passwordProblem { error = passwordProblem; return }
        let vaults = vaults, items = items, kind = kind, password = encrypted ? filePassword : nil
        working = true
        error = nil
        Task {
            defer { working = false }
            let what = "\(items.count) item\(items.count == 1 ? "" : "s")"
            let reason = password == nil ? "export \(what) without encryption" : "export \(what) to a password-protected file"
            guard (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true else { return }
            let data: Data
            do {
                let plain = try VaultExport.data(kind, vaults: vaults, items: items)
                if let password {
                    // Argon2id takes about a second: keep it off the main thread
                    data = try await Task.detached { try EncryptedExport.seal(plain, contents: .json, password: password) }.value
                } else {
                    data = plain
                }
            } catch { self.error = error.localizedDescription; return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = password == nil ? VaultExport.fileName(kind) : EncryptedExport.fileName()
            panel.allowedContentTypes = [kind == .json ? .json : .commaSeparatedText]
            panel.message = password == nil ? "This file isn’t encrypted." : "Protected with your export password."
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                // Only this user can read it.
                try data.write(to: url, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                store.reportExport(vaults)
                onExported("Exported \(items.count) item\(items.count == 1 ? "" : "s")")
                filePassword = ""; filePassword2 = ""
                dismiss()
            } catch {
                self.error = "Couldn’t save the file: \(error.localizedDescription)"
            }
        }
    }
}
