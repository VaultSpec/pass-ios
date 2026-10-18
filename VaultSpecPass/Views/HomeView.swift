import SwiftUI

enum ItemFilter: Hashable {
    case all, logins, notes, favorites, vault(String)

    var title: String {
        switch self {
        case .all: "All Items"
        case .logins: "Logins"
        case .notes: "Secure Notes"
        case .favorites: "Favorites"
        case .vault: "Vault"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .logins: "person.badge.key"
        case .notes: "note.text"
        case .favorites: "star"
        case .vault: "lock.rectangle.stack"
        }
    }

    func matches(_ item: Item) -> Bool {
        switch self {
        case .all: true
        case .logins: item.payload.kind == .login
        case .notes: item.payload.kind == .note
        case .favorites: item.payload.favorite
        case .vault(let id): item.vaultID == id
        }
    }
}

/// Sidebar · list · detail. Collapses to a single stack on iPhone, starting at the list.
struct HomeView: View {
    @Environment(PassStore.self) private var store
    @State private var filter: ItemFilter? = .all
    @State private var selection: Item.ID?
    @State private var column = NavigationSplitViewColumn.content
    @State private var showingSettings = false
    @State private var showingGenerator = false
    @State private var newItem: ItemPayload.Kind?

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            List(selection: $filter) {
                Section {
                    ForEach([ItemFilter.all, .logins, .notes, .favorites], id: \.self) { f in
                        Label(f.title, systemImage: f.symbol)
                            .badge(store.items.filter(f.matches).count)
                            .tag(f)
                    }
                }
                Section("Vaults") {
                    ForEach(store.vaults) { vault in
                        Label(vault.name, systemImage: vault.role == "owner" ? "lock.rectangle.stack" : "person.2")
                            .badge(store.items.filter { $0.vaultID == vault.id }.count)
                            .tag(ItemFilter.vault(vault.id))
                    }
                }
            }
            .navigationTitle("VaultSpec Pass")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Lock", systemImage: "lock") { store.lock() }.keyboardShortcut("l", modifiers: [.command, .control])
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }.keyboardShortcut(",")
                }
            }
        } content: {
            ItemListView(filter: filter ?? .all, selection: $selection, newItem: $newItem,
                         showingGenerator: $showingGenerator, showingSettings: $showingSettings)
        } detail: {
            if let id = selection, let item = store.items.first(where: { $0.id == id }) {
                ItemDetailView(item: item)
            } else {
                ContentUnavailableView("No Item Selected", systemImage: "key.viewfinder",
                                       description: Text("Choose an item to see its details."))
                    .background { Backdrop() }
            }
        }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .sheet(isPresented: $showingGenerator) { GeneratorView() }
        .sheet(item: $newItem) { kind in
            ItemEditView(item: nil, kind: kind, defaultVault: filterVault) { saved in selection = saved.id }
        }
        .onChange(of: selection) { _, value in if value != nil { column = .detail } }
        .refreshable { await store.sync() }
    }

    private var filterVault: String? {
        if case .vault(let id) = filter { return id }
        return nil
    }
}

extension ItemPayload.Kind: Identifiable {
    var id: String { rawValue }
}

struct ItemListView: View {
    @Environment(PassStore.self) private var store
    let filter: ItemFilter
    @Binding var selection: Item.ID?
    @Binding var newItem: ItemPayload.Kind?
    @Binding var showingGenerator: Bool
    @Binding var showingSettings: Bool
    @State private var search = ""
    @State private var toast: String?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var visible: [Item] {
        store.items.filter { item in
            filter.matches(item) && (search.isEmpty
                || item.payload.displayTitle.localizedCaseInsensitiveContains(search)
                || item.payload.username.localizedCaseInsensitiveContains(search)
                || item.payload.urls.contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    private var title: String {
        if case .vault(let id) = filter { return store.vaults.first { $0.id == id }?.name ?? "Vault" }
        return filter.title
    }

    var body: some View {
        List(selection: $selection) {
            if let error = store.lastSyncError {
                Label(error, systemImage: "wifi.exclamationmark").font(.footnote).foregroundStyle(.orange)
            }
            ForEach(visible) { item in
                ItemRow(item: item, selected: selection == item.id)
                    .tag(item.id)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                    .swipeActions(edge: .leading) {
                        if !item.payload.password.isEmpty {
                            Button("Password", systemImage: "key") { copy(item.payload.password, "Password") }.tint(.blue)
                        }
                        if !item.payload.username.isEmpty {
                            Button("Username", systemImage: "person") { copy(item.payload.username, "Username") }.tint(.indigo)
                        }
                    }
                    .contextMenu {
                        if !item.payload.username.isEmpty { Button("Copy Username", systemImage: "person") { copy(item.payload.username, "Username") } }
                        if !item.payload.password.isEmpty { Button("Copy Password", systemImage: "key") { copy(item.payload.password, "Password") } }
                    }
            }
        }
        .overlay {
            if visible.isEmpty {
                ContentUnavailableView {
                    Label(search.isEmpty ? "Nothing Here Yet" : "No Matches",
                          systemImage: search.isEmpty ? "key.viewfinder" : "magnifyingglass")
                } description: {
                    Text(search.isEmpty ? "Add a login or secure note. It's encrypted before it leaves this device." : "Try a different search.")
                } actions: {
                    if search.isEmpty {
                        Button("New Login", systemImage: "plus") { newItem = .login }.buttonStyle(.glassProminent)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationTitle(title)
        .searchable(text: $search, prompt: "Search")
        .toolbar {
            if horizontalSizeClass == .compact {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Settings", systemImage: "gearshape") { showingSettings = true }
                        Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { Task { await store.sync() } }
                        Button("Lock", systemImage: "lock") { store.lock() }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Generator", systemImage: "dice") { showingGenerator = true }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("New Login", systemImage: "person.badge.key") { newItem = .login }.keyboardShortcut("n")
                    Button("New Secure Note", systemImage: "note.text") { newItem = .note }
                } label: {
                    Label("New Item", systemImage: "plus")
                }
                .buttonStyle(.glassProminent)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Toast(message: toast, symbol: "checkmark.circle.fill").padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func copy(_ text: String, _ what: String) {
        Clipboard.copy(text)
        withAnimation(.snappy) { toast = "\(what) copied" }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.snappy) { toast = nil }
        }
    }
}

struct ItemRow: View {
    let item: Item
    var selected = false

    var body: some View {
        HStack(spacing: 14) {
            if item.payload.kind == .note {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.yellow.gradient)
                    .frame(width: 40, height: 40)
                    .overlay { Image(systemName: "note.text").foregroundStyle(.white).font(.headline) }
            } else {
                ServiceMonogram(name: item.payload.displayTitle, size: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.payload.displayTitle).font(.headline).lineLimit(1)
                    if item.payload.favorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow) }
                }
                if !item.payload.subtitle.isEmpty {
                    Text(item.payload.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .glassEffect(selected ? .regular.tint(.accentColor.opacity(0.35)).interactive() : .regular.interactive(),
                     in: .rect(cornerRadius: 20))
    }
}

/// One item's fields, each with copy; passwords hidden until revealed; live one-time codes.
struct ItemDetailView: View {
    @Environment(PassStore.self) private var store
    let item: Item
    @State private var revealed = false
    @State private var editing = false
    @State private var toast: String?

    private var vault: VaultInfo? { store.vaults.first { $0.id == item.vaultID } }

    var body: some View {
        let p = item.payload
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 12) {
                    if p.kind == .note {
                        Image(systemName: "note.text").font(.system(size: 30)).foregroundStyle(.white)
                            .frame(width: 72, height: 72)
                            .background(.yellow.gradient, in: .rect(cornerRadius: 22, style: .continuous))
                    } else {
                        ServiceMonogram(name: p.displayTitle, size: 72)
                    }
                    Text(p.displayTitle).font(.title.weight(.bold)).multilineTextAlignment(.center)
                    if let vault { Label(vault.name, systemImage: "lock.rectangle.stack").font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(.top, 12)

                GlassEffectContainer(spacing: 12) {
                    VStack(spacing: 12) {
                        if !p.username.isEmpty { field("Username", p.username, symbol: "person") }
                        if !p.password.isEmpty {
                            field("Password", revealed ? p.password : String(repeating: "•", count: 12), symbol: "key",
                                  copyValue: p.password, monospaced: revealed) {
                                Button(revealed ? "Hide" : "Show", systemImage: revealed ? "eye.slash" : "eye") {
                                    revealed.toggle()
                                }
                                .labelStyle(.iconOnly)
                            }
                        }
                        if let code = OneTimeCode(p.totp) {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let current = code.code(at: context.date)
                                field("One-Time Code", OneTimeCode.formatted(current), symbol: "clock", copyValue: current,
                                      monospaced: true) {
                                    CountdownRing(remaining: code.secondsRemaining(at: context.date), period: code.period, size: 30)
                                }
                            }
                        }
                        ForEach(p.urls, id: \.self) { url in
                            field("Website", url, symbol: "globe") {
                                if let link = URL(string: url.contains("://") ? url : "https://\(url)") {
                                    Link(destination: link) { Image(systemName: "arrow.up.right.square") }
                                }
                            }
                        }
                        if !p.notes.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Notes", systemImage: "text.alignleft").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Text(p.notes).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(18)
                            .glassEffect(.regular, in: .rect(cornerRadius: 22))
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if vault?.canEdit == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit") { editing = true }.keyboardShortcut("e")
                }
            }
        }
        .sheet(isPresented: $editing) { ItemEditView(item: item, kind: item.payload.kind, defaultVault: item.vaultID) }
        .overlay(alignment: .bottom) {
            if let toast {
                Toast(message: toast, symbol: "checkmark.circle.fill").padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: item.id) { revealed = false }
    }

    private func field(_ label: String, _ value: String, symbol: String, copyValue: String? = nil, monospaced: Bool = false,
                       @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(value).font(monospaced ? .body.monospaced() : .body).lineLimit(2).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            accessory()
            Button("Copy \(label)", systemImage: "doc.on.doc") {
                Clipboard.copy(copyValue ?? value)
                withAnimation(.snappy) { toast = "\(label) copied" }
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    withAnimation(.snappy) { toast = nil }
                }
            }
            .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}
