#if os(macOS)
import Foundation

/// The native-messaging host manifests that let Chrome-family browsers and Firefox start `vsp` for the extension.
/// Written only while Settings ▸ Browser Extensions is on, and only for browsers that are installed.
public nonisolated struct HostManifests: Sendable {
    public struct Target: Sendable, Equatable {
        public let name: String
        /// The browser's folder in Application Support; it's installed if this exists.
        public let profileFolder: String
        /// Where its host manifests go, inside that folder.
        public let hostsFolder: String
        public let firefox: Bool
    }

    public static let targets: [Target] = [
        Target(name: "Chrome", profileFolder: "Google/Chrome", hostsFolder: "NativeMessagingHosts", firefox: false),
        Target(name: "Chrome Beta", profileFolder: "Google/Chrome Beta", hostsFolder: "NativeMessagingHosts", firefox: false),
        Target(name: "Chrome Canary", profileFolder: "Google/Chrome Canary", hostsFolder: "NativeMessagingHosts", firefox: false),
        Target(name: "Chromium", profileFolder: "Chromium", hostsFolder: "NativeMessagingHosts", firefox: false),
        Target(name: "Edge", profileFolder: "Microsoft Edge", hostsFolder: "NativeMessagingHosts", firefox: false),
        Target(name: "Brave", profileFolder: "BraveSoftware/Brave-Browser", hostsFolder: "NativeMessagingHosts", firefox: false),
        Target(name: "Vivaldi", profileFolder: "Vivaldi", hostsFolder: "NativeMessagingHosts", firefox: false),
        Target(name: "Arc", profileFolder: "Arc/User Data", hostsFolder: "NativeMessagingHosts", firefox: false),
        Target(name: "Firefox", profileFolder: "Mozilla", hostsFolder: "NativeMessagingHosts", firefox: true),
    ]

    /// `~/Library/Application Support`, or a folder of a test's.
    public let applicationSupport: URL
    /// The `vsp` inside the app.
    public let hostPath: String

    public init(applicationSupport: URL = URL.homeDirectory.appending(path: "Library/Application Support", directoryHint: .isDirectory),
                hostPath: String) {
        self.applicationSupport = applicationSupport
        self.hostPath = hostPath
    }

    public func file(for target: Target) -> URL {
        applicationSupport.appending(path: target.profileFolder, directoryHint: .isDirectory)
            .appending(path: target.hostsFolder, directoryHint: .isDirectory)
            .appending(path: "\(BrowserLink.hostName).json")
    }

    public func manifest(for target: Target) -> Data {
        var manifest: [String: Any] = [
            "name": BrowserLink.hostName,
            "description": "VaultSpec Pass",
            "path": hostPath,
            "type": "stdio",
        ]
        if target.firefox {
            manifest["allowed_extensions"] = [BrowserLink.firefoxExtensionID]
        } else {
            manifest["allowed_origins"] = BrowserLink.chromeOrigins
        }
        return (try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// Writes the manifest for every installed browser. Returns the browsers it was written for.
    @discardableResult
    public func install() throws -> [String] {
        var written: [String] = []
        let fm = FileManager.default
        for target in Self.targets {
            let profile = applicationSupport.appending(path: target.profileFolder, directoryHint: .isDirectory)
            guard fm.fileExists(atPath: profile.path) else { continue }
            let file = file(for: target)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = manifest(for: target)
            if (try? Data(contentsOf: file)) != data { try data.write(to: file, options: .atomic) }
            written.append(target.name)
        }
        return written
    }

    /// Removes the manifests this wrote (any `me.vaultspec.pass.json`), leaving the folders.
    public func remove() {
        for target in Self.targets { try? FileManager.default.removeItem(at: file(for: target)) }
    }

    /// The browsers that have a manifest now.
    public var installed: [String] {
        Self.targets.filter { FileManager.default.fileExists(atPath: file(for: $0).path) }.map(\.name)
    }
}
#endif
