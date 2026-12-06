import Combine
import Sparkle
import SwiftUI

/// Automatic updates with Sparkle: the feed is vaultspec.me/pass/appcast.xml (SUFeedURL), each update is signed with
/// our EdDSA key (SUPublicEDKey) on top of the Developer ID signature and notarization, and Sparkle checks both
/// before installing. Release builds only: development builds have no feed or key in their Info.plist.
@Observable
final class Updates {
    /// Nil in development builds.
    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private var watching: AnyCancellable?

    /// False while a check is already running.
    private(set) var canCheck = false

    var available: Bool { controller != nil }

    var checksAutomatically: Bool {
        get { access(keyPath: \.checksAutomatically); return controller?.updater.automaticallyChecksForUpdates ?? false }
        set { withMutation(keyPath: \.checksAutomatically) { controller?.updater.automaticallyChecksForUpdates = newValue } }
    }

    var installsAutomatically: Bool {
        get { access(keyPath: \.installsAutomatically); return controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { withMutation(keyPath: \.installsAutomatically) { controller?.updater.automaticallyDownloadsUpdates = newValue } }
    }

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let configured = !((info["SUFeedURL"] as? String) ?? "").isEmpty && !((info["SUPublicEDKey"] as? String) ?? "").isEmpty
        guard configured else { controller = nil; return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        watching = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canCheck = $0 }
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
    }
}

/// "Check for Updates…" under About in the app menu.
struct UpdateCommands: Commands {
    let updates: Updates

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updates.available {
                Button("Check for Updates…") { updates.checkForUpdates() }
                    .disabled(!updates.canCheck)
            }
        }
    }
}

/// Settings ▸ General.
struct UpdatesSection: View {
    @Environment(Updates.self) private var updates

    var body: some View {
        @Bindable var updates = updates
        Section {
            if updates.available {
                Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)
                Toggle("Download and install updates automatically", isOn: $updates.installsAutomatically)
                    .disabled(!updates.checksAutomatically)
                LabeledContent {
                    Button("Check Now") { updates.checkForUpdates() }
                        .disabled(!updates.canCheck)
                } label: {
                    Text("VaultSpec Pass \(updates.version)")
                    Text("Updates are signed by VaultSpec and notarized by Apple; Pass checks both before installing.")
                }
            } else {
                LabeledContent("Updates", value: "Off in development builds")
            }
        }
    }
}
