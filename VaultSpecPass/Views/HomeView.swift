import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import PassCore

/// Unlocked shell: layout-tiered nav matching Android `VaultHome`.
struct HomeView: View {
    @Environment(PassStore.self) private var store
    @State private var tab: VaultTab = .vault
    @State private var selectedId: Item.ID?
    @State private var filter: VaultFilter = .all
    @State private var search = ""
    @State private var creating = false
    @State private var generating = false
    @State private var editing: EditRequest?
    @State private var showingFilter = false
    @State private var pickingVault = false
    @State private var managingVaults = false
    @State private var manageAfterPicker = false
    @State private var touring = false

    private struct EditRequest: Identifiable {
        let id = UUID()
        let item: Item?
        let kind: ItemType
        var codeLink: String?
        var prefill: [String: String] = [:]
    }

    var body: some View {
        GeometryReader { geo in
            let layout = VaultLayout.of(width: geo.size.width)
            let detailOpen = layout == .compact && tab == .vault && selectedId != nil
            ZStack {
                Backdrop()
                switch layout {
                case .compact:
                    // safeAreaInset keeps every screen clear of the bar and its +
                    // so favourites and last rows are not clipped under the bar.
                    tabContent(layout: layout, showListHeader: true)
                        .environment(\.navClearance, 0)
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            if !detailOpen {
                                BottomBar(tab: $tab, onNew: openNew)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                        }
                        // The bar stays put behind the keyboard while searching
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                case .medium:
                    HStack(spacing: 0) {
                        VerticalNav(tab: $tab, onNew: openNew)
                        tabContent(layout: layout, showListHeader: true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .expanded:
                    HStack(spacing: 0) {
                        VaultSidebar(tab: $tab, filter: $filter, onNew: openNew, onManageVaults: { managingVaults = true })
                        tabContent(layout: layout, showListHeader: false)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .animation(.snappy(duration: 0.2), value: detailOpen)
        }
        .overlayPreferenceValue(TourTargetsKey.self) { anchors in
            if touring {
                GeometryReader { proxy in
                    TourOverlay(steps: tourSteps, rects: anchors.mapValues { proxy[$0] }, area: proxy.size) {
                        touring = false
                        TourSeen.set(tourWho)
                    }
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: touring)
        .task(id: tourWho) {
            guard !TourSeen.get(tourWho) else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { touring = true }
        }
        .sheet(isPresented: $creating) {
            NewItemSheet { type in
                creating = false
                editing = EditRequest(item: nil, kind: type)
            } onGenerate: {
                creating = false
                generating = true
            }
        }
        .sheet(isPresented: $generating) {
            GeneratorView(onSaveAsLogin: { prefill in
                generating = false
                editing = EditRequest(item: nil, kind: .login, prefill: prefill)
            })
        }
        .sheet(item: $editing) { req in
            ItemEditView(item: req.item, kind: req.kind, defaultVault: store.selectedVaultID, codeLink: req.codeLink,
                         prefill: req.prefill) { saved in
                tab = .vault
                // A new code shows up among the others, running
                if req.item == nil, saved.payload.type == .oneTimeCode {
                    filter = .codes
                    search = ""
                    selectedId = nil
                } else {
                    selectedId = saved.id
                }
            }
        }
        .sheet(isPresented: $showingFilter) {
            FilterSheet(filter: filter) { picked in
                filter = picked
                showingFilter = false
            }
        }
        .sheet(isPresented: $pickingVault, onDismiss: {
            if manageAfterPicker { manageAfterPicker = false; managingVaults = true }
        }) {
            VaultPickerSheet { manageAfterPicker = true }
        }
        .sheet(isPresented: $managingVaults) { VaultsView() }
        .task(id: store.pendingCodeSetup) {
            guard let link = store.pendingCodeSetup else { return }
            store.pendingCodeSetup = nil
            if let problem = OneTimeCode.problem(link) { store.lastCodeSetupError = problem; return }
            tab = .vault
            editing = EditRequest(item: nil, kind: .oneTimeCode, codeLink: link)
        }
        .alert("Can't add this code", isPresented: Binding(get: { store.lastCodeSetupError != nil },
                                                            set: { if !$0 { store.lastCodeSetupError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.lastCodeSetupError ?? "")
        }
    }

    @ViewBuilder
    private func tabContent(layout: VaultLayout, showListHeader: Bool) -> some View {
        switch tab {
        case .shared:
            SharedView { open($0) }
        case .health:
            PasswordHealthView { open($0) } onChange: { editing = EditRequest(item: $0, kind: $0.payload.type) }
        case .generator:
            GeneratorView(embedded: true, onSaveAsLogin: { prefill in
                editing = EditRequest(item: nil, kind: .login, prefill: prefill)
            })
        case .settings:
            SettingsView(embedded: true, onTour: { tab = .vault; touring = true })
        case .vault:
            VaultPane(
                filter: $filter,
                search: $search,
                selectedId: $selectedId,
                showListHeader: showListHeader,
                showingFilter: $showingFilter,
                onEdit: { item in editing = EditRequest(item: item, kind: item.payload.type) },
                onPickVault: { pickingVault = true },
                onAddCode: { editing = EditRequest(item: nil, kind: .oneTimeCode) }
            )
        }
    }

    private var tourWho: String { store.email.isEmpty ? "vault" : store.email }

    private var tourSteps: [TourStep] {
        let biometry = store.biometryName ?? "Face ID"
        return [
            TourStep(title: "A quick look around",
                     text: "Your vault is encrypted on this device before anything is synced. Here's where things are; it takes under a minute.",
                     before: { tab = .vault; selectedId = nil; filter = .all; search = ""; creating = false }),
            TourStep(title: "Find anything",
                     text: "Search titles, usernames and websites. The button on the right narrows the list to one kind of item.",
                     targets: ["search"], round: true, before: { tab = .vault; selectedId = nil }),
            TourStep(title: "Codes live with their logins",
                     text: "Codes shows every two-factor code in one place, counting down. Each one also sits on the login it belongs to, ready after the password.",
                     targets: ["chip.codes", "side.codes"]),
            TourStep(title: "Copy without opening",
                     text: "The buttons on an item copy its password or one-time code in one tap. Tap the item itself for everything else.",
                     targets: ["item.first"]),
            TourStep(title: "Add something",
                     text: "Save a login, card, API key or note, or make a strong password with the generator. It's encrypted here before it's synced.",
                     targets: ["new"], round: true),
            TourStep(title: "Password Health",
                     text: "Health points out weak and reused passwords, and checks for ones in known breaches without your passwords leaving this device.",
                     targets: ["tab.health"]),
            TourStep(title: "Make it yours",
                     text: "AutoFill, unlocking with \(biometry), vaults and your account are in Settings. You can replay this tour from there.",
                     targets: ["tab.settings"]),
        ]
    }

    private func open(_ item: Item) {
        selectedId = item.id
        tab = .vault
    }

    private func openNew() {
        tab = .vault
        creating = true
    }
}

// MARK: - Vault pane

private struct VaultPane: View {
    @Environment(PassStore.self) private var store
    @Binding var filter: VaultFilter
    @Binding var search: String
    @Binding var selectedId: Item.ID?
    var showListHeader: Bool
    @Binding var showingFilter: Bool
    var onEdit: (Item) -> Void
    var onPickVault: () -> Void
    var onAddCode: () -> Void

    private func moved(_ item: Item) {
        if store.selectedVaultID != nil { store.selectVault(item.vaultID) }
        selectedId = item.id
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 680
            let roomy = geo.size.width >= 1000
            let selected = store.items.first { $0.id == selectedId }
            if wide {
                HStack(spacing: 0) {
                    ItemListPane(
                        filter: $filter,
                        search: $search,
                        selectedId: wide ? selectedId : nil,
                        showListHeader: showListHeader,
                        showingFilter: $showingFilter,
                        onSelect: { selectedId = $0.id },
                        onPickVault: onPickVault,
                        onAddCode: onAddCode
                    )
                    .frame(width: roomy ? 420 : 360)
                    .frame(maxHeight: .infinity)
                    Group {
                        if let selected {
                            ItemDetailView(item: selected, wide: true, onBack: { selectedId = nil }, onEdit: { onEdit(selected) },
                                           onMoved: moved)
                        } else {
                            EmptyState(symbol: "shield", title: "Nothing selected",
                                       message: "Pick an item to see its details.")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .padding(Space.md)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .passCard(radius: Radius.large)
                    .padding(.trailing, Space.md)
                    .padding(.vertical, Space.md)
                }
            } else if let selected {
                ItemDetailView(item: selected, wide: false, onBack: { selectedId = nil }, onEdit: { onEdit(selected) }, onMoved: moved)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .opacity))
            } else {
                ItemListPane(
                    filter: $filter,
                    search: $search,
                    selectedId: nil,
                    showListHeader: showListHeader,
                    showingFilter: $showingFilter,
                    onSelect: { selectedId = $0.id },
                    onPickVault: onPickVault,
                    onAddCode: onAddCode
                )
            }
        }
    }
}

private struct ItemListPane: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.navClearance) private var clearance
    @Binding var filter: VaultFilter
    @Binding var search: String
    var selectedId: Item.ID?
    var showListHeader: Bool
    @Binding var showingFilter: Bool
    var onSelect: (Item) -> Void
    var onPickVault: () -> Void
    var onAddCode: () -> Void
    @State private var joining: APIClient.OrgInvite?
    @State private var toast: String?

    private var visible: [Item] {
        store.visibleItems
            .sorted { $0.payload.displayTitle.localizedCaseInsensitiveCompare($1.payload.displayTitle) == .orderedAscending }
            .filter { filter.matches($0) && $0.payload.matches(search) }
    }

    private var isType: Bool { if case .type = filter { true } else { false } }
    private var home: Bool { filter == .all && search.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let p = PassColors.current(scheme)
        ZStack(alignment: .bottom) {
            ScrollView {
                LazyVStack(spacing: 10) {
                    if showListHeader {
                        HStack(spacing: Space.sm) {
                            VaultSwitcher(action: onPickVault)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if store.isSyncing {
                                ProgressView().tint(p.text).frame(width: ControlSize.medium, height: ControlSize.medium)
                            } else {
                                RoundAction(symbol: "arrow.triangle.2.circlepath", label: "Sync now", glass: true) {
                                    Task { await store.sync() }
                                }
                            }
                            RoundAction(symbol: "lock", label: "Lock", glass: true) { store.lock() }
                        }
                        .frame(height: 72)
                    }

                    SearchPill(text: $search, results: visible.count, filterActive: isType) {
                        showingFilter = true
                    }
                    .tourTarget("search")

                    FilterChips(filter: $filter)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !OrgNotices.isEmpty(store) {
                        VStack(alignment: .leading, spacing: Space.md) { OrgNotices { joining = $0 } }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Space.lg)
                            .padding(.vertical, Space.md)
                            .passCard(radius: Radius.medium)
                    }

                    if let error = store.lastSyncError {
                        HStack(spacing: Space.md) {
                            Image(systemName: "icloud.slash").foregroundStyle(Warning)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Working offline").font(.pass(.subheadline, weight: .semibold)).foregroundStyle(p.text)
                                Text(error).font(.pass(.caption)).foregroundStyle(p.muted)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, Space.lg)
                        .padding(.vertical, Space.md)
                        .passCard(radius: Radius.medium)
                    }

                    if filter == .codes {
                        SectionTitle(title: filter.heading, action: "Add Code", onAction: onAddCode)
                            .padding(.top, Space.sm)
                        ForEach(CodeEntry.list(visible)) { entry in
                            CodeCard(entry: entry, selected: entry.item.id == selectedId, onCopy: { copy(entry.item, "Code", $0) },
                                     onOpen: { onSelect(entry.item) })
                        }
                        if visible.isEmpty {
                            EmptyState(symbol: search.isEmpty ? "timer" : "magnifyingglass",
                                       title: search.isEmpty ? "No one-time codes yet" : "No matches",
                                       message: search.isEmpty
                                           ? "Scan the QR code a site shows when you turn on two-factor sign-in, or add a setup key to a login."
                                           : "Try a different search.")
                                .padding(.top, Space.lg)
                        }
                    } else if visible.isEmpty {
                        EmptyState(
                            symbol: search.isEmpty ? "shield" : "magnifyingglass",
                            title: search.isEmpty ? "Nothing here yet" : "No matches",
                            message: search.isEmpty
                                ? (store.selectedVaultID != nil ? "This vault is empty. Tap + to add something to it."
                                   : "Tap + to add a login, card, API key or note. It's encrypted on this device before it's synced.")
                                : "Try a different search."
                        )
                        .padding(.top, Space.lg)
                    } else {
                        let favorites = visible.filter(\.payload.favorite)
                        let firstRow = home && !favorites.isEmpty ? "fav-\(favorites[0].id)" : "all-\(visible[0].id)"
                        if home, !favorites.isEmpty {
                            SectionTitle(title: "Favorites",
                                         action: favorites.count > 3 ? "See All" : nil,
                                         onAction: favorites.count > 3 ? { filter = .favorites } : nil)
                            .padding(.top, Space.sm)
                            // Prefixed ids so the same item can appear under Favorites and All Items
                            // (LazyVStack collapses duplicate ForEach identities otherwise).
                            ForEach(favorites.prefix(3).map { ListRow(id: "fav-\($0.id)", item: $0) }) { row in
                                ItemCard(item: row.item, selected: row.item.id == selectedId, onCopy: { copy(row.item, $0, $1) },
                                         onSelect: { onSelect(row.item) })
                                .tourTarget("item.first", on: row.id == firstRow)
                            }
                        }
                        SectionTitle(title: home ? "All Items" : filter.heading, action: "\(visible.count)")
                            .padding(.top, Space.sm)
                        ForEach(visible.map { ListRow(id: "all-\($0.id)", item: $0) }) { row in
                            ItemCard(item: row.item, selected: row.item.id == selectedId, onCopy: { copy(row.item, $0, $1) },
                                     onSelect: { onSelect(row.item) })
                            .tourTarget("item.first", on: row.id == firstRow)
                        }
                    }
                }
                .padding(.horizontal, Space.lg)
                .padding(.bottom, max(clearance, Space.xl))
            }
            .scrollDismissesKeyboard(.interactively)

            if let toast {
                Toast(message: toast, symbol: "checkmark.circle.fill")
                    .padding(.bottom, max(clearance, Space.lg))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Not on the notice: that goes away once the invitation is answered, and would take the sheet with it
        .sheet(item: $joining) { JoinOrgView(invite: $0) }
    }

    private func copy(_ item: Item, _ label: String, _ value: String) {
        Clipboard.copy(value)
        store.report(.copied, item)
        withAnimation(.snappy) { toast = "\(label) copied" }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.snappy) { toast = nil }
        }
    }
}

/// Unique row identity for LazyVStack when an item is listed in more than one section.
private struct ListRow: Identifiable {
    let id: String
    let item: Item
}

struct ItemCard: View {
    let item: Item
    var selected = false
    var onCopy: (String, String) -> Void
    var onSelect: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        let pl = item.payload
        Button(action: onSelect) {
            HStack(spacing: 14) {
                ItemIcon(payload: pl, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(pl.displayTitle)
                            .font(.pass(.body, weight: .semibold))
                            .foregroundStyle(p.text)
                            .lineLimit(1)
                        if pl.favorite {
                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(Favorite)
                        }
                    }
                    Text(pl.subtitle.isEmpty ? pl.type.label : pl.subtitle)
                        .font(.pass(.caption))
                        .foregroundStyle(p.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if pl.oneTimeSetup != nil {
                    RoundAction(symbol: "clock", label: "Copy one-time code", tint: p.text) {
                        if let setup = pl.oneTimeSetup, let code = OneTimeCode(setup) {
                            onCopy("One-time code", code.code())
                        }
                    }
                }
                if let secret = pl.primarySecret {
                    RoundAction(symbol: "doc.on.doc", label: "Copy \(secret.0.label)", tint: p.text) {
                        onCopy(secret.0.label, secret.1)
                    }
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, Space.sm)
            .padding(.vertical, 14)
            .passCard(radius: Radius.medium, selected: selected)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Sheets

struct FilterSheet: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let filter: VaultFilter
    var onPick: (VaultFilter) -> Void

    private var types: [ItemType] {
        VaultFilter.types(in: store.visibleItems)
    }

    var body: some View {
        let p = PassColors.current(scheme)
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.xs) {
                    sheetRow("All Items", "\(store.visibleItems.count)", selected: filter == .all, symbol: "square.grid.2x2") {
                        onPick(.all)
                    }
                    let codes = store.visibleItems.filter(VaultFilter.codes.matches).count
                    if codes > 0 {
                        sheetRow("Codes", "\(codes)", selected: filter == .codes, symbol: "timer") { onPick(.codes) }
                    }
                    let fav = store.visibleItems.filter(\.payload.favorite).count
                    if fav > 0 {
                        sheetRow("Favorites", "\(fav)", selected: filter == .favorites, symbol: "star.fill", tint: Favorite) {
                            onPick(.favorites)
                        }
                    }
                    ForEach(types) { t in
                        let count = store.visibleItems.filter { $0.payload.type == t }.count
                        Button {
                            onPick(.type(t))
                        } label: {
                            HStack(spacing: Space.md) {
                                TypeTile(type: t, size: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.plural).font(.pass(.body, weight: .semibold)).foregroundStyle(p.text)
                                    Text("\(count)").font(.pass(.caption)).foregroundStyle(p.muted)
                                }
                                Spacer()
                                if filter == .type(t) {
                                    Image(systemName: "checkmark").foregroundStyle(p.text)
                                }
                            }
                            .padding(.horizontal, Space.lg)
                            .padding(.vertical, Space.md)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(Space.lg)
            }
            .background { Backdrop() }
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .safeAreaInset(edge: .top) {
                Text("Show one kind of item.")
                    .font(.pass(.footnote))
                    .foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.lg)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func sheetRow(_ title: String, _ subtitle: String, selected: Bool, symbol: String, tint: Color? = nil,
                          action: @escaping () -> Void) -> some View {
        let p = PassColors.current(scheme)
        return Button(action: action) {
            HStack(spacing: Space.md) {
                Image(systemName: symbol)
                    .foregroundStyle(tint ?? p.text)
                    .frame(width: 44, height: 44)
                    .background(p.well, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.pass(.body, weight: .semibold)).foregroundStyle(p.text)
                    Text(subtitle).font(.pass(.caption)).foregroundStyle(p.muted)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(p.text) }
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.md)
        }
        .buttonStyle(.plain)
    }
}

struct NewItemSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    var onPick: (ItemType) -> Void
    var onGenerate: () -> Void

    var body: some View {
        let p = PassColors.current(scheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    Button {
                        dismiss()
                        onGenerate()
                    } label: {
                        HStack(spacing: Space.md) {
                            Image(systemName: "wand.and.stars").font(.system(size: 18, weight: .semibold)).foregroundStyle(p.link)
                                .frame(width: 44, height: 44).background(p.well, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Generator").font(.pass(.body, weight: .semibold)).foregroundStyle(p.text)
                                Text("Make a password, username or PIN").font(.pass(.caption)).foregroundStyle(p.muted)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, Space.lg)
                        .padding(.vertical, Space.md)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .passCard(radius: Radius.medium)
                    .padding(.horizontal, Space.lg)
                    ForEach(newItemGroups, id: \.0) { group, types in
                        Text(group)
                            .font(.pass(.subheadline, weight: .semibold))
                            .foregroundStyle(p.muted)
                            .padding(.horizontal, Space.lg)
                        VStack(spacing: 0) {
                            ForEach(types) { type in
                                Button {
                                    onPick(type)
                                    dismiss()
                                } label: {
                                    HStack(spacing: Space.md) {
                                        TypeTile(type: type, size: 44)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(type.label).font(.pass(.body, weight: .semibold)).foregroundStyle(p.text)
                                            Text(type.blurb).font(.pass(.caption)).foregroundStyle(p.muted).lineLimit(2)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, Space.lg)
                                    .padding(.vertical, Space.md)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .passCard(radius: Radius.medium)
                        .padding(.horizontal, Space.lg)
                    }
                }
                .padding(.vertical, Space.lg)
            }
            .background { Backdrop() }
            .navigationTitle("New item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .safeAreaInset(edge: .top) {
                Text("Choose what you're saving. Any item can hold extra fields and sections.")
                    .font(.pass(.footnote))
                    .foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.lg)
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Detail

struct ItemDetailView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let item: Item
    var wide = false
    var onBack: (() -> Void)?
    var onEdit: (() -> Void)?
    var onMoved: ((Item) -> Void)?
    @State private var revealed: Set<String> = []
    @State private var toast: String?
    @State private var moving = false
    @State private var sharing = false
    @State private var opening: String?
    @State private var preview: URL?
    @State private var fileError: String?
    @State private var confirmingKeyExport = false
    @State private var exportingKey = false
    @State private var removingPasskey: Passkey?

    private var vault: VaultInfo? { store.vaults.first { $0.id == item.vaultID } }

    var body: some View {
        let p = item.payload.promotingLegacyCardType()
        let colors = PassColors.current(scheme)
        VStack(spacing: 0) {
            HStack(spacing: Space.sm) {
                if let onBack, !wide {
                    RoundAction(symbol: "chevron.left", label: "Back", glass: true, action: onBack)
                }
                Spacer()
                if store.canShare(item) {
                    RoundAction(symbol: "square.and.arrow.up", label: "Share", glass: true) { sharing = true }
                }
                if vault?.canEdit == true {
                    if store.vaults.contains(where: { $0.canEdit && $0.id != item.vaultID }) {
                        RoundAction(symbol: "folder", label: "Move to Vault", glass: true) { moving = true }
                    }
                    RoundAction(symbol: "pencil", label: "Edit", glass: true) { onEdit?() }
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 56)

            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 12) {
                        ItemIcon(payload: p, size: 72)
                        Text(p.displayTitle).font(.passTitle(.title)).foregroundStyle(colors.text).multilineTextAlignment(.center)
                        HStack(spacing: 6) {
                            Text(p.type.label).foregroundStyle(p.type.tint)
                            if let vault {
                                Text("·")
                                Text(vault.name)
                            }
                        }
                        .font(.pass(.footnote, weight: .medium))
                        .foregroundStyle(colors.muted)
                    }
                    .padding(.top, 8)

                    VStack(spacing: 12) {
                        ForEach(Array(p.filledFields.enumerated()), id: \.offset) { _, pair in
                            detailField(spec: pair.0, value: pair.1)
                        }
                        if p.type == .sshKey { sshKeySection(p) }
                        if p.type == .environment { environmentSection(p) }
                        ForEach(p.urls, id: \.self) { url in
                            field("Website", url, style: .website) {
                                if let link = URL(string: url.contains("://") ? url : "https://\(url)") {
                                    Link(destination: link) { Image(systemName: "arrow.up.right.square") }
                                }
                            }
                        }
                        if !p.passkeys.isEmpty { passkeysSection(p.passkeys) }
                        ForEach(Array(p.customSections.enumerated()), id: \.offset) { _, section in
                            let (name, fields) = section
                            if !name.isEmpty {
                                Text(name)
                                    .font(.pass(.caption, weight: .semibold))
                                    .foregroundStyle(colors.muted)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 4)
                            }
                            ForEach(fields) { custom in
                                detailCustom(custom)
                            }
                        }
                        if !p.attachments.isEmpty { filesSection(p.attachments) }
                        if !p.notes.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                FieldLabel(text: "Notes", style: .notes).font(.pass(.caption, weight: .semibold))
                                Text(p.notes).font(.pass(.body)).textSelection(.enabled).foregroundStyle(colors.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(18)
                            .passCard(radius: 22)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .background { if !wide { Backdrop() } }
        .overlay(alignment: .bottom) {
            if let toast {
                Toast(message: toast, symbol: "checkmark.circle.fill").padding(.bottom, 24)
            }
        }
        .onChange(of: item.id) { revealed = []; fileError = nil }
        .quickLookPreview($preview)
        .sheet(isPresented: $sharing) { ShareItemView(item: item) }
        .sheet(isPresented: $moving) {
            MoveItemSheet(item: item) { moved in onMoved?(moved) }
        }
        .confirmationDialog("Save the private key to a file?", isPresented: $confirmingKeyExport, titleVisibility: .visible) {
            Button("Save") { exportingKey = true }
        } message: {
            Text("Anyone who gets the file can use this key. It's saved without the vault's encryption"
                 + (item.payload.text("passphrase").isEmpty ? "." : " (the key's own passphrase still protects it).")
                 + " Delete it when you're done.")
        }
        .confirmationDialog("Remove this passkey?", isPresented: Binding(
            get: { removingPasskey != nil }, set: { if !$0 { removingPasskey = nil } }
        ), titleVisibility: .visible, presenting: removingPasskey) { key in
            Button("Remove Passkey", role: .destructive) { remove(key) }
        } message: { key in
            Text("You won't be able to sign in to \(key.rpID) with it any more. Remove it from your account on the site too.")
        }
        .fileExporter(isPresented: $exportingKey, document: SSHKeyFile(text: item.payload.text("private_key")),
                      contentType: .data, defaultFilename: SSHKeys.fileName(item.payload.text("public_key"))) { result in
            if case .success = result { store.report(.copied, item); withAnimation(.snappy) { toast = "Private key saved" } }
        }
    }

    /// Passkeys on this login: who they sign in as, and where.
    private func passkeysSection(_ keys: [Passkey]) -> some View {
        let colors = PassColors.current(scheme)
        return VStack(alignment: .leading, spacing: 4) {
            FieldLabel(text: keys.count == 1 ? "Passkey" : "Passkeys", style: .passkey, glyph: 18).font(.pass(.caption, weight: .semibold))
                .padding(.horizontal, 18).padding(.top, 14)
            ForEach(keys) { key in
                HStack(spacing: 14) {
                    Image(systemName: "person.badge.key.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(colors.link)
                        .frame(width: 40, height: 40)
                        .background(colors.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(key.userDisplayName.isEmpty ? (key.userName.isEmpty ? "Passkey" : key.userName) : key.userDisplayName)
                            .font(.pass(.body, weight: .semibold)).foregroundStyle(colors.text).lineLimit(1)
                        Text([key.rpName.isEmpty || key.rpName == key.rpID ? key.rpID : "\(key.rpName) (\(key.rpID))",
                              key.created.map { "Created \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.pass(.caption)).foregroundStyle(colors.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if vault?.canEdit == true {
                        RoundAction(symbol: "minus.circle", label: "Remove passkey", tint: colors.muted) { removingPasskey = key }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
            }
        }
        .padding(.bottom, 8)
        .passCard(radius: 22)
    }

    private func remove(_ key: Passkey) {
        var payload = item.payload
        payload.passkeys.removeAll { $0.id == key.id }
        Task {
            do {
                _ = try await store.save(payload, existing: item, vaultID: item.vaultID)
                withAnimation(.snappy) { toast = "Passkey removed" }
            } catch {
                fileError = error.localizedDescription
            }
        }
    }

    /// Attached files: tap to decrypt and preview; share to save or send a copy.
    private func filesSection(_ files: [Attachment]) -> some View {
        let colors = PassColors.current(scheme)
        return VStack(alignment: .leading, spacing: 4) {
            Text("Files").font(.pass(.caption, weight: .semibold)).foregroundStyle(colors.muted)
                .padding(.horizontal, 18).padding(.top, 14)
            ForEach(files) { file in
                AttachmentRow(name: file.name, mime: file.mime, detail: formatBytes(file.size), busy: opening == file.id,
                              onTap: { open(file) { preview = $0 } }) {
                    RoundAction(symbol: "square.and.arrow.up", label: "Share \(file.name)") {
                        open(file) { url in share(url) }
                    }
                }
            }
            ErrorText(message: fileError).padding(.horizontal, 18)
        }
        .padding(.bottom, 8)
        .passCard(radius: 22)
    }

    private func open(_ file: Attachment, then: @escaping (URL) -> Void) {
        guard opening == nil else { return }
        opening = file.id
        fileError = nil
        Task {
            defer { opening = nil }
            do { then(try await store.open(file, in: item)) } catch { fileError = error.localizedDescription }
        }
    }

    private func share(_ url: URL) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
        top.present(sheet, animated: true)
    }

    /// An Environment's variables; hidden ones reveal one at a time.
    @ViewBuilder
    private func environmentSection(_ p: ItemPayload) -> some View {
        ForEach(p.variables) { variable in
            let key = "env:" + variable.key
            let show = !variable.secret || revealed.contains(key)
            field(variable.key, show ? variable.value : String(repeating: "•", count: 12),
                  style: variable.secret ? .secret : .text, copyValue: variable.value, secret: variable.secret, monospaced: true) {
                if variable.secret {
                    RoundAction(symbol: show ? "eye.slash" : "eye", label: show ? "Hide" : "Show") {
                        if show { revealed.remove(key) } else { reveal(key) }
                    }
                }
            }
        }
    }

    /// Type, fingerprint, and ways to hand the key to a server or another computer.
    @ViewBuilder
    private func sshKeySection(_ p: ItemPayload) -> some View {
        let publicKey = p.text("public_key").trimmingCharacters(in: .whitespacesAndNewlines)
        if let info = SSHKeys.describe(publicKey) {
            field("Type", info, style: .secret)
        }
        if let fingerprint = SSHKeys.fingerprint(publicKey) {
            field("Fingerprint", fingerprint, style: .secret, monospaced: true)
        }
        HStack(spacing: Space.sm) {
            if !publicKey.isEmpty {
                ShareLink(item: publicKey) {
                    Label("Share Public Key", systemImage: "square.and.arrow.up")
                        .font(.pass(.body, weight: .semibold))
                        .foregroundStyle(PassColors.current(scheme).text)
                        .frame(maxWidth: .infinity)
                        .frame(height: ControlSize.large)
                        .passPill()
                }
                .buttonStyle(.plain)
            }
            if !p.text("private_key").isEmpty {
                SecondaryButton(title: "Save Private Key", symbol: "square.and.arrow.down") { confirmingKeyExport = true }
            }
        }
    }

    @ViewBuilder
    private func detailField(spec: FieldSpec, value: String) -> some View {
        switch spec.kind {
        case .totp:
            if let code = OneTimeCode(value) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let current = code.code(at: context.date)
                    field(spec.label, OneTimeCode.formatted(current), style: .code, copyValue: current, monospaced: true) {
                        CountdownRing(remaining: code.secondsRemaining(at: context.date), period: code.period, size: 30)
                    }
                }
            } else {
                field(spec.label, value, style: .of(key: spec.key, kind: spec.kind))
            }
        case .concealed, .concealedMultiline:
            let show = revealed.contains(spec.key)
            let display = show ? (spec.key == "number" ? ItemPayload.groupCardNumber(value) : value)
                : String(repeating: "•", count: min(12, max(8, value.count)))
            field(spec.label, display, style: .of(key: spec.key, kind: spec.kind), copyValue: value, secret: true, monospaced: show) {
                RoundAction(symbol: show ? "eye.slash" : "eye", label: show ? "Hide" : "Show") {
                    if show { revealed.remove(spec.key) } else { reveal(spec.key) }
                }
            }
        default:
            field(spec.label, value, style: .of(key: spec.key, kind: spec.kind, value: value), monospaced: spec.kind == .number)
        }
    }

    @ViewBuilder
    private func detailCustom(_ custom: CustomField) -> some View {
        switch custom.kind {
        case .totp:
            if let code = OneTimeCode(custom.value) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let current = code.code(at: context.date)
                    field(custom.label, OneTimeCode.formatted(current), style: .code, copyValue: current, monospaced: true) {
                        CountdownRing(remaining: code.secondsRemaining(at: context.date), period: code.period, size: 30)
                    }
                }
            } else {
                field(custom.label, custom.value, style: .of(kind: custom.kind))
            }
        case .concealed, .concealedMultiline:
            let key = "custom:\(custom.id)"
            let show = revealed.contains(key)
            field(custom.label, show ? custom.value : String(repeating: "•", count: 12),
                  style: .of(kind: custom.kind), copyValue: custom.value, secret: true, monospaced: show) {
                RoundAction(symbol: show ? "eye.slash" : "eye", label: show ? "Hide" : "Show") {
                    if show { revealed.remove(key) } else { reveal(key) }
                }
            }
        default:
            field(custom.label, custom.value, style: .of(kind: custom.kind))
        }
    }

    private func reveal(_ key: String) {
        revealed.insert(key)
        store.report(.viewed, item)
    }

    private func field(_ label: String, _ value: String, style: FieldStyle, copyValue: String? = nil, secret: Bool = false, monospaced: Bool = false,
                       @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        let colors = PassColors.current(scheme)
        return HStack(spacing: 14) {
            if style.logo != nil { FieldGlyph(style: style, size: 34) }
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.pass(.caption, weight: .semibold)).foregroundStyle(colors.muted)
                Text(value)
                    .font(monospaced ? .passMono(.body) : .pass(.body))
                    .foregroundStyle(colors.text)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            accessory()
            RoundAction(symbol: "doc.on.doc", label: "Copy \(label)", tint: colors.link) {
                Clipboard.copy(copyValue ?? value)
                if secret || style == .code { store.report(.copied, item) }
                withAnimation(.snappy) { toast = "\(label) copied" }
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    withAnimation(.snappy) { toast = nil }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .passCard(radius: 22)
    }
}
