import AppKit
import Carbon.HIToolbox
import Observation
import PassCore
import SwiftUI

/// ⌥⌘\ from any app: search, and copy a username, password or code without opening the window.
@Observable
final class QuickAccess {
    static let enabledKey = "mac.quickAccess"
    @ObservationIgnored private weak var store: PassStore?
    @ObservationIgnored private var panel: QuickPanel?
    @ObservationIgnored private var hotKey: EventHotKeyRef?
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var unlocking = false
    /// The shortcut belongs to another app.
    private(set) var unavailable = false

    var enabled: Bool {
        get { access(keyPath: \.enabled); return Shared.defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            withMutation(keyPath: \.enabled) { Shared.defaults.set(newValue, forKey: Self.enabledKey) }
            newValue ? register() : unregister()
        }
    }

    func attach(_ store: PassStore) {
        self.store = store
        if enabled { register() }
        watchLock()
    }

    private func watchLock() {
        withObservationTracking { _ = store?.phase } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.store?.phase != .unlocked { self.hide(); AppServices.shared.recents.clear() }
                self.watchLock()
            }
        }
    }

    private func register() {
        guard hotKey == nil else { return }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { AppServices.shared.quickAccess.toggle() }
                return noErr
            }, 1, &type, nil, &handler)
        }
        let id = EventHotKeyID(signature: 0x5653_5041, id: 1)
        unavailable = RegisterEventHotKey(UInt32(kVK_ANSI_Backslash), UInt32(cmdKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey) != noErr
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        unavailable = false
    }

    func toggle() {
        if panel?.isVisible == true { hide() } else { show() }
    }

    func show() {
        guard let store else { return }
        guard store.phase == .unlocked else {
            guard store.phase == .locked, store.biometricsEnabled else { MainWindowOpener.show(); return }
            guard !unlocking else { return }
            unlocking = true
            Task {
                defer { unlocking = false }
                do { try await store.unlockWithBiometrics(); present() }
                catch Keychain.KeychainError.cancelled {}
                catch { MainWindowOpener.show() }
            }
            return
        }
        present()
    }

    private func present() {
        guard let store, store.phase == .unlocked else { return }
        hide()
        let panel = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.title = "Quick Access"
        panel.closed = { [weak self] in self?.hide() }
        panel.contentView = NSHostingView(rootView: QuickAccessView(close: { [weak self] in self?.hide() }).font(.pass(.body)).environment(store))
        let mouse = NSEvent.mouseLocation
        if let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.midX - 280, y: screen.minY + screen.height * 0.72 - 280))
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        guard let panel else { return }
        self.panel = nil
        panel.closed = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

private final class QuickPanel: NSPanel {
    var closed: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func resignKey() { super.resignKey(); closed?() }
    override func cancelOperation(_ sender: Any?) { closed?() }
}

private struct QuickAccessView: View {
    @Environment(PassStore.self) private var store
    let close: () -> Void
    @State private var search = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    private var results: [Item] {
        let recents = AppServices.shared.recents.ids
        if search.isEmpty {
            let recent = recents.compactMap { id in store.items.first { $0.id == id } }
            let favorites = store.items.filter { $0.payload.favorite && !recents.contains($0.id) }
            let rest = store.items.filter { !$0.payload.favorite && !recents.contains($0.id) }
            return Array((recent + favorites + rest).prefix(30))
        }
        let found = store.items.filter { $0.payload.matches(search) }
        // Names that start with what you typed come first.
        let starts = found.filter { $0.payload.displayTitle.localizedLowercase.hasPrefix(search.localizedLowercase) }
        let ids = Set(starts.map(\.id))
        return Array((starts + found.filter { !ids.contains($0.id) }).prefix(30))
    }

    var body: some View {
        let results = results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search VaultSpec Pass", text: $search)
                    .textFieldStyle(.plain).font(.pass(.title3)).focused($focused)
                    .onKeyPress(.upArrow) { move(-1, results.count) }
                    .onKeyPress(.downArrow) { move(1, results.count) }
                    .onKeyPress(keys: [.return]) { press in
                        guard results.indices.contains(selected) else { return .ignored }
                        let item = results[selected]
                        if press.modifiers.contains(.command) { openItem(item) }
                        else if press.modifiers.contains(.option) { copyCode(item) }
                        else if press.modifiers.contains(.shift) { copyUsername(item) }
                        else { copySecret(item) }
                        return .handled
                    }
                    .onKeyPress(.escape) { close(); return .handled }
            }
            .padding(16)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                            HStack(spacing: 10) {
                                ItemIcon(payload: item.payload, size: 30)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.payload.displayTitle).lineLimit(1)
                                    if !item.payload.subtitle.isEmpty {
                                        Text(item.payload.subtitle).font(.pass(.caption)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                if index == selected, item.payload.oneTimeSetup != nil {
                                    Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel("Has a one-time code")
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(index == selected ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
                            .contentShape(.rect)
                            .accessibilityElement(children: .combine)
                            .onTapGesture { selected = index; copySecret(item) }
                            .accessibilityAddTraits(index == selected ? [.isButton, .isSelected] : .isButton)
                            .id(item.id)
                        }
                        if results.isEmpty { Text("No results").foregroundStyle(.secondary).padding(.top, 40) }
                    }
                    .padding(8)
                }
                .onChange(of: selected) { if results.indices.contains(selected) { proxy.scrollTo(results[selected].id) } }
            }
            Divider()
            Text("↩ copy password or key    ⇧↩ username    ⌥↩ one-time code    ⌘↩ open")
                .font(.pass(.caption)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 9)
        }
        .frame(width: 560, height: 420)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .clipShape(.rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.separator) }
        .onAppear { focused = true }
        .onChange(of: search) { selected = 0 }
    }

    private func move(_ by: Int, _ count: Int) -> KeyPress.Result {
        if count > 0 { selected = min(max(selected + by, 0), count - 1) }
        return .handled
    }

    private func copy(_ item: Item, _ value: String?, secret: Bool = true) {
        guard let value, !value.isEmpty else { NSSound.beep(); return }
        AppServices.shared.recents.add(item.id)
        Clipboard.copy(value, secret: secret)
        if secret { store.report(.copied, item) }
        close()
    }

    private func copySecret(_ item: Item) { copy(item, item.payload.primarySecret?.1) }
    private func copyUsername(_ item: Item) { copy(item, ItemClipboard.username(item), secret: false) }
    private func copyCode(_ item: Item) { copy(item, ItemClipboard.code(item)) }
    private func openItem(_ item: Item) { close(); ItemWindow.open(item.id) }
}

/// What the copy commands copy, wherever they are.
enum ItemClipboard {
    static func username(_ item: Item) -> String { item.payload.username.isEmpty ? item.payload.text("email") : item.payload.username }
    static func code(_ item: Item) -> String? { item.payload.oneTimeSetup.flatMap { OneTimeCode($0) }?.code() }
}
