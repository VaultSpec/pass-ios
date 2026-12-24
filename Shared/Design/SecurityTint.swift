import SwiftUI

/// The security tint printed inside a VaultSpec envelope: two crossed sets of fine lines (135° every 4 pt, 45° every
/// 6 pt), as in Mail and the web app. It marks what is locked; draw it only behind such places.
struct SecurityTint: View {
    var color: Color = Color(red: 139 / 255, green: 152 / 255, blue: 179 / 255)

    var body: some View {
        Canvas { context, size in
            let reach = size.width + size.height
            func lines(every gap: CGFloat, rising: Bool, opacity: Double) {
                var path = Path()
                var x: CGFloat = -size.height
                while x < reach {
                    if rising {
                        path.move(to: CGPoint(x: x, y: size.height))
                        path.addLine(to: CGPoint(x: x + size.height, y: 0))
                    } else {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x + size.height, y: size.height))
                    }
                    x += gap * 1.4142
                }
                context.stroke(path, with: .color(color.opacity(opacity)), lineWidth: 0.75)
            }
            lines(every: 4, rising: false, opacity: 0.22)
            lines(every: 6, rising: true, opacity: 0.13)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
