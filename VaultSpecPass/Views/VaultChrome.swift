import SwiftUI
import PassCore

/// Unlocked destinations, matching Android `Tab`.
enum VaultTab: String, CaseIterable, Identifiable {
    case vault, shared, health, generator, settings
    var id: String { rawValue }
    var label: String {
        switch self {
        case .vault: "Vault"
        case .shared: "Shared"
        case .health: "Health"
        case .generator: "Generator"
        case .settings: "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .vault: "house.fill"
        case .shared: "person.2.fill"
        case .health: "heart.fill"
        case .generator: "lock.fill"
        case .settings: "person.fill"
        }
    }

    /// Outlined, for the phone bar.
    var line: String {
        switch self {
        case .vault: "house"
        case .shared: "person.2"
        case .health: "heart"
        case .generator: "lock"
        case .settings: "person"
        }
    }

    /// The bar and rail. The generator opens from +, and one-time codes from the list's chips.
    static let bar: [VaultTab] = [.vault, .shared, .health, .settings]
}

/// Category filter for the item list.
enum VaultFilter: Hashable {
    case all, codes, favorites, type(ItemType)

    var heading: String {
        switch self {
        case .all: "Results"
        case .codes: "One-Time Codes"
        case .favorites: "Favorites"
        case .type(let t): t.plural
        }
    }

    func matches(_ item: Item) -> Bool {
        switch self {
        case .all: true
        case .codes: !item.payload.oneTimeCodes.isEmpty
        case .favorites: item.payload.favorite
        case .type(let t): item.payload.type == t
        }
    }

    /// The kinds of item there are, apart from one-time codes, which `codes` shows together with those kept in logins.
    static func types(in items: [Item]) -> [ItemType] {
        ItemType.creatable.filter { t in t != .oneTimeCode && items.contains { $0.payload.type == t } }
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
                .foregroundStyle(selected ? p.onInk : p.text.opacity(0.92))
                .frame(width: size, height: size)
                .background {
                    if selected {
                        Circle().fill(p.ink)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The phone bar's outline: rounded at the top, with a round notch under + whose edges curve into the top line.
nonisolated struct NotchedBar: Shape {
    static let plus: CGFloat = 58
    /// What the notch takes from the middle of the bar, shoulders included.
    static let centre: CGFloat = 88

    func path(in rect: CGRect) -> Path {
        let notch = Self.plus / 2 + 6, shoulder: CGFloat = 10, corner: CGFloat = 24
        // The shoulder touches both the top line and the notch, so their centres are notch + shoulder apart
        let reach = sqrt((notch + shoulder) * (notch + shoulder) - shoulder * shoulder)
        let angle = Angle(radians: asin(shoulder / (notch + shoulder)))
        let half = Angle.degrees(180)
        return Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + corner))
            p.addArc(center: CGPoint(x: rect.minX + corner, y: rect.minY + corner), radius: corner,
                     startAngle: half, endAngle: .degrees(270), clockwise: false)
            p.addArc(center: CGPoint(x: rect.midX - reach, y: rect.minY + shoulder), radius: shoulder,
                     startAngle: .degrees(-90), endAngle: -angle, clockwise: false)
            p.addArc(center: CGPoint(x: rect.midX, y: rect.minY), radius: notch, startAngle: half - angle, endAngle: angle, clockwise: true)
            p.addArc(center: CGPoint(x: rect.midX + reach, y: rect.minY + shoulder), radius: shoulder,
                     startAngle: half + angle, endAngle: .degrees(270), clockwise: false)
            p.addArc(center: CGPoint(x: rect.maxX - corner, y: rect.minY + corner), radius: corner,
                     startAngle: .degrees(-90), endAngle: .zero, clockwise: false)
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

/// Phone: a bar fixed to the bottom edge, with + raised in a notch at its centre and a line on the top edge over the
/// open tab, which slides to the next. Same as Android's.
struct BottomBar: View {
    @Binding var tab: VaultTab
    let onNew: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Namespace private var line

    var body: some View {
        let p = PassColors.current(scheme)
        HStack(spacing: 0) {
            ForEach(VaultTab.bar.prefix(2)) { item($0) }
            Color.clear.frame(width: NotchedBar.centre)
            ForEach(VaultTab.bar.suffix(2)) { item($0) }
        }
        .padding(.horizontal, Space.sm)
        .frame(height: 58)
        .background {
            NotchedBar().fill(p.surface)
                .overlay { NotchedBar().stroke(p.outline, lineWidth: 1) }
                .shadow(color: .black.opacity(p.dark ? 0.3 : 0.08), radius: 10, y: -2)
                .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            Button(action: onNew) {
                Image(systemName: "plus")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(p.onAccent)
                    .frame(width: NotchedBar.plus, height: NotchedBar.plus)
                    .background(BrandGradient.fill, in: Circle())
                    .shadow(color: Color(hex: 0x16213A).opacity(0.22), radius: 8, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New item")
            .tourTarget("new")
            .offset(y: -NotchedBar.plus / 2)
        }
        .padding(.top, NotchedBar.plus / 2)
        // Labels grow with the text size as far as they fit
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .animation(.snappy(duration: 0.22), value: tab)
    }

    private func item(_ t: VaultTab) -> some View {
        let p = PassColors.current(scheme)
        let selected = t == tab
        return Button { tab = t } label: {
            VStack(spacing: 4) {
                Image(systemName: t.line).font(.system(size: 21, weight: .medium)).frame(height: 24)
                Text(t.label).font(.pass(.caption, weight: selected ? .semibold : .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? p.link : p.muted)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                if selected {
                    UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4)
                        .fill(p.ink)
                        .frame(width: 44, height: 4)
                        .matchedGeometryEffect(id: "line", in: line)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .tourTarget("tab.\(t.rawValue)")
    }
}

/// The quick ways into the list. A kind picked in the filter sheet joins them until it's cleared.
struct FilterChips: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Binding var filter: VaultFilter

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.sm) {
                chip("All", nil, .all)
                chip("Codes", "timer", .codes).tourTarget("chip.codes")
                if filter == .favorites || store.visibleItems.contains(where: \.payload.favorite) { chip("Favorites", "star.fill", .favorites) }
                if case .type(let t) = filter { chip(t.plural, t.glyph, filter, clear: true) }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func chip(_ label: String, _ symbol: PassGlyph?, _ value: VaultFilter, clear: Bool = false) -> some View {
        let p = PassColors.current(scheme)
        let selected = filter == value
        return Button { filter = clear ? .all : value } label: {
            HStack(spacing: 6) {
                symbol?.view(size: 14)
                Text(label).font(.pass(.footnote, weight: .semibold))
                if clear { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
            }
            .foregroundStyle(selected ? p.onInk : p.text)
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .background(selected ? p.ink : p.surface, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(selected ? .clear : p.outline, lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .accessibilityHint(clear ? "Clears the filter" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                ForEach(VaultTab.bar) { t in
                    NavDot(tab: t, selected: t == tab) { tab = t }
                        .tourTarget("tab.\(t.rawValue)")
                }
            }
            .padding(6)
            .glassEffect(.regular.interactive(), in: .capsule)
            PlusButton(action: onNew)
                .tourTarget("new")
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
        VaultFilter.types(in: store.visibleItems)
    }

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.md) {
                LogoCircle(size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("VaultSpec Pass").font(.pass(.title3, weight: .semibold)).foregroundStyle(p.text)
                    Text(store.shownEmail).font(.pass(.caption)).foregroundStyle(p.muted).lineLimit(1)
                }
            }
            .padding(.bottom, Space.lg)

            PrimaryButton(title: "New Item", action: onNew)
                .tourTarget("new")
                .padding(.bottom, Space.lg)

            ScrollView {
                VStack(spacing: Space.xs) {
                    ForEach(VaultTab.allCases) { t in
                        SidebarItem(
                            label: t == .health ? "Password Health" : t.label,
                            symbol: .system(t.symbol),
                            count: nil,
                            selected: t == tab && (t != .vault || filter == .all)
                        ) {
                            tab = t
                            if t == .vault { filter = .all }
                        }
                        .tourTarget("tab.\(t.rawValue)")
                    }

                    HStack {
                        Text("Vaults")
                            .font(.pass(.subheadline, weight: .semibold))
                            .foregroundStyle(p.muted)
                        Spacer()
                        Button("Manage", action: onManageVaults)
                            .font(.pass(.caption, weight: .semibold))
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
                            Text(org.name).font(.pass(.caption, weight: .semibold)).foregroundStyle(p.muted).lineLimit(1)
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
                        .font(.pass(.subheadline, weight: .semibold))
                        .foregroundStyle(p.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, Space.lg)
                        .padding(.top, Space.xl)
                        .padding(.bottom, Space.sm)

                    SidebarItem(label: "Codes", symbol: "timer", count: store.visibleItems.filter(VaultFilter.codes.matches).count,
                                selected: tab == .vault && filter == .codes) {
                        tab = .vault
                        filter = .codes
                    }
                    .tourTarget("side.codes")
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
                    .foregroundStyle(selected ? p.onInk : (tint ?? p.text))
                    .frame(width: 18)
                Text(label)
                    .font(.pass(.subheadline, weight: .semibold))
                    .foregroundStyle(selected ? p.onInk : p.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let count {
                    Text("\(count)")
                        .font(.pass(.caption, weight: .medium).monospacedDigit())
                        .foregroundStyle(selected ? p.onInk : p.muted)
                }
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 46)
            .background(selected ? p.ink : Color.clear, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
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
                    .font(.pass(.caption, weight: .semibold).monospacedDigit())
                    .foregroundStyle(p.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(p.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                RoundAction(symbol: "xmark", label: "Clear search") { text = "" }
            }
            Button(action: onFilter) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(filterActive ? p.onInk : p.text)
                    .frame(width: ControlSize.medium, height: ControlSize.medium)
                    .background(filterActive ? p.ink : p.raised, in: Circle())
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
                .strokeBorder(focused ? p.link : Color.clear, lineWidth: 1.5)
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
                .font(.pass(.subheadline, weight: .semibold))
                .foregroundStyle(p.muted)
            Spacer()
            if let action {
                if let onAction {
                    Button(action, action: onAction)
                        .font(.pass(.subheadline, weight: .semibold))
                        .foregroundStyle(p.link)
                        .buttonStyle(.plain)
                } else {
                    Text(action)
                        .font(.pass(.subheadline, weight: .medium).monospacedDigit())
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
            Text(title).font(.pass(.title3, weight: .semibold)).foregroundStyle(p.text)
            Text(message)
                .font(.pass(.callout))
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
                    .font(.passTitle(.title3))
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
                            .font(monospace || (secret && reveal) ? .passMono(.body) : .pass(.body))
                    } else {
                        TextField("", text: $text, prompt: Text("").foregroundStyle(p.faint))
                            .keyboardType(keyboard)
                            .font(monospace || (secret && reveal) ? .passMono(.body) : .pass(.body))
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
                    .foregroundStyle(p.onInk)
                    .frame(width: 28, height: 28)
                    .background(p.ink, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                Text(label)
                    .font(.pass(.body, weight: .semibold))
                    .foregroundStyle(p.text)
                Spacer()
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.md)
        }
        .buttonStyle(.plain)
    }
}
