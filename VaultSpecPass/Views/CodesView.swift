import SwiftUI
import PassCore

/// One live code. An item can hold more than one.
struct CodeEntry: Identifiable {
    let item: Item
    let id: String
    let subtitle: String
    let code: OneTimeCode

    static func list(_ items: [Item]) -> [CodeEntry] {
        items.flatMap { item in
            let codes = item.payload.oneTimeCodes
            return codes.map { CodeEntry(item: item, id: "\(item.id):\($0.id)", subtitle: codes.count > 1 ? $0.label : item.payload.subtitle, code: $0.code) }
        }
    }
}

/// A live one-time code in the list: tap to copy, or its icon to open the item.
struct CodeCard: View {
    let entry: CodeEntry
    var selected = false
    var onCopy: (String) -> Void
    var onOpen: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = PassColors.current(scheme)
        let payload = entry.item.payload
        // On whole seconds, so every card ticks together
        TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { context in
            let current = entry.code.code(at: context.date)
            HStack(spacing: 14) {
                Button(action: onOpen) { ItemIcon(payload: payload, size: 48) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open \(payload.displayTitle)")
                Button { onCopy(entry.code.code()) } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(payload.displayTitle).font(.body.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                            if !entry.subtitle.isEmpty {
                                Text(entry.subtitle).font(.caption).foregroundStyle(p.muted).lineLimit(1)
                            }
                            Text(OneTimeCode.formatted(current))
                                .font(.system(.title2, design: .monospaced).weight(.semibold))
                                .foregroundStyle(p.accentText)
                                .contentTransition(.numericText())
                        }
                        Spacer(minLength: 0)
                        CountdownRing(remaining: entry.code.secondsRemaining(at: context.date), period: entry.code.period, size: 32)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Copies the code")
            }
            .padding(14)
            .passCard(radius: Radius.medium, selected: selected)
        }
        .contextMenu { Button("Open Item", systemImage: "arrow.up.right", action: onOpen) }
    }
}
