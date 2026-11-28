import SwiftUI
import PassCore

/// Solid near-black (or light zinc) with a soft spotlight from the top — same layout as Android `spotlight()`.
struct Backdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = PassColors.current(colorScheme)
        let glow = p.dark ? Color.white.opacity(0.09) : Color.white.opacity(0.9)
        GeometryReader { geo in
            let w = geo.size.width
            let center = CGPoint(x: w * 0.6, y: -w * 0.15)
            let radius = w * 1.1
            ZStack {
                p.background
                RadialGradient(
                    colors: [glow, .clear],
                    center: UnitPoint(x: center.x / max(w, 1), y: center.y / max(geo.size.height, 1)),
                    startRadius: 0,
                    endRadius: radius
                )
            }
        }
        .ignoresSafeArea()
    }
}
