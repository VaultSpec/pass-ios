import PassCore
import SwiftUI

/// Settings ▸ Browser Extensions: lets the VaultSpec Pass extension in Chrome, Edge, Brave, Vivaldi, Arc, Firefox
/// and Safari be unlocked by this app, and lists the browsers that are connected.
struct BrowserExtensionsPane: View {
    @Environment(ControlService.self) private var control
    @State private var removing: BrowserService.Pairing?

    var body: some View {
        let browser = control.browser
        Form {
            Section {
                Toggle(isOn: Binding(get: { browser.enabled }, set: { browser.enabled = $0 })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connect browser extensions")
                        Text("Unlock the VaultSpec Pass extension with Touch ID or your Mac password, and lock it when Pass locks.")
                            .font(.pass(.callout)).foregroundStyle(.secondary)
                    }
                }
                if browser.enabled {
                    if let error = browser.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                    LabeledContent("Set up for") {
                        Text(browser.installedIn.isEmpty ? "Safari" : (browser.installedIn + ["Safari"]).joined(separator: ", "))
                            .multilineTextAlignment(.trailing)
                    }
                }
            } footer: {
                Text("In the extension, choose Connect to VaultSpec Pass. Pass shows a code: connect only if the browser shows the same one. Each unlock asks you again.")
                    .font(.pass(.callout)).foregroundStyle(.secondary)
            }

            if browser.enabled {
                Section("Connected Browsers") {
                    if browser.pairings.isEmpty {
                        Text("None yet.").foregroundStyle(.secondary)
                    }
                    ForEach(browser.pairings) { pairing in
                        LabeledContent {
                            Button("Remove", role: .destructive) { removing = pairing }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pairing.browser)
                                Text("\(pairing.code) · connected \(pairing.paired.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.pass(.callout).monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove \(removing?.browser ?? "this browser")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let removing { browser.remove(removing) } }
        } message: {
            Text("Its extension can't be unlocked by Pass until you connect it again.")
        }
    }
}
