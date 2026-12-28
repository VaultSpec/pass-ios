import SwiftUI
import PassCore

/// Three columns: what to show (sidebar), the matching items, and the selected item.
struct MainWindow: View {
    @Environment(PassStore.self) private var store
    @State private var browser = Browser()
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var dropTargeted = false
    @State private var spots = MacTourSpots()
    @State private var touring = false

    private var tourWho: String { store.email.isEmpty ? "vault" : store.email }

    private var selectedItem: Item? { browser.selection.flatMap { id in store.items.first { $0.id == id } } }

    var body: some View {
        @Bindable var browser = browser
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(browser: browser, spots: spots)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } content: {
            Group {
                switch browser.sidebar {
                case .shared: SharedView { browser.selection = $0.id }
                case .health:
                    PasswordHealthView { browser.selection = $0.id } onChange: { browser.editing = .init(existing: $0, type: $0.payload.type) }
                default: ItemListView(browser: browser)
                }
            }
            .macTourSpot("list", in: spots)
            .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 480)
            .onChange(of: browser.sidebar) { browser.selection = nil }
        } detail: {
            Group {
                if let item = selectedItem {
                    MacItemDetail(item: item, browser: browser)
                        .id(item.id)
                } else {
                    ContentUnavailableView("No Item Selected", systemImage: "key.viewfinder",
                                           description: Text("Choose an item, or press ⌘N to add a login."))
                }
            }
            .macTourSpot("detail", in: spots)
        }
        .overlay {
            if touring {
                GeometryReader { proxy in
                    let origin = proxy.frame(in: .global).origin
                    TourOverlay(steps: macTourSteps(browser: browser, store: store),
                                rects: spots.rects.mapValues { $0.offsetBy(dx: -origin.x, dy: -origin.y) },
                                area: proxy.size) {
                        touring = false
                        TourSeen.set(tourWho)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: touring)
        // Once per account on this Mac, shortly after the vault opens
        .task(id: tourWho) {
            guard !TourSeen.get(tourWho) else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { touring = true }
        }
        // Show the Tour Again, from Settings or the Help menu
        .onChange(of: AppServices.shared.requests.tour, initial: true) { _, asked in
            guard asked else { return }
            AppServices.shared.requests.tour = false
            touring = true
        }
        .searchable(text: $browser.search, placement: .toolbar, prompt: "Search")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(newItemGroups, id: \.0) { group in
                        Section(group.0) {
                            ForEach(group.1) { type in
                                Button { browser.newItem(type, in: store) } label: { Label(type.label, glyph: type.glyph) }
                            }
                        }
                    }
                } label: {
                    Label("New Item", systemImage: "plus")
                } primaryAction: {
                    browser.newItem(.login, in: store)
                }
                .help("New Login (⌘N). Click and hold for other kinds of item.")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { store.lock() } label: { Label("Lock", systemImage: "lock") }
                    .help("Lock (⇧⌘L)")
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsLink { Label("Settings", systemImage: "gearshape") }
                    .help("Settings, including the SSH agent (⌘,)")
            }
        }
        .onChange(of: ObjectIdentifier(browser), initial: true) { browser.copiedSecret = { [store] in store.report(.copied, $0) } }
        .focusedSceneValue(\.browser, browser)
        .focusedSceneValue(\.selectedItem, selectedItem)
        .sheet(item: $browser.editing) { request in
            MacItemEditor(request: request) { saved in browser.selection = saved.id }
        }
        .sheet(item: $browser.joining) { JoinOrgView(invite: $0) }
        .sheet(item: $browser.vaultEditor) { request in
            MacVaultEditor(vault: request.vault, org: request.org) { id in browser.sidebar = .vault(id) }
        }
        .sheet(item: $browser.sharing) { SharingView(vault: $0) }
        .sheet(item: $browser.sharingItem) { ShareItemView(item: $0) }
        // Asked for from the menu bar, perhaps before this window was there
        .onChange(of: AppServices.shared.requests.passwordHealth, initial: true) { _, asked in
            guard asked else { return }
            AppServices.shared.requests.passwordHealth = false
            browser.sidebar = .health
        }
        .onChange(of: browser.selection) { if let id = browser.selection { AppServices.shared.recents.add(id) } }
        .sheet(item: $browser.importing) { request in
            MacImportView(dropped: request.file) { vault in browser.sidebar = .vault(vault) }
        }
        .sheet(isPresented: $browser.exporting) {
            MacExportView { message in browser.show(message) }
        }
        // An export file dropped anywhere on the window starts an import.
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL, browser.importing == nil,
                  let data = try? Data(contentsOf: url) else { return false }
            browser.importing = .init(file: ImportFile(name: url.lastPathComponent, data: data))
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(.tint.opacity(0.06), in: .rect(cornerRadius: 14))
                    .overlay {
                        Label("Drop to import", systemImage: "square.and.arrow.down")
                            .font(.passTitle(.title3))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .glassEffect(.regular, in: .capsule)
                    }
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $browser.newItemPicker) {
            NewItemPicker { type in
                browser.newItemPicker = false
                browser.newItem(type, in: store)
            }
        }
        .confirmationDialog("Delete \(browser.confirmingDelete?.payload.displayTitle ?? "this item")?",
                            isPresented: Binding(get: { browser.confirmingDelete != nil },
                                                 set: { if !$0 { browser.confirmingDelete = nil } }),
                            presenting: browser.confirmingDelete) { item in
            Button("Delete", role: .destructive) {
                Task {
                    do {
                        try await store.delete(item)
                        if browser.selection == item.id { browser.selection = nil }
                    } catch {
                        browser.show(error.localizedDescription)
                    }
                }
            }
        } message: { _ in
            Text("It's removed from every device signed in to this account.")
        }
        .overlay(alignment: .bottom) {
            if let toast = browser.toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.pass(.callout, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        #if DEBUG
        .task {
            // Screenshots and UI checks: `-select GitHub` opens that item at launch.
            if let title = UserDefaults.standard.string(forKey: "select") {
                browser.selection = store.items.first { $0.payload.displayTitle == title }?.id
            }
        }
        #endif
        .onChange(of: store.items) {
            if let id = browser.selection, !store.items.contains(where: { $0.id == id }) { browser.selection = nil }
        }
    }
}

// MARK: - Sidebar

/// The mark and name at the top of the main window and Settings sidebars.
struct SidebarBrand: View {
    var body: some View {
        HStack(spacing: 10) {
            LogoBadge(size: 28)
            Text("VaultSpec Pass").font(.pass(.headline, weight: .semibold)).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("VaultSpec Pass")
        .accessibilityAddTraits(.isHeader)
    }
}

private struct SidebarView: View {
    @Environment(PassStore.self) private var store
    @Bindable var browser: Browser
    let spots: MacTourSpots

    private func count(_ selection: SidebarSelection) -> Int { store.items.filter(selection.matches).count }

    var body: some View {
        // One-time code items are under "One-Time Codes" above, with every other item that has a code
        let types = ItemType.allCases.filter { type in
            type != .oneTimeCode && store.items.contains { $0.payload.type == type }
        }
        List(selection: Binding(get: { browser.sidebar }, set: { if let value = $0 { browser.sidebar = value } })) {
            if !OrgNotices.isEmpty(store) {
                Section { OrgNotices { browser.joining = $0 } }.selectionDisabled()
            }
            Section {
                row("All Items", .icon(.squaresFour), .all)
                row("Favorites", .icon(.star), .favorites, tint: Favorite)
                if count(.codes) > 0 {
                    row("One-Time Codes", .icon(.clockCountdown), .codes, tint: ItemType.oneTimeCode.tint, spot: "side.codes")
                }
                if store.hasShared || browser.sidebar == .shared {
                    Label { Text("Shared") } icon: { SidebarIcon(image: Image(systemName: "person.2")) }
                        .badge(store.links.count(where: \.isActive) + store.sharedVaults.count).tag(SidebarSelection.shared)
                }
                // The tour's spot goes inside the tag: outside it, the list can't see the tag and the row can't be selected
                Label { Text("Password Health") } icon: { SidebarIcon(image: Image(systemName: "heart")) }
                    .macTourSpot("side.health", in: spots)
                    .tag(SidebarSelection.health)
            }
            if !types.isEmpty {
                Section("Categories") {
                    ForEach(types) { type in row(type.plural, type.glyph, .type(type), tint: type.tint) }
                }
            }
            ForEach(store.vaultGroups) { group in
                Section {
                    ForEach(group.vaults) { vault in vaultRow(vault, in: group) }
                } header: {
                    HStack {
                        Text(group.org?.name ?? "Vaults").help(group.access)
                        Spacer()
                        if group.org?.canCreateVaults != false {
                            Button { browser.vaultEditor = .init(vault: nil, org: group.org) } label: { Image(systemName: "plus") }
                                .buttonStyle(.borderless)
                                .help(group.org == nil ? "New Vault" : "New Work Vault")
                                .accessibilityLabel(group.org.map { "New Vault at \($0.name)" } ?? "New Vault")
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) { SidebarBrand() }
        .safeAreaInset(edge: .bottom) { SyncFooter() }
    }

    private func vaultRow(_ vault: VaultInfo, in group: VaultGroup) -> some View {
        row(vault.name, VaultIcon.glyph(vault.icon), .vault(vault.id),
            help: group.org?.access ?? (vault.isOwner ? "Drop items here to move them" : "Shared with you"))
            .contextMenu {
                if vault.canRename {
                    Button("Edit Vault…") { browser.vaultEditor = .init(vault: vault) }
                }
                if !vault.isPrivateWork { Button(vault.canShare ? "Share…" : "People…") { browser.sharing = vault } }
                if vault.canDelete {
                    Button("Delete Vault…", role: .destructive) { browser.vaultEditor = .init(vault: vault) }
                }
            }
            .dropDestination(for: String.self) { ids, _ in
                guard vault.canEdit else { return false }
                let moving = store.items.filter { ids.contains($0.id) && $0.vaultID != vault.id }
                for item in moving { browser.move(item, to: vault, in: store) }
                return !moving.isEmpty
            }
    }

    private func row(_ title: String, _ glyph: PassGlyph, _ selection: SidebarSelection, tint: Color? = nil,
                     help: String? = nil, spot: String? = nil) -> some View {
        Label {
            Text(title)
        } icon: {
            SidebarIcon(image: glyph.image.resizable(), tint: tint)
                .scaledToFit()
                .frame(width: 18, height: 18)
        }
            .badge(count(selection))
            .help(help ?? "")
            .macTourSpot(spots, spot)
            .tag(selection)
    }
}

/// A sidebar row's icon: in its colour, or the text's on the selected row, where the accent colour would vanish into
/// the highlight.
private struct SidebarIcon: View {
    @Environment(\.backgroundProminence) private var prominence
    let image: Image
    var tint: Color?

    var body: some View {
        image.foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary) : tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.tint))
    }
}

/// Account and sync state under the sidebar.
private struct SyncFooter: View {
    @Environment(PassStore.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            if store.isSyncing {
                ProgressView().controlSize(.small)
                Text("Syncing…")
            } else if let error = store.lastSyncError {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).lineLimit(1).help(error)
            } else {
                Image(systemName: store.isDemo ? "theatermasks" : "checkmark.icloud")
                Text(store.isDemo ? "Demo vault" : store.shownEmail).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .font(.pass(.caption))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Item list

private struct ItemListView: View {
    @Environment(PassStore.self) private var store
    @Bindable var browser: Browser

    private var title: String {
        switch browser.sidebar {
        case .all: "All Items"
        case .favorites: "Favorites"
        case .codes: "One-Time Codes"
        case .shared: "Shared"
        case .health: "Password Health"
        case .type(let type): type.plural
        case .vault(let id): store.vaults.first { $0.id == id }?.name ?? "Vault"
        }
    }

    private var items: [Item] {
        store.items
            .filter(browser.sidebar.matches)
            .filter { $0.payload.matches(browser.search) }
            .sorted { $0.payload.displayTitle.localizedStandardCompare($1.payload.displayTitle) == .orderedAscending }
    }

    var body: some View {
        let items = items
        List(selection: $browser.selection) {
            ForEach(items) { item in
                ItemRow(item: item)
                    .tag(item.id)
                    .draggable(item.id)
                    .contextMenu { menu(for: item) }
            }
        }
        .listStyle(.inset)
        .navigationTitle(title)
        .navigationSubtitle("\(items.count) item\(items.count == 1 ? "" : "s")")
        .overlay {
            if items.isEmpty {
                if browser.search.isEmpty {
                    ContentUnavailableView("Nothing Here Yet", systemImage: "tray",
                                           description: Text("Items you add appear here."))
                } else {
                    ContentUnavailableView.search(text: browser.search)
                }
            }
        }
        .onKeyPress(.return) {
            guard let id = browser.selection, let item = store.items.first(where: { $0.id == id }) else { return .ignored }
            browser.copyPassword(item)
            return .handled
        }
    }

    @ViewBuilder
    private func menu(for item: Item) -> some View {
        let p = item.payload
        Button("Open in New Window") { ItemWindow.open(item.id) }
        if store.canShare(item) { Button("Share…") { browser.sharingItem = item } }
        Divider()
        if !p.username.isEmpty { Button("Copy Username") { browser.copyUsername(item) } }
        if let (spec, _) = p.primarySecret { Button("Copy \(spec.label)") { browser.copyPassword(item) } }
        if p.oneTimeSetup != nil { Button("Copy One-Time Code") { browser.copyCode(item) } }
        if let url = p.urls.first.flatMap(websiteURL) {
            Button("Open Website") { NSWorkspace.shared.open(url) }
        }
        if store.vaults.first(where: { $0.id == item.vaultID })?.canEdit == true {
            Divider()
            Button("Edit") { browser.editing = .init(existing: item, type: p.type) }
            MoveToVaultMenu(item: item, browser: browser)
            Button("Delete…", role: .destructive) { browser.confirmingDelete = item }
        }
    }
}

private struct ItemRow: View {
    let item: Item

    var body: some View {
        let p = item.payload
        HStack(spacing: 10) {
            ItemIcon(payload: p, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.displayTitle).font(.pass(.body, weight: .medium)).lineLimit(1)
                if !p.subtitle.isEmpty {
                    Text(p.subtitle).font(.pass(.callout)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if p.favorite {
                Image(systemName: "star.fill").font(.pass(.caption)).foregroundStyle(.yellow).accessibilityLabel("Favorite")
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - New item

private struct NewItemPicker: View {
    let choose: (ItemType) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Item").font(.passTitle(.title2))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(newItemGroups, id: \.0) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.0).font(.pass(.subheadline, weight: .semibold)).foregroundStyle(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                                ForEach(group.1) { type in
                                    Button { choose(type) } label: {
                                        HStack(spacing: 10) {
                                            TypeTile(type: type, size: 30)
                                            Text(type.label).lineLimit(1)
                                            Spacer(minLength: 0)
                                        }
                                        .padding(8)
                                        .contentShape(.rect)
                                    }
                                    .buttonStyle(.plain)
                                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
                                }
                            }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
    }
}
