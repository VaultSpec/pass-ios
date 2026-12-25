import SwiftUI
import PassCore

/// A titled group of rows in one card, for the Shared and Password Health screens.
struct CardSection<Data: RandomAccessCollection, Row: View>: View where Data.Element: Identifiable {
    let title: String
    let rows: Data
    @ViewBuilder let row: (Data.Element) -> Row
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(alignment: .leading, spacing: Space.sm) {
            Text(title).font(.pass(.subheadline, weight: .semibold)).foregroundStyle(p.muted)
                .padding(.horizontal, Space.xs)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(rows) { entry in
                    row(entry)
                    if entry.id != rows.last?.id { Rectangle().fill(p.outline).frame(height: 1).padding(.leading, 66) }
                }
            }
            .passCard(radius: Radius.medium)
        }
    }
}

/// An icon, a title and up to two lines under it.
struct CardRow<Icon: View>: View {
    let title: String
    let lines: [String]
    var tint: Color?
    @ViewBuilder let icon: Icon
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        HStack(spacing: Space.md) {
            icon.frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.pass(.body, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                    Text(line).font(.pass(.caption)).foregroundStyle(i == 0 ? tint ?? p.muted : p.muted).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 14)
        .padding(.vertical, Space.md)
        .contentShape(.rect)
    }
}

/// The title every tab starts with on iPhone and iPad; the Mac's is in its toolbar.
struct ScreenTitle: View {
    let title: String
    let subtitle: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        #if os(iOS)
        let p = PassColors.current(scheme)
        VStack(spacing: 2) {
            Text(title).font(.pass(.title3, weight: .semibold)).foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.pass(.caption)).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 64)
        #else
        Color.clear.frame(height: 0).navigationTitle(title).navigationSubtitle(subtitle)
        #endif
    }
}

/// Everything shared: links to single items, and vaults other people can open.
struct SharedView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    var onOpen: (Item) -> Void
    @State private var changing: ItemLink?
    @State private var ending: ItemLink?
    @State private var vault: VaultInfo?
    @State private var error: String?
    @State private var toast: String?

    private struct SharedVault: Identifiable { let vault: VaultInfo; let people: Int; let invites: Int; var id: String { vault.id } }

    private var vaults: [SharedVault] {
        store.sharedVaults.compactMap { s in store.vaults.first { $0.id == s.id }.map { SharedVault(vault: $0, people: s.people, invites: s.invites) } }
    }

    var body: some View {
        let p = PassColors.current(scheme)
        let active = store.links.filter(\.isActive), ended = store.links.filter { !$0.isActive }, vaults = vaults
        VStack(spacing: 0) {
            ScreenTitle(title: "Shared", subtitle: "What other people can open")
            ScrollView {
                VStack(spacing: Space.xl) {
                    if let error { Text(error).font(.pass(.callout)).foregroundStyle(p.muted) }
                    if !active.isEmpty { CardSection(title: "Items", rows: active) { linkRow($0) } }
                    if !vaults.isEmpty { CardSection(title: "Vaults", rows: vaults) { vaultRow($0) } }
                    if !ended.isEmpty { CardSection(title: "Ended", rows: ended) { linkRow($0) } }
                    if active.isEmpty, vaults.isEmpty, ended.isEmpty {
                        ContentUnavailableView("Nothing Shared", systemImage: "square.and.arrow.up",
                                               description: Text("Open an item and choose Share to send someone a link to it."))
                    }
                }
                .padding(Space.lg)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await load() }
        }
        .overlay(alignment: .bottom) {
            if let toast { Toast(message: toast, symbol: "checkmark.circle.fill").padding(.bottom, 24) }
        }
        .task { await load() }
        .sheet(item: $changing) { LinkTimeView(link: $0) }
        .sheet(item: $vault, onDismiss: { Task { await load() } }) { SharingView(vault: $0) }
        .alert("Stop sharing \(ending.map(title) ?? "")?", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }),
               presenting: ending) { link in
            Button("Stop Sharing", role: .destructive) { revoke(link, "No longer shared") }
            Button("Cancel", role: .cancel) {}
        } message: { link in
            Text(link.views == 0 ? "The link stops working right away. Nobody has opened it."
                 : "The link stops working right away. Someone has already opened it, so change the password too if they shouldn't have it.")
        }
    }

    private func item(_ link: ItemLink) -> Item? { store.items.first { $0.id == link.itemID } }
    private func title(_ link: ItemLink) -> String { item(link)?.payload.displayTitle ?? link.title ?? "Shared item" }

    private func linkRow(_ link: ItemLink) -> some View {
        let p = PassColors.current(scheme), item = item(link)
        return HStack(spacing: 0) {
            Button { if let item { onOpen(item) } } label: {
                CardRow(title: title(link), lines: [link.summary, link.emails.isEmpty ? "Anyone with the link" : "For \(link.emails.formatted(.list(type: .and)))"]) {
                    ItemIcon(payload: item?.payload ?? ItemPayload(type: link.type ?? .note), size: 40)
                }
            }
            .buttonStyle(.plain)
            .disabled(item == nil)
            Menu {
                if link.isActive {
                    if let url = link.url {
                        Button { Clipboard.copy(url); show("Link copied") } label: { Label("Copy Link", systemImage: "doc.on.doc") }
                        if let url = URL(string: url) { ShareLink(item: url) { Label("Send…", systemImage: "square.and.arrow.up") } }
                    }
                    Button { changing = link } label: { Label("Change Time…", systemImage: "calendar.badge.clock") }
                    Divider()
                    Button(role: .destructive) { ending = link } label: { Label("Stop Sharing…", systemImage: "xmark.circle") }
                } else {
                    Button { revoke(link, "Cleared") } label: { Label("Clear", systemImage: "trash") }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).foregroundStyle(p.text)
                    .frame(width: ControlSize.medium, height: ControlSize.medium).contentShape(.rect)
            }
            .menuIndicator(.hidden)
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .fixedSize()
            #endif
            .accessibilityLabel("Options for \(title(link))")
            .padding(.trailing, Space.xs)
        }
    }

    private func vaultRow(_ s: SharedVault) -> some View {
        let p = PassColors.current(scheme)
        let line = [s.vault.canShare ? nil : s.vault.canEdit ? "You can edit" : "You can view",
                    s.people > 0 ? "With \(s.people) other \(s.people == 1 ? "person" : "people")" : nil,
                    s.invites > 0 ? "\(s.invites) invitation\(s.invites == 1 ? "" : "s")" : nil].compactMap { $0 }.joined(separator: " · ")
        return Button { vault = s.vault } label: {
            HStack(spacing: 0) {
                CardRow(title: s.vault.name, lines: [line]) {
                    VaultIcon.glyph(s.vault.icon).view(size: 17).foregroundStyle(p.text).frame(width: 40, height: 40).background(p.well, in: Circle())
                }
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.muted).padding(.trailing, 18)
            }
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        do { try await store.loadShared(); error = nil } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    private func revoke(_ link: ItemLink, _ done: String) {
        Task { do { try await store.revoke(link); show(done) } catch { self.error = error.localizedDescription } }
    }

    private func show(_ message: String) {
        withAnimation(.snappy) { toast = message }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.snappy) { toast = nil }
        }
    }
}
