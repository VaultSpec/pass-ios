import SwiftUI
import PassCore

/// Unlocked destinations, matching Android `Tab`.
enum VaultTab: String, CaseIterable, Identifiable {
    case vault, codes, shared, health, generator, settings
    var id: String { rawValue }
    var label: String {
        switch self {
        case .vault: "Vault"
        case .codes: "Codes"
        case .shared: "Shared"
        case .health: "Health"
        case .generator: "Generator"
        case .settings: "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .vault: "house.fill"
        case .codes: "timer"
        case .shared: "person.2.fill"
        case .health: "heart.fill"
        case .generator: "lock.fill"
        case .settings: "person.fill"
        }
    }

    /// The bar and rail. Shared is there once something is; the generator opens from +.
    static func bar(_ store: PassStore, current: VaultTab) -> [VaultTab] {
        [.vault, .codes] + (store.hasShared || current == .shared ? [.shared] : []) + [.health, .settings]
    }

    static func sidebar(_ store: PassStore, current: VaultTab) -> [VaultTab] {
        allCases.filter { $0 != .shared || store.hasShared || current == .shared }
    }
}

/// Category filter for the item list.
enum VaultFilter: Hashable {
    case all, favorites, type(ItemType)

    var heading: String {
        switch self {
        case .all: "Results"
        case .favorites: "Favorites"
        case .type(let t): t.plural
        }
    }

    func matches(_ item: Item) -> Bool {
        switch self {
        case .all: true
        case .favorites: item.payload.favorite
        case .type(let t): item.payload.type == t
        }
    }
}


enum VaultLayout {
    case compact, medium, expanded

    static func of(width: CGFloat) -> VaultLayout {
        if width >= 1000 { return .expanded }
        if width >= 600 { return .medium }
        return .compact
    }
}

private struct NavClearanceKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var navClearance: CGFloat {
        get { self[NavClearanceKey.self] }
        set { self[NavClearanceKey.self] = newValue }
    }
}

/// Space reserved under scroll content for the larger iOS floating nav + home indicator.
let vaultNavClearance: CGFloat = 148

/// App logo in a circle: white mark on the Ember→Magenta tile (same as Android `LogoCircle`).
struct LogoCircle: View {
    var size: CGFloat = 40

    var body: some View {
        LogoMark()
            .foregroundStyle(.white)
            .frame(width: size * 0.62, height: size * 0.62)
            .frame(width: size, height: size)
            .background(LogoGradient.fill, in: Circle())
            .accessibilityHidden(true)
    }
}

/// Circular icon button used in headers and item cards.
struct RoundAction: View {
    let symbol: String
    var label: String
    var tint: Color?
    var bordered = false
    var filled = false
    /// Liquid Glass disc for chrome that sits over the spotlight backdrop.
    var glass = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(filled ? p.onAccent : (tint ?? p.text))
                .frame(width: ControlSize.medium, height: ControlSize.medium)
                .background {
                    if filled {
                        Circle().fill(p.accent)
                    } else if glass {
                        Circle().fill(.clear)
                    } else if bordered {
                        Circle().fill(p.surface)
                    }
                }
                .overlay {
                    if bordered && !glass {
                        Circle().strokeBorder(
                            p.dark
                                ? AnyShapeStyle(LinearGradient(
                                    colors: [Color.white.opacity(0.10), Color.white.opacity(0.02)],
                                    startPoint: .top, endPoint: .bottom))
                                : AnyShapeStyle(p.outline),
                            lineWidth: 1
                        )
                    }
                }
                .modifier(GlassCircleIfNeeded(enabled: glass && !filled))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct GlassCircleIfNeeded: ViewModifier {
    var enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content
        }
    }
}

/// Ember "+" disc nested in a Liquid Glass ring (sized for comfortable iOS touch targets).
struct PlusButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(p.onAccent)
                .frame(width: 56, height: 56)
                .background(BrandGradient.fill, in: Circle())
                .padding(8)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New item")
    }
}

private struct NavDot: View {
    let tab: VaultTab
    var selected: Bool
    var size: CGFloat = 52
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        Button(action: action) {
            Image(systemName: tab.symbol)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(selected ? p.onAccent : p.text.opacity(0.92))
                .frame(width: size, height: size)
                .background {
                    if selected {
                        Circle().fill(p.accent)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Phone: Liquid Glass pill of tabs + Ember Plus — Apple chrome over zinc content.
struct FloatingNav: View {
    @Environment(PassStore.self) private var store
    @Binding var tab: VaultTab
    let onNew: () -> Void

    var body: some View {
        let tabs = VaultTab.bar(store, current: tab)
        // A fifth tab still has to fit beside + on the narrowest iPhone
        let tight = tabs.count > 4
        HStack(alignment: .center, spacing: tight ? Space.sm : Space.md) {
            HStack(spacing: tight ? 2 : 6) {
                ForEach(tabs) { t in
                    NavDot(tab: t, selected: t == tab, size: tight ? 47 : 52) { tab = t }
                }
            }
            .padding(tight ? 6 : 8)
            .glassEffect(.regular.interactive(), in: .capsule)
            PlusButton(action: onNew)
        }
        .padding(.horizontal, Space.lg)
    }
}

/// Tablet: vertical rail.
struct VerticalNav: View {
    @Environment(PassStore.self) private var store
    @Binding var tab: VaultTab
    let onNew: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: Space.md) {
            LogoCircle(size: 44)
            Spacer(minLength: 0)
            VStack(spacing: 4) {
                ForEach(VaultTab.bar(store, current: tab)) { t in
                    NavDot(tab: t, selected: t == tab) { tab = t }
                }
            }
            .padding(6)
            .glassEffect(.regular.interactive(), in: .capsule)
            PlusButton(action: onNew)
            Spacer(minLength: 0)
            RoundAction(symbol: "lock", label: "Lock", glass: true) { store.lock() }
        }
        .frame(width: 92)
        .padding(.vertical, Space.lg)
    }
}

/// Large screens: logo, New Item, tabs, categories, Lock.
struct VaultSidebar: View {
    @Environment(PassStore.self) private var store
    @Binding var tab: VaultTab
    @Binding var filter: VaultFilter
    let onNew: () -> Void
    var onManageVaults: () -> Void = {}
    @Environment(\.colorScheme) private var scheme

    private var typesWithItems: [ItemType] {
        ItemType.creatable.filter { t in store.visibleItems.contains { $0.payload.type == t } }
    }

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.md) {
                LogoCircle(size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("VaultSpec Pass").font(.title3.weight(.semibold)).foregroundStyle(p.text)
                    Text(store.email).font(.caption).foregroundStyle(p.muted).lineLimit(1)
                }
            }
            .padding(.bottom, Space.lg)

            PrimaryButton(title: "New Item", action: onNew)
                .padding(.bottom, Space.lg)

            ScrollView {
                VStack(spacing: Space.xs) {
                    ForEach(VaultTab.sidebar(store, current: tab)) { t in
                        SidebarItem(
                            label: t == .health ? "Password Health" : t.label,
                            symbol: .system(t.symbol),
                            count: nil,
                            selected: t == tab && (t != .vault || filter == .all)
                        ) {
                            tab = t
                            if t == .vault { filter = .all }
                        }
                    }

                    HStack {
                        Text("Vaults")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(p.muted)
                        Spacer()
                        Button("Manage", action: onManageVaults)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(p.text)
                    }
                    .padding(.leading, Space.lg)
                    .padding(.trailing, Space.sm)
                    .padding(.top, Space.xl)
                    .padding(.bottom, Space.sm)
                    SidebarItem(label: "All Vaults", symbol: "square.grid.2x2", count: store.items.count,
                                selected: tab == .vault && store.selectedVaultID == nil) {
                        tab = .vault
                        store.selectVault(nil)
                    }
                    ForEach(store.vaultGroups) { group in
                        if let org = group.org {
                            Text(org.name).font(.caption.weight(.semibold)).foregroundStyle(p.muted).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, Space.lg)
                                .padding(.top, Space.md)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityHint(org.access)
                        }
                        ForEach(group.vaults) { v in
                            SidebarItem(label: v.name, symbol: VaultIcon.glyph(v.icon), count: store.items.filter { $0.vaultID == v.id }.count,
                                        selected: tab == .vault && store.selectedVaultID == v.id) {
                                tab = .vault
                                store.selectVault(v.id)
                            }
                        }
                    }

                    Text("Categories")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, Space.lg)
                        .padding(.top, Space.xl)
                        .padding(.bottom, Space.sm)

                    let fav = store.visibleItems.filter(\.payload.favorite).count
                    if fav > 0 {
                        SidebarItem(label: "Favorites", symbol: "star.fill", count: fav,
                                    selected: tab == .vault && filter == .favorites, tint: Favorite) {
                            tab = .vault
                            filter = .favorites
                        }
                    }
                    ForEach(typesWithItems) { t in
                        let count = store.visibleItems.filter { $0.payload.type == t }.count
                        SidebarItem(label: t.plural, symbol: t.glyph, count: count,
                                    selected: tab == .vault && filter == .type(t), tint: t.tint) {
                            tab = .vault
                            filter = .type(t)
                        }
                    }
                }
            }

            SecondaryButton(title: "Lock", symbol: "lock") { store.lock() }
                .padding(.top, Space.md)
        }
        .padding(Space.lg)
        .frame(width: 272, alignment: .topLeading)
    }
}

struct SidebarItem: View {
    let label: String
    let symbol: PassGlyph
    var count: Int?
    var selected: Bool
    var tint: Color?
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        Button(action: action) {
            HStack(spacing: Space.md) {
                symbol.view(size: 15)
                    .foregroundStyle(selected ? p.onAccent : (tint ?? p.text))
                    .frame(width: 18)
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? p.onAccent : p.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let count {
                    Text("\(count)")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(selected ? p.onAccent : p.muted)
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 46)
            .background(selected ? p.accent : Color.clear, in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Search + filter tune control.
struct SearchPill: View {
    @Binding var text: String
    var results: Int
    var filterActive: Bool
    let onFilter: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        HStack(spacing: Space.md) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(p.text)
            TextField("Search", text: $text)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(p.text)
            if !text.isEmpty {
                Text("\(results)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(p.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(p.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                RoundAction(symbol: "xmark", label: "Clear search") { text = "" }
            }
            Button(action: onFilter) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(filterActive ? p.onAccent : p.text)
                    .frame(width: ControlSize.medium, height: ControlSize.medium)
                    .background(filterActive ? p.accent : p.raised, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter")
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .frame(height: ControlSize.large)
        .passPill()
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(focused ? p.accent : Color.clear, lineWidth: 1.5)
        }
    }
}

struct SectionTitle: View {
    let title: String
    var action: String?
    var onAction: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        HStack {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(p.muted)
            Spacer()
            if let action {
                if let onAction {
                    Button(action, action: onAction)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(p.accentText)
                        .buttonStyle(.plain)
                } else {
                    Text(action)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(p.muted)
                }
            }
        }
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: Space.md) {
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(p.muted)
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(p.text)
            Text(message)
                .font(.callout)
                .foregroundStyle(p.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.xl)
        .frame(maxWidth: 360)
    }
}

/// Scrollable form page with solid card groups (replaces system Form).
struct FormPage<Content: View>: View {
    var title: String
    var onClose: (() -> Void)?
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: 0) {
            HStack {
                if let onClose {
                    RoundAction(symbol: "xmark", label: "Close", bordered: true, action: onClose)
                }
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(p.text)
                    .frame(maxWidth: .infinity)
                if onClose != nil {
                    Color.clear.frame(width: ControlSize.medium, height: ControlSize.medium)
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 64)
            ScrollView {
                VStack(spacing: Space.lg) {
                    content
                }
                .padding(Space.lg)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background { Backdrop() }
    }
}

struct FormCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .passCard(radius: Radius.medium)
    }
}

/// Label over a borderless field inside a form card.
struct FormRow<Trailing: View>: View {
    let label: String
    @Binding var text: String
    var secret = false
    var multiline = false
    var monospace = false
    var keyboard: UIKeyboardType = .default
    @ViewBuilder var trailing: () -> Trailing

    @State private var reveal = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.fieldStyle) private var style

    init(
        label: String,
        text: Binding<String>,
        secret: Bool = false,
        multiline: Bool = false,
        monospace: Bool = false,
        keyboard: UIKeyboardType = .default,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.label = label
        self._text = text
        self.secret = secret
        self.multiline = multiline
        self.monospace = monospace
        self.keyboard = keyboard
        self.trailing = trailing
    }

    var body: some View {
        let p = PassColors.current(scheme)
        HStack(alignment: .center, spacing: Space.sm) {
            if let style, style.logo != nil { FieldGlyph(style: style, size: 30) }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(label)
                    .font(.pass(.caption, weight: .semibold))
                    .foregroundStyle(focused ? p.text : p.muted)
                Group {
                    if secret && !reveal {
                        SecureField("", text: $text, prompt: Text("").foregroundStyle(p.faint))
                    } else if multiline {
                        TextField("", text: $text, axis: .vertical)
                            .lineLimit(2...8)
                            .font(monospace || (secret && reveal) ? .body.monospaced() : .pass(.body))
                    } else {
                        TextField("", text: $text, prompt: Text("").foregroundStyle(p.faint))
                            .keyboardType(keyboard)
                            .font(monospace || (secret && reveal) ? .body.monospaced() : .pass(.body))
                    }
                }
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(p.text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if secret {
                RoundAction(symbol: reveal ? "eye.slash" : "eye", label: reveal ? "Hide" : "Show") {
                    reveal.toggle()
                }
            }
            trailing()
        }
        .padding(.leading, Space.lg)
        .padding(.trailing, Space.sm)
        .padding(.vertical, Space.md)
    }
}

extension FormRow where Trailing == EmptyView {
    init(
        label: String,
        text: Binding<String>,
        secret: Bool = false,
        multiline: Bool = false,
        monospace: Bool = false,
        keyboard: UIKeyboardType = .default
    ) {
        self.init(label: label, text: text, secret: secret, multiline: multiline, monospace: monospace, keyboard: keyboard) {
            EmptyView()
        }
    }
}

struct FormAddRow: View {
    let label: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        Button(action: action) {
            HStack(spacing: Space.md) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(p.onAccent)
                    .frame(width: 28, height: 28)
                    .background(p.accent, in: Circle())
                Text(label)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(p.text)
                Spacer()
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.md)
        }
        .buttonStyle(.plain)
    }
}
