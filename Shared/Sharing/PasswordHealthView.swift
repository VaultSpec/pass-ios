import SwiftUI
import PassCore

/// Password health: a score, what to change first, and a breach check people start themselves (protocol §10).
struct PasswordHealthView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    var onOpen: (Item) -> Void
    /// Opens the item's editor.
    var onChange: (Item) -> Void
    @State private var progress: Double?
    @State private var error: String?
    @State private var check: Task<Void, Never>?

    var body: some View {
        let health = VaultHealth(store.items)
        let problems = health.problems(breached: store.breached ?? [:])
        VStack(spacing: 0) {
            ScreenTitle(title: "Password Health", subtitle: "Checked on this device")
            ScrollView {
                VStack(spacing: Space.lg) {
                    if let score = health.score(problems) {
                        overview(score, problems, of: health.checked)
                        breaches(problems)
                        if !problems.isEmpty {
                            VStack(alignment: .leading, spacing: Space.sm) {
                                CardSection(title: "Change these first", rows: problems) { problemRow($0) }
                                Text("Set the new password on the site first, then save it here.")
                                    .font(.pass(.footnote)).foregroundStyle(PassColors.current(scheme).muted).padding(.horizontal, Space.xs)
                            }
                            .padding(.top, Space.sm)
                        }
                    } else if health.expiring.isEmpty {
                        ContentUnavailableView("No Passwords Yet", systemImage: "heart.text.square",
                                               description: Text("Add logins, and weak or reused passwords show up here."))
                    }
                    if !health.expiring.isEmpty {
                        CardSection(title: "Expiring soon", rows: health.expiring) { expiringRow($0) }.padding(.top, Space.sm)
                    }
                }
                .padding(Space.lg)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
        }
        .onDisappear { check?.cancel(); progress = nil }
    }

    private func item(_ id: String) -> Item? { store.items.first { $0.id == id } }
    /// The bright red of the dark theme is too light to read on white.
    private var alert: Color { PassColors.current(scheme).dark ? Danger : Color(hex: 0xC9252B) }

    private func overview(_ score: Int, _ problems: [VaultHealth.Problem], of checked: Int) -> some View {
        let p = PassColors.current(scheme)
        let color = score >= 80 ? Success : score >= 50 ? Warning : Danger
        return VStack(spacing: Space.lg) {
            HStack(spacing: Space.lg) {
                ZStack {
                    Circle().stroke(p.raised, lineWidth: 9)
                    Circle().trim(from: 0, to: Double(score) / 100).stroke(color, style: .init(lineWidth: 9, lineCap: score > 0 ? .round : .butt))
                        .rotationEffect(.degrees(-90))
                        .animation(.smooth(duration: 0.6), value: score)
                    Text("\(score)").font(.pass(size: 28, weight: .bold).monospacedDigit()).foregroundStyle(p.text)
                }
                .frame(width: 92, height: 92)
                .accessibilityElement()
                .accessibilityLabel("Score \(score) out of 100")
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(VaultHealth.word(score)).font(.pass(.title2, weight: .bold)).foregroundStyle(p.text)
                    Text(problems.isEmpty ? "All \(checked) passwords are strong and used only once." : "\(problems.count) of your \(checked) passwords should be changed.")
                        .font(.pass(.subheadline)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
                count(problems.count(where: \.weak), "Weak")
                count(problems.count { !$0.reusedWith.isEmpty }, "Reused")
                count(store.breached == nil ? nil : problems.count { $0.breached > 0 }, "In breaches")
            }
        }
        .padding(Space.lg)
        .passCard(radius: Radius.medium)
    }

    private func count(_ n: Int?, _ label: String) -> some View {
        let p = PassColors.current(scheme)
        return VStack(spacing: 2) {
            Text(n.map(String.init) ?? "–").font(.pass(.title3, weight: .bold).monospacedDigit()).foregroundStyle(p.text)
            Text(label).font(.pass(.caption)).foregroundStyle(p.muted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func breaches(_ problems: [VaultHealth.Problem]) -> some View {
        let p = PassColors.current(scheme), seen = problems.count { $0.breached > 0 }
        return VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.md) {
                Text(store.breached == nil ? "Check for data breaches" : seen == 0 ? "None found in known data breaches" : "\(seen) found in known data breaches")
                    .font(.pass(.body, weight: .semibold)).foregroundStyle(p.text)
                Spacer(minLength: 0)
                Button(action: run) {
                    Text(progress.map { "\(Int($0 * 100))%" } ?? (store.breached == nil ? "Check" : "Again"))
                        .font(.pass(.subheadline, weight: .semibold).monospacedDigit()).foregroundStyle(p.text)
                        .padding(.horizontal, 14).frame(height: 34).background(p.raised, in: Capsule())
                        .frame(minHeight: ControlSize.medium)
                }
                .buttonStyle(.plain)
                .disabled(progress != nil)
                .accessibilityLabel(progress == nil ? "Check for data breaches" : "Checking")
            }
            Text("Uses Have I Been Pwned. Passwords never leave this device; only the first 5 characters of a hash are sent.")
                .font(.pass(.caption)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).font(.pass(.caption)).foregroundStyle(alert) }
        }
        .padding(.horizontal, Space.lg)
        .padding(.top, Space.sm)
        .padding(.bottom, 14)
        .passCard(radius: Radius.medium)
    }

    private func why(_ problem: VaultHealth.Problem) -> String {
        var parts: [String] = []
        if problem.breached > 0 { parts.append("Found in a data breach") }
        if let first = problem.reusedWith.first.flatMap(item) {
            parts.append("Same password as \(first.payload.displayTitle)" + (problem.reusedWith.count > 1 ? " and \(problem.reusedWith.count - 1) more" : ""))
        }
        if problem.weak { parts.append("Easy to guess") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func problemRow(_ problem: VaultHealth.Problem) -> some View {
        let p = PassColors.current(scheme)
        if let item = item(problem.id) {
            HStack(spacing: Space.sm) {
                Button { onOpen(item) } label: {
                    CardRow(title: item.payload.displayTitle, lines: [why(problem)], tint: problem.breached > 0 ? alert : nil) { ItemIcon(payload: item.payload, size: 40) }
                }
                .buttonStyle(.plain)
                if store.vaults.first(where: { $0.id == item.vaultID })?.canEdit == true {
                    Button { onChange(item) } label: {
                        Text("Change").font(.pass(.subheadline, weight: .semibold)).foregroundStyle(p.text)
                            .padding(.horizontal, 14).frame(height: 34).background(p.raised, in: Capsule()).frame(minHeight: ControlSize.medium)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Change the password of \(item.payload.displayTitle)")
                    .padding(.trailing, Space.md)
                }
            }
        }
    }

    @ViewBuilder private func expiringRow(_ entry: VaultHealth.Expiry) -> some View {
        if let item = item(entry.id) {
            Button { onOpen(item) } label: {
                CardRow(title: entry.title, lines: [(entry.date < .now ? "Expired " : "Expires ") + entry.date.formatted(date: .abbreviated, time: .omitted)]) {
                    ItemIcon(payload: item.payload, size: 40)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func run() {
        error = nil
        progress = 0
        check = Task {
            do { try await store.checkBreaches { value in await MainActor.run { if !Task.isCancelled { progress = value } } } }
            catch is CancellationError { return } catch { if !Task.isCancelled { self.error = BreachCheck.Failure.unavailable.localizedDescription } }
            if !Task.isCancelled { progress = nil }
        }
    }
}
