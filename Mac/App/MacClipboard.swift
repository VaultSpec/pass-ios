import AppKit

/// Copies secrets so clipboard managers skip them, and clears them after the time set in Settings
/// (only if nothing else has been copied since).
@MainActor
enum Clipboard {
    /// Marks the copy as concealed and transient (nspasteboard.org conventions), which most clipboard
    /// history apps respect.
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static var clearTask: Task<Void, Never>?

    static func copy(_ text: String, secret: Bool = true) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        guard secret else { return }
        board.setString("", forType: concealed)
        board.setString("", forType: transient)
        let change = board.changeCount
        clearTask?.cancel()
        let seconds = MacPrefs.clearClipboardSeconds
        guard seconds > 0 else { return }
        clearTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, board.changeCount == change else { return }
            board.clearContents()
        }
    }
}
