import SwiftUI

/// Slowly drifting colour field behind every screen. Liquid Glass needs something rich
/// underneath to refract, so this is part of the design rather than decoration.
struct Backdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            MeshGradient(
                width: 3,
                height: 3,
                points: points(at: t),
                colors: colorScheme == .dark ? Self.darkColors : Self.lightColors
            )
        }
        .ignoresSafeArea()
    }

    private func points(at t: Double) -> [SIMD2<Float>] {
        func wave(_ speed: Double, _ phase: Double, _ amount: Float) -> Float {
            Float(sin(t * speed + phase)) * amount
        }
        return [
            [0, 0], [0.5 + wave(0.21, 0, 0.18), 0], [1, 0],
            [0, 0.5 + wave(0.17, 1, 0.15)],
            [0.5 + wave(0.23, 2, 0.2), 0.5 + wave(0.19, 3, 0.2)],
            [1, 0.5 + wave(0.13, 4, 0.15)],
            [0, 1], [0.5 + wave(0.15, 5, 0.18), 1], [1, 1],
        ]
    }

    // Ember: warm near-black with coral and magenta blooms (brand/vaultspec-pass-logo.svg)
    private static let darkColors: [Color] = [
        Color(red: 0.06, green: 0.03, blue: 0.04), Color(red: 0.30, green: 0.08, blue: 0.06), Color(red: 0.05, green: 0.03, blue: 0.05),
        Color(red: 0.26, green: 0.05, blue: 0.16), Color(red: 0.78, green: 0.22, blue: 0.12), Color(red: 0.34, green: 0.06, blue: 0.20),
        Color(red: 0.04, green: 0.02, blue: 0.03), Color(red: 0.20, green: 0.05, blue: 0.10), Color(red: 0.08, green: 0.03, blue: 0.06),
    ]

    private static let lightColors: [Color] = [
        Color(red: 1.0, green: 0.94, blue: 0.91), Color(red: 1.0, green: 0.80, blue: 0.72), Color(red: 1.0, green: 0.92, blue: 0.94),
        Color(red: 1.0, green: 0.82, blue: 0.88), Color(red: 1.0, green: 0.60, blue: 0.48), Color(red: 1.0, green: 0.78, blue: 0.86),
        Color(red: 1.0, green: 0.96, blue: 0.94), Color(red: 1.0, green: 0.86, blue: 0.80), Color(red: 0.99, green: 0.90, blue: 0.93),
    ]
}
