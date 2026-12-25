import SwiftUI

/// A short guided look around the vault, the same tour as Pass for Android and VaultSpec Mail, on iPhone, iPad and Mac: the screen dims, one
/// real part of the app is lifted out of it, and a card says what it does. A stop may set the app up first (back to the
/// list); a stop whose part never shows (no items yet, a layout without it) is skipped. Skip, Done or the close button
/// ends it.
struct TourStep {
    let title: String
    let text: String
    /// Parts to point at, in order of preference; none means a card in the middle.
    var targets: [String] = []
    /// The part is a pill or a circle, so the light around it is too.
    var round = false
    var before: () -> Void = {}
}

/// Where the parts the tour can point at are, gathered from `tourTarget(_:)`.
struct TourTargetsKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Marks a part of the app the tour can point at. `on: false` keeps the view's identity while leaving it out.
    func tourTarget(_ key: String, on: Bool = true) -> some View {
        anchorPreference(key: TourTargetsKey.self, value: .bounds) { on ? [key: $0] : [:] }
    }
}

/// Whether this account has had its tour on this device.
enum TourSeen {
    private static func key(_ who: String) -> String { "tour.seen.v1.\(who)" }
    static func get(_ who: String) -> Bool { UserDefaults.standard.bool(forKey: key(who)) }
    static func set(_ who: String) { UserDefaults.standard.set(true, forKey: key(who)) }
}

/// Holds the latest places without redrawing anything when they change, for the wait at each stop.
private final class TourPlaces {
    var rects: [String: CGRect] = [:]
}

struct TourOverlay: View {
    let steps: [TourStep]
    let rects: [String: CGRect]
    let area: CGSize
    let onDone: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var i = 0
    @State private var dir = 1
    @State private var key: String?
    @State private var ready = false
    @State private var cardHeight: CGFloat = 0
    @State private var places = TourPlaces()
    @AccessibilityFocusState private var cardFocused: Bool

    private static let pad: CGFloat = 6
    private static let ease = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.45)

    private func onScreen(_ r: CGRect) -> Bool {
        r.width > 1 && r.height > 1 && r.maxX > 0 && r.maxY > 0 && r.minX < area.width && r.minY < area.height
    }

    private func find(_ step: TourStep) -> String? {
        step.targets.first { places.rects[$0].map(onScreen) ?? false }
    }

    private var hole: CGRect? {
        guard let key, let r = rects[key], onScreen(r) else { return nil }
        // Kept inside the screen so the ring around a part at the edge shows whole
        let padded = r.insetBy(dx: -Self.pad, dy: -Self.pad)
        let inside = padded.intersection(CGRect(origin: .zero, size: area).insetBy(dx: 4, dy: 4))
        return inside.isNull ? padded : inside
    }

    var body: some View {
        let _ = places.rects = rects
        let p = PassColors.current(scheme)
        let step = steps[i]
        let last = i == steps.count - 1
        let h = hole
        let centre = CGRect(x: area.width / 2, y: area.height / 2, width: 0, height: 0)
        let spot = h ?? centre
        let radius = step.round && h != nil ? spot.height / 2 : Radius.medium + Self.pad
        let cardWidth = min(area.width - 32, 360)
        let origin = cardOrigin(hole: h, width: cardWidth)

        ZStack(alignment: .topLeading) {
            Spotlight(hole: spot, radius: radius)
                .fill(Color(hex: 0x0A101E).opacity(0.56), style: FillStyle(eoFill: true))
                // The vault underneath can't be touched while the tour is on
                .contentShape(.rect)
                .onTapGesture {}
                .accessibilityHidden(true)

            if h != nil {
                RoundedRectangle(cornerRadius: radius + 1, style: .continuous)
                    .stroke(p.background, lineWidth: 2)
                    .frame(width: spot.width + 2, height: spot.height + 2)
                    .offset(x: spot.minX - 1, y: spot.minY - 1)
                    .allowsHitTesting(false)
                RoundedRectangle(cornerRadius: radius + 3, style: .continuous)
                    .stroke(p.link, lineWidth: 2)
                    .frame(width: spot.width + 6, height: spot.height + 6)
                    .offset(x: spot.minX - 3, y: spot.minY - 3)
                    .allowsHitTesting(false)
            }

            card(step: step, last: last, p: p)
                .frame(width: cardWidth)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                .offset(x: origin.x, y: origin.y)
                .opacity(ready ? 1 : 0)
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
        .animation(reduced ? nil : Self.ease, value: spot)
        .animation(reduced ? nil : Self.ease, value: radius)
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: ready)
        .task(id: i) { await settle() }
    }

    /// Sets up the stop, then waits for its part to show; one that doesn't is skipped in the direction of travel.
    private func settle() async {
        let step = steps[i]
        ready = false
        step.before()
        if step.targets.isEmpty { key = nil; ready = true; focus(); return }
        try? await Task.sleep(for: .milliseconds(320))
        let started = Date.now
        while !Task.isCancelled {
            if let found = find(step) { key = found; ready = true; focus(); return }
            if Date.now.timeIntervalSince(started) > 1.4 {
                let next = i + dir
                if steps.indices.contains(next) { i = next } else { onDone() }
                return
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    private func focus() {
        Task { try? await Task.sleep(for: .milliseconds(250)); cardFocused = true }
    }

    private func cardOrigin(hole h: CGRect?, width: CGFloat) -> CGPoint {
        let margin: CGFloat = 16, gap: CGFloat = 14
        guard let h else { return CGPoint(x: (area.width - width) / 2, y: (area.height - cardHeight) / 2) }
        let x = min(max(h.minX, margin), max(margin, area.width - width - margin))
        if area.height - h.maxY - gap >= cardHeight + margin { return CGPoint(x: x, y: h.maxY + gap) }
        if h.minY - gap >= cardHeight + margin { return CGPoint(x: x, y: h.minY - gap - cardHeight) }
        if area.width - h.maxX - gap >= width + margin {
            return CGPoint(x: h.maxX + gap, y: min(max(h.minY, margin), max(margin, area.height - cardHeight - margin)))
        }
        return CGPoint(x: x, y: area.height - cardHeight - margin * 2)
    }

    private func card(step: TourStep, last: Bool, p: PassColors.Palette) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.large, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            SecurityTint().frame(height: 6).frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("\(i + 1) of \(steps.count)")
                        .font(.pass(.footnote, weight: .medium).monospacedDigit())
                        .foregroundStyle(p.muted)
                    Spacer()
                    Button(action: onDone) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(p.muted)
                            .frame(width: ControlSize.medium, height: ControlSize.medium)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("End the tour")
                }
                .padding(.trailing, -Space.sm)
                Text(step.title)
                    .font(.passTitle(.title3))
                    .foregroundStyle(p.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($cardFocused)
                Text(step.text)
                    .font(.pass(.subheadline))
                    .foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Space.sm)
                HStack(spacing: 4) {
                    ForEach(steps.indices, id: \.self) { n in
                        Capsule().fill(n <= i ? p.text : p.raised).frame(height: 3)
                    }
                }
                .padding(.vertical, Space.lg)
                .accessibilityHidden(true)
                HStack(spacing: Space.sm) {
                    #if os(macOS)
                    // The Mac's own buttons: Return goes on, Escape ends the tour
                    Button(i > 0 ? "Back" : "Skip") { if i > 0 { dir = -1; i -= 1 } else { onDone() } }
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                    Button { dir = 1; if last { onDone() } else { i += 1 } } label: {
                        Text(last ? "Done" : i == 0 ? "Show Me" : "Next").frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    #else
                    if i > 0 {
                        SecondaryButton(title: "Back") { dir = -1; i -= 1 }
                    } else {
                        SecondaryButton(title: "Skip", action: onDone)
                    }
                    PrimaryButton(title: last ? "Done" : i == 0 ? "Show Me" : "Next") {
                        dir = 1
                        if last { onDone() } else { i += 1 }
                    }
                    #endif
                }
            }
            .padding(.horizontal, Space.lg)
            .padding(.top, Space.sm)
            .padding(.bottom, Space.lg)
        }
        .background(p.background, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(p.outline, lineWidth: 1) }
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tour of Pass")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onDone)
    }
}

/// The dimmed screen with one rounded hole, animated as the hole moves.
private nonisolated struct Spotlight: Shape {
    var hole: CGRect
    var radius: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>, CGFloat> {
        get { .init(.init(.init(hole.minX, hole.minY), .init(hole.width, hole.height)), radius) }
        set {
            let r = newValue.first
            hole = CGRect(x: r.first.first, y: r.first.second, width: r.second.first, height: r.second.second)
            radius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if hole.width > 1, hole.height > 1 {
            let r = min(radius, hole.height / 2, hole.width / 2)
            path.addRoundedRect(in: hole, cornerSize: CGSize(width: r, height: r), style: .continuous)
        }
        return path
    }
}
