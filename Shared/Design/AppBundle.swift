import Foundation

/// Where AppResources (brand icons, fonts, the service directory) live.
enum AppBundle {
    /// The app's bundle, also from an AutoFill extension (which lives in the app's PlugIns folder and doesn't copy
    /// AppResources). Xcode's synchronized AppResources group flattens its folders into the bundle root.
    static let resources: Bundle = {
        let main = Bundle.main
        guard main.bundleURL.pathExtension == "appex" else { return main }
        return Bundle(url: main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()) ?? main
    }()
}
