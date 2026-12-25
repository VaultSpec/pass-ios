import SwiftUI
import PassCore

extension Strength {
    var color: Color {
        switch self {
        case .weak: Color(red: 1, green: 0x5A / 255, blue: 0x5F / 255)
        case .fair: Color(red: 1, green: 0xB0 / 255, blue: 0x20 / 255)
        case .good: .yellow
        case .strong: Color(red: 0x34 / 255, green: 0xD3 / 255, blue: 0x99 / 255)
        }
    }
}

/// Small coloured meter under a new password.
struct StrengthMeter: View {
    let password: String

    var body: some View {
        let strength = Strength(password)
        HStack(spacing: 8) {
            ForEach(0..<4) { i in
                Capsule().fill(i <= strength.rawValue ? strength.color : Color.secondary.opacity(0.25))
                    .frame(height: 5)
            }
            Text(password.isEmpty ? " " : strength.label)
                .font(.pass(.caption, weight: .semibold))
                .foregroundStyle(strength.color)
                .frame(width: 52, alignment: .trailing)
        }
        .animation(.smooth, value: strength)
        .opacity(password.isEmpty ? 0.4 : 1)
    }
}
