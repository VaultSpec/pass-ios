import SwiftUI
import PassCore

/// The VaultSpec mark: twelve rounded bars with the Pass keyhole cut out, same geometry as Android.
struct LogoMark: View {
    var keyhole = true

    var body: some View {
        Canvas { context, size in
            let bars: [(Double, Double)] = [
                (21, 34), (27, 42), (33, 52), (39, 62), (45, 72), (51, 78),
                (57, 78), (63, 72), (69, 62), (75, 52), (81, 42), (87, 34),
            ]
            let scale = min(size.width, size.height) / 84
            let origin = CGPoint(x: (size.width - 84 * scale) / 2 - 12 * scale, y: (size.height - 88 * scale) / 2 - 10 * scale)
            for (cx, height) in bars {
                let rect = CGRect(
                    x: origin.x + (cx - 2) * scale, y: origin.y + (54 - height / 2) * scale,
                    width: 4 * scale, height: height * scale
                )
                context.fill(Path(roundedRect: rect, cornerRadius: 2 * scale), with: .foreground)
            }
            if keyhole {
                func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: origin.x + x * scale, y: origin.y + y * scale) }
                var hole = Path(ellipseIn: CGRect(x: origin.x + 46.5 * scale, y: origin.y + 39.5 * scale, width: 15 * scale, height: 15 * scale))
                hole.addLines([point(51, 50), point(57, 50), point(59.5, 70), point(48.5, 70)])
                hole.closeSubpath()
                context.blendMode = .destinationOut
                context.fill(hole, with: .color(.black))
            }
        }
        .compositingGroup()
        .accessibilityHidden(true)
    }
}

/// White mark on the Ember→Magenta tile (app icon in miniature; same geometry as Android `LogoBadge`).
struct LogoBadge: View {
    var size: CGFloat = 48

    var body: some View {
        LogoMark()
            .foregroundStyle(.white)
            .frame(width: size * 0.66, height: size * 0.66)
            .frame(width: size, height: size)
            .background(LogoGradient.fill, in: RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            .accessibilityHidden(true)
    }
}

extension ItemType {
    var symbol: String {
        switch self {
        case .login: "key.fill"
        case .password: "lock.fill"
        case .note: "note.text"
        case .apiCredential: "network"
        case .card: "creditcard.fill"
        case .identity: "person.text.rectangle"
        case .bankAccount: "building.columns.fill"
        case .wifi: "wifi"
        case .sshKey: "terminal"
        case .environment: "curlybraces.square.fill"
        case .database: "externaldrive.fill"
        case .server: "server.rack"
        case .softwareLicense: "rosette"
        case .cryptoWallet: "bitcoinsign.circle.fill"
        case .emailAccount: "at"
        case .passport: "airplane"
        case .driverLicense: "car.fill"
        case .aadhaar: "person.text.rectangle.fill"
        case .pan: "indianrupeesign.square.fill"
        case .membership: "person.crop.circle.badge.checkmark"
        case .oneTimeCode: "timer"
        case .other: "square.grid.2x2"
        }
    }

    var tint: Color {
        switch self {
        case .login: Color(hex: 0x6EA8FF)
        case .password: Color(hex: 0x2DD4BF)
        case .note: Color(hex: 0xFBBF24)
        case .apiCredential: Color(hex: 0x34D399)
        case .card: Color(hex: 0xF472B6)
        case .identity: Color(hex: 0xA78BFA)
        case .bankAccount: Color(hex: 0xFB923C)
        case .wifi: Color(hex: 0x22D3EE)
        case .sshKey: Color(hex: 0xA3E635)
        case .environment: Color(hex: 0x86EFAC)
        case .database: Color(hex: 0xF87171)
        case .server: Color(hex: 0x818CF8)
        case .softwareLicense: Color(hex: 0xFACC15)
        case .cryptoWallet: Color(hex: 0xF59E0B)
        case .emailAccount: Color(hex: 0x38BDF8)
        case .passport: Color(hex: 0xC084FC)
        case .driverLicense: Color(hex: 0x4ADE80)
        case .aadhaar: Color(hex: 0xFB923C)
        case .pan: Color(hex: 0x60A5FA)
        case .membership: Color(hex: 0xFB7185)
        case .oneTimeCode: Color(hex: 0x5EEAD4)
        case .other: Color(hex: 0xA1A1AA)
        }
    }

    var blurb: String {
        switch self {
        case .login: "Username, password and one-time codes for a site"
        case .password: "A single password, nothing else"
        case .note: "Encrypted free-form text"
        case .apiCredential: "Keys and tokens for an API or service"
        case .card: "Number, expiry and security code"
        case .identity: "Name, address and contact details"
        case .bankAccount: "Account, routing and SWIFT numbers"
        case .wifi: "Network name and password"
        case .sshKey: "Private key, public key and passphrase"
        case .environment: "A project's KEY=value variables, for vsp run"
        case .database: "Host, port and credentials"
        case .server: "Admin URL and credentials"
        case .softwareLicense: "License key and registration details"
        case .cryptoWallet: "Recovery phrase and wallet address"
        case .emailAccount: "Mailbox login and server settings"
        case .passport: "Passport number and dates"
        case .driverLicense: "License number, class and expiry"
        case .aadhaar: "Aadhaar number, VID and address"
        case .pan: "PAN, name and date of birth"
        case .membership: "Loyalty, gym or club membership"
        case .oneTimeCode: "Two-factor codes for an account"
        case .other: ""
        }
    }
}

/// Dark disc holding the type's coloured icon.
struct TypeTile: View {
    let type: ItemType
    var size: CGFloat = 48
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        Image(systemName: type.symbol)
            .font(.system(size: size * 0.38, weight: .semibold))
            .foregroundStyle(type.tint)
            .frame(width: size, height: size)
            .background(p.well, in: Circle())
            .overlay { Circle().strokeBorder(edgeStroke(p), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

/// Logins show a brand logo (or monogram); everything else its type disc.
struct ItemIcon: View {
    let payload: ItemPayload
    var size: CGFloat = 48

    var body: some View {
        if payload.type == .login {
            ServiceIcon(queries: payload.urls + [payload.title], size: size) {
                ServiceMonogram(name: payload.displayTitle, size: size)
            }
        } else {
            TypeTile(type: payload.type, size: size)
        }
    }
}

/// First bundled brand logo matching any of the queries, on a dark disc.
struct ServiceIcon<Fallback: View>: View {
    let queries: [String]
    var size: CGFloat = 48
    @ViewBuilder var fallback: () -> Fallback

    @State private var icon: BrandIcon?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let keys = queries.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
        Group {
            if let icon {
                BrandDisc(icon: icon, size: size)
            } else {
                fallback()
            }
        }
        .task(id: keys.joined(separator: "|")) {
            if let cached = keys.compactMap(BrandIconPack.cached).first {
                icon = cached
                return
            }
            // Index/path reads are cheap; keep on the main actor to avoid Sendable friction with CGPath.
            icon = keys.lazy.compactMap(BrandIconPack.find).first
        }
    }
}

private struct BrandDisc: View {
    let icon: BrandIcon
    var size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        let lum = icon.color.luminance
        let glyph: Color = {
            if p.dark && lum < 0.08 { return p.text }
            if !p.dark && lum > 0.8 { return p.text }
            return icon.color
        }()
        Canvas { context, canvasSize in
            let scale = canvasSize.width / BrandIconPack.viewport
            var transform = CGAffineTransform(scaleX: scale, y: scale)
            if let scaled = icon.path.copy(using: &transform) {
                context.fill(Path(scaled), with: .color(glyph))
            }
        }
        .frame(width: size * 0.5, height: size * 0.5)
        .frame(width: size, height: size)
        .background(p.well, in: Circle())
        .overlay { Circle().strokeBorder(edgeStroke(p), lineWidth: 1) }
        .accessibilityLabel(icon.slug)
    }
}

/// Dark disc with the item's initial; hash matches Android so fallbacks align across devices.
struct ServiceMonogram: View {
    let name: String
    var size: CGFloat = 48
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        let hue = Double(abs(name.lowercased().hashValueStable) % 360)
        let letter = Color(hue: hue / 360, saturation: p.dark ? 0.55 : 0.7, brightness: p.dark ? 1 : 0.65)
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
            .foregroundStyle(letter)
            .frame(width: size, height: size)
            .background(p.well, in: Circle())
            .overlay { Circle().strokeBorder(edgeStroke(p), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

private extension String {
    /// Stable across launches (Swift's hashValue is randomised per process). Same 5381*33 as Android.
    var hashValueStable: Int {
        unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) }
    }
}

private func edgeStroke(_ p: PassColors.Palette) -> some ShapeStyle {
    if p.dark {
        return AnyShapeStyle(LinearGradient(
            colors: [Color.white.opacity(0.10), Color.white.opacity(0.02)],
            startPoint: .top, endPoint: .bottom))
    }
    return AnyShapeStyle(p.outline)
}

/// Ring that empties as the current code ages; turns orange then red near the end.
struct CountdownRing: View {
    let remaining: Int
    let period: Int
    var size: CGFloat = 40

    private var tint: Color {
        switch remaining {
        case ...5: Danger
        case ...10: Warning
        default: Accent.text(.dark)
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(Color.gray.opacity(0.28), lineWidth: 3.5)
            Circle()
                .trim(from: 0, to: CGFloat(remaining) / CGFloat(period))
                .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: remaining)
            Text("\(remaining)")
                .font(.system(size: size * 0.32, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText(countsDown: true))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("\(remaining) seconds left")
    }
}

/// Solid capsule toast at the bottom of the screen.
struct Toast: View {
    let message: String
    let symbol: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        Label(message, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(p.text)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .passPill()
    }
}

/// Lays children side by side when the screen is short and wide; stacked otherwise.
struct AdaptiveStack<Content: View>: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    var spacing: CGFloat = 28
    @ViewBuilder var content: Content

    var body: some View {
        let layout = verticalSizeClass == .compact
            ? AnyLayout(HStackLayout(alignment: .center, spacing: spacing * 1.5))
            : AnyLayout(VStackLayout(spacing: spacing))
        layout { content }
            .animation(.smooth, value: verticalSizeClass)
    }
}

/// Centres short content vertically and scrolls when the screen is too short.
struct CenteredScroll<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content.frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
    }
}
