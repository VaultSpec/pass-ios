import SwiftUI
import PassCore

/// Vault ▸ Security Check: weak, reused and breached passwords, and credentials about to expire.
struct SecurityCheckView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let open: (Item) -> Void
    @State private var breached: [String: Int]?
    @State private var progress: Double?
    @State private var error: String?
    @State private var check: Task<Void, Never>?

    var body: some View {
        let health = VaultHealth(store.items)
        VStack(spacing: 0) {
            Form {
                Section {
                    if let breached {
                        if breached.isEmpty { Label("No passwords found in known breaches.", systemImage: "checkmark.circle").foregroundStyle(.green) }
                        ForEach(items(breached.keys.sorted())) { item in
                            row(item, "Seen \((breached[item.id] ?? 0).formatted()) times in breaches", "exclamationmark.octagon.fill", .red)
                        }
                    }
                    HStack {
                        if let progress { ProgressView(value: progress).frame(width: 160).accessibilityLabel("Checking") }
                        if let error { Text(error).foregroundStyle(.red) }
                        Spacer()
                        Button(progress == nil ? (breached == nil ? "Check for Breaches" : "Check Again") : "Stop") {
                            progress == nil ? start() : stop()
                        }
                    }
                } header: {
                    Text("Breached passwords")
                } footer: {
                    Text("Asks Have I Been Pwned. Passwords never leave this Mac: only the first 5 characters of each one's SHA-1 hash are sent, which many other passwords share.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section("Expired or expiring within 30 days") {
                    if health.expiring.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(health.expiring) { entry in
                        if let item = items([entry.id]).first {
                            row(item, (entry.date < .now ? "Expired " : "Expires ") + entry.date.formatted(date: .abbreviated, time: .omitted),
                                "calendar.badge.exclamationmark", .orange)
                        }
                    }
                }
                Section("Weak passwords") {
                    if health.weak.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(items(health.weak)) { row($0, "Easy to guess", "exclamationmark.triangle.fill", .orange) }
                }
                Section("Reused passwords") {
                    if health.reused.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(health.reused, id: \.self) { group in
                        ForEach(items(group)) { row($0, "Same password as \(group.count - 1) other item\(group.count == 2 ? "" : "s")", "doc.on.doc", .secondary) }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 560, height: 600)
        .onDisappear(perform: stop)
    }

    private func items(_ ids: [String]) -> [Item] { ids.compactMap { id in store.items.first { $0.id == id } } }

    private func row(_ item: Item, _ text: String, _ symbol: String, _ color: Color) -> some View {
        Button { open(item); dismiss() } label: {
            HStack {
                Image(systemName: symbol).foregroundStyle(color).frame(width: 20)
                VStack(alignment: .leading) {
                    Text(item.payload.displayTitle)
                    Text(text).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func start() {
        error = nil
        progress = 0
        let items = store.items
        check = Task {
            do {
                let found = try await BreachCheck.run(items, progress: { value in
                    await MainActor.run { if !Task.isCancelled { progress = value } }
                })
                if !Task.isCancelled { breached = found }
            } catch {
                if !Task.isCancelled { self.error = BreachCheck.Failure.unavailable.localizedDescription }
            }
            if !Task.isCancelled { progress = nil }
        }
    }

    private func stop() {
        check?.cancel()
        check = nil
        progress = nil
    }
}
