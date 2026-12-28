import SwiftUI
import PassCore

/// Where the parts of the main window the tour points at are, in window coordinates. The Mac window's columns are
/// separate views of their own, so their places are gathered here rather than through `tourTarget(_:)`.
@Observable
final class MacTourSpots {
    var rects: [String: CGRect] = [:]
}

extension View {
    /// Marks a part of the main window the Mac tour can point at.
    func macTourSpot(_ key: String, in spots: MacTourSpots) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { spots.rects[key] = $0 }
    }

    /// The same, when a view may have no spot: nothing changes then.
    @ViewBuilder
    func macTourSpot(_ spots: MacTourSpots?, _ key: String?) -> some View {
        if let spots, let key { macTourSpot(key, in: spots) } else { self }
    }
}

extension MainWindow {
    /// The same seven stops as Pass for iPhone, pointed at the Mac's three columns. The toolbar and Settings live
    /// outside the window's content, so those stops are a card in the middle that names the button and its shortcut.
    func macTourSteps(browser: Browser, store: PassStore) -> [TourStep] {
        let withPassword = store.items.first { $0.payload.primarySecret != nil }
        return [
            TourStep(title: "A quick look around",
                     text: "Your vault is encrypted on this Mac before anything is synced. Here's where things are; it takes under a minute.",
                     before: { browser.sidebar = .all; browser.selection = nil; browser.search = "" }),
            TourStep(title: "Find anything",
                     text: "Every item is in this list. Press ⌘F to search titles, usernames and websites, or pick a category in the sidebar.",
                     targets: ["list"],
                     before: { browser.sidebar = .all; browser.selection = nil }),
            TourStep(title: "Codes live with their logins",
                     text: "One-Time Codes shows every two-factor code in one place, counting down. Each one also sits on the login it belongs to.",
                     targets: ["side.codes"]),
            TourStep(title: "Copy without opening",
                     text: "Click a field to copy it, or use the Item menu: ⇧⌘C copies the password and ⌃⌘C the one-time code. Copied secrets clear themselves.",
                     targets: withPassword == nil ? [] : ["detail"],
                     before: { if let withPassword { browser.selection = withPassword.id } }),
            TourStep(title: "Add something",
                     text: "The + button in the toolbar saves a new login (⌘N). Click and hold it, or press ⇧⌘N, for cards, API keys, notes and the rest."),
            TourStep(title: "Password Health",
                     text: "Health points out weak and reused passwords, and checks for ones in known breaches without your passwords leaving this Mac.",
                     targets: ["side.health"],
                     before: { browser.selection = nil }),
            TourStep(title: "Make it yours",
                     text: "Settings (⌘,) has AutoFill, unlocking with \(store.biometryName ?? "Touch ID"), browser extensions and the SSH agent. You can replay this tour from there, or from the Help menu.",
                     before: { browser.sidebar = .all }),
        ]
    }
}
