import SwiftUI
import PassCore

/// Every live one-time code in the selected vault (all vaults when none is selected). Tap a code to copy it.
struct CodesView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.navClearance) private var clearance
    var onOpen: (Item) -> Void
    var onAdd: () -> Void
    @State private var search = ""
    @State private var toast: String?

    private struct Entry: Identifiable {
        let item: Item
        let id: String
        let label: String
        let code: OneTimeCode
        let multiple: Bool
    }

    private var entries: [Entry] {
        store.visibleItems
            .filter { $0.payload.matches(search) }
            .flatMap { item in
                let codes = item.payload.oneTimeCodes
                return codes.map { Entry(item: item, id: "\(item.id):\($0.id)", label: $0.label, code: $0.code, multiple: codes.count > 1) }
            }
    }

    var body: some View {
        let p = PassColors.current(scheme)
        let list = entries
        VStack(spacing: 0) {
            HStack {
                Color.clear.frame(width: ControlSize.medium, height: ControlSize.medium)
                VStack(spacing: 2) {
                    Text("One-Time Codes").font(.title3.weight(.semibold)).foregroundStyle(p.text)
                    Text("Tap a code to copy it").font(.caption).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity)
                RoundAction(symbol: "qrcode.viewfinder", label: "Add Code", bordered: true, action: onAdd)
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 64)

            HStack(spacing: Space.sm) {
                Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
                TextField("Search", text: $search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(p.text)
            }
            .padding(.horizontal, Space.lg)
            .frame(height: 48)
            .passPill()
            .padding(.horizontal, Space.lg)
            .padding(.bottom, Space.md)
            .frame(maxWidth: 720)

            if list.isEmpty {
                VStack(spacing: Space.md) {
                    Spacer()
                    Image(systemName: "timer").font(.system(size: 34, weight: .semibold)).foregroundStyle(p.muted)
                    Text(search.isEmpty ? "No one-time codes yet" : "No matches")
                        .font(.title3.weight(.semibold)).foregroundStyle(p.text)
                    Text(search.isEmpty
                         ? "Scan the QR code a site shows when you turn on two-factor authentication."
                         : "Nothing matches “\(search)”.")
                        .font(.subheadline).foregroundStyle(p.muted).multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                    if search.isEmpty {
                        PrimaryButton(title: "Add Code", action: onAdd).frame(maxWidth: 240)
                    }
                    Spacer()
                }
                .padding(Space.lg)
            } else {
                ScrollView {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                            ForEach(list) { entry in
                                card(entry, at: context.date)
                            }
                        }
                    }
                    .padding(.horizontal, Space.lg)
                    .padding(.bottom, clearance + Space.xxl)
                    .frame(maxWidth: 1100)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Toast(message: toast, symbol: "checkmark.circle.fill").padding(.bottom, clearance + 24)
            }
        }
    }

    private func card(_ entry: Entry, at date: Date) -> some View {
        let p = PassColors.current(scheme)
        let current = entry.code.code(at: date)
        let payload = entry.item.payload
        let subtitle = entry.multiple ? entry.label : payload.subtitle
        return Button {
            Clipboard.copy(current)
            store.report(.copied, entry.item)
            withAnimation(.snappy) { toast = "Code copied" }
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                withAnimation(.snappy) { toast = nil }
            }
        } label: {
            HStack(spacing: 14) {
                ItemIcon(payload: payload, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(payload.displayTitle).font(.subheadline.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(p.muted).lineLimit(1)
                    }
                    Text(OneTimeCode.formatted(current))
                        .font(.system(.title2, design: .monospaced).weight(.semibold))
                        .foregroundStyle(p.accentText)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                CountdownRing(remaining: entry.code.secondsRemaining(at: date), period: entry.code.period, size: 36)
            }
            .padding(14)
            .passCard(radius: Radius.medium)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open Item", systemImage: "arrow.up.right") { onOpen(entry.item) }
        }
        .accessibilityHint("Copies the code")
    }
}
