import SwiftUI
import UniformTypeIdentifiers
import PassCore

/// The editor's Variables section: names, values, which are hidden, and importing a .env file.
struct EnvVariablesEditor: View {
    @Binding var variables: [EditableVariable]
    @State private var importNote: String?

    var body: some View {
        Section {
            ForEach($variables) { $row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TextField("NAME", text: $row.variable.key)
                        .font(.passMono(.body))
                        .labelsHidden()
                        .frame(width: 190)
                    Group {
                        if row.variable.secret {
                            SecureField("value", text: $row.variable.value)
                        } else {
                            TextField("value", text: $row.variable.value).font(.passMono(.body))
                        }
                    }
                    .labelsHidden()
                    Button { row.variable.secret.toggle() } label: {
                        Image(systemName: row.variable.secret ? "lock.fill" : "lock.open")
                    }
                    .buttonStyle(.borderless)
                    .help(row.variable.secret ? "Hidden, and masked in vsp run output. Click to show it plainly."
                                               : "Shown plainly. Click to hide it and mask it in vsp run output.")
                    Button { variables.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove variable")
                }
            }
            if let problem = EnvironmentCheck.problem(variables) {
                Text(problem).foregroundStyle(.red).font(.pass(.callout))
            }
            HStack(spacing: 14) {
                Button("Add Variable", systemImage: "plus") {
                    variables.append(EditableVariable(variable: EnvVariable(key: "", value: "", secret: true)))
                }
                Button("Import .env File…", systemImage: "square.and.arrow.down") { importFile() }
                Spacer()
            }
            .buttonStyle(.borderless)
            if let importNote { Text(importNote).font(.pass(.callout)).foregroundStyle(.secondary) }
        } header: {
            Text("Variables")
        } footer: {
            Text("vsp run puts these into a command's environment. Hidden values are masked in its output.")
                .font(.pass(.callout)).foregroundStyle(.secondary)
        }
    }

    /// Adds a file's variables; a name that's already here gets the file's value.
    private func importFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = "Choose a .env file. Its values are added to this item."
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let parsed = DotEnv.parse(text)
        var added = 0, updated = 0
        for variable in parsed.variables {
            if let index = variables.firstIndex(where: { $0.variable.key == variable.key }) {
                variables[index].variable.value = variable.value
                updated += 1
            } else {
                variables.removeAll { $0.variable.key.isEmpty && $0.variable.value.isEmpty }
                variables.append(EditableVariable(variable: EnvVariable(key: variable.key, value: variable.value)))
                added += 1
            }
        }
        var note = "\(url.lastPathComponent): \(added) added, \(updated) updated."
        if !parsed.invalidLines.isEmpty {
            note += " Skipped line\(parsed.invalidLines.count == 1 ? "" : "s") \(parsed.invalidLines.map(String.init).joined(separator: ", "))."
        }
        importNote = note
    }
}

/// The detail view's Variables section, with a vs:// reference for each.
struct EnvVariablesSection: View {
    let payload: ItemPayload
    let vaultName: String
    let browser: Browser
    @Binding var revealed: Set<String>

    private func reference(_ key: String) -> String {
        SecretReference(vault: vaultName, item: payload.displayTitle, field: key).description
    }

    var body: some View {
        let variables = payload.variables
        Section {
            if variables.isEmpty {
                Text("No variables yet. Edit to add some, or import a .env file.").foregroundStyle(.secondary)
            }
            ForEach(variables) { variable in
                FieldRow(label: variable.key, value: variable.value, browser: browser, secret: variable.secret,
                         monospaced: true,
                         revealed: Binding(get: { revealed.contains("env:" + variable.key) },
                                           set: { if $0 { revealed.insert("env:" + variable.key) } else { revealed.remove("env:" + variable.key) } })) {
                    Button { browser.copy(reference(variable.key), label: "\(variable.key) reference", secret: false) } label: {
                        Image(systemName: "curlybraces")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy reference \(reference(variable.key))")
                }
            }
            if !variables.isEmpty {
                HStack {
                    Spacer()
                    Button("Copy as .env.vsp") {
                        let lines = variables.map { (key: $0.key, value: reference($0.key)) }
                        browser.copy(DotEnv.write(lines), label: ".env.vsp", secret: false)
                    }
                    .help("References for every variable, safe to commit. Use with: vsp run --env-file .env.vsp -- <command>")
                }
            }
        } header: {
            Text("Variables")
        } footer: {
            Text("Run a command with these: vsp run --env-file .env.vsp -- npm start")
                .font(.passMono(.callout)).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}
