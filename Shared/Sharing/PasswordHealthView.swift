import SwiftUI
import PassCore
import VaultSpecPassCore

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
        let health = store.health
        let problems = health?.problems ?? []
        let expiring = health?.expiring ?? []
        VStack(spacing: 0) {
            ScreenTitle(title: "Password Health", subtitle: "Checked on this device")
            ScrollView {
                VStack(spacing: Space.lg) {
                    if let health, let score = health.score {
                        overview(health, score)
                        breaches(health)
                        if !problems.isEmpty {
                            VStack(alignment: .leading, spacing: Space.sm) {
                                CardSection(title: "Change these first", rows: problems.map(Row.init)) { problemRow($0.problem) }
                                Text("Set the new password on the site first, then save it here.")
                                    .font(.pass(.footnote)).foregroundStyle(PassColors.current(scheme).muted).padding(.horizontal, Space.xs)
                            }
                            .padding(.top, Space.sm)
                        }
                    } else if expiring.isEmpty {
                        ContentUnavailableView("No Passwords Yet", systemImage: "heart.text.square",
                                               description: Text("Add logins, and weak or reused passwords show up here."))
                    }
                    if !expiring.isEmpty {
                        CardSection(title: "Expiring soon", rows: expiring.map(Row.init)) { expiringRow($0.expiring) }.padding(.top, Space.sm)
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

    private func overview(_ health: HealthReport, _ score: UInt32) -> some View {
        let p = PassColors.current(scheme), score = Int(score), problems = health.problems.count, checked = health.checked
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
                    Text(health.word).font(.pass(.title2, weight: .bold)).foregroundStyle(p.text)
                    Text(problems == 0 ? "All \(checked) passwords are strong and used only once." : "\(problems) of your \(checked) passwords should be changed.")
                        .font(.pass(.subheadline)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
                count(Int(health.weak), "Weak")
                count(Int(health.reused), "Reused")
                count(health.breached.map(Int.init), "In breaches")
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

    private func breaches(_ health: HealthReport) -> some View {
        let p = PassColors.current(scheme), seen = Int(health.breached ?? 0), checked = health.breached != nil
        return VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.md) {
                Text(!checked ? "Check for data breaches" : seen == 0 ? "None found in known data breaches" : "\(seen) found in known data breaches")
                    .font(.pass(.body, weight: .semibold)).foregroundStyle(p.text)
                Spacer(minLength: 0)
                Button(action: run) {
                    Text(progress.map { "\(Int($0 * 100))%" } ?? (!checked ? "Check" : "Again"))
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

    @ViewBuilder private func problemRow(_ problem: HealthProblem) -> some View {
        let p = PassColors.current(scheme)
        if let item = item(problem.item.id) {
            HStack(spacing: Space.sm) {
                Button { onOpen(item) } label: {
                    CardRow(title: item.payload.displayTitle, lines: [problem.why], tint: problem.breached > 0 ? alert : nil) { ItemIcon(payload: item.payload, size: 40) }
                }
                .buttonStyle(.plain)
                if problem.canEdit {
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

    @ViewBuilder private func expiringRow(_ entry: ExpiringItem) -> some View {
        if let item = item(entry.item.id) {
            Button { onOpen(item) } label: {
                CardRow(title: entry.item.title, lines: [(entry.daysLeft < 0 ? "Expired " : "Expires ") + Self.day(entry.date)]) {
                    ItemIcon(payload: item.payload, size: 40)
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// `2026-12-31` as the device shows dates.
    private static func day(_ iso: String) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: iso).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? iso
    }

    private func run() {
        error = nil
        progress = 0
        check = Task {
            do { try await store.checkBreaches { value in Task { @MainActor in if progress != nil { progress = value } } } }
            catch is CancellationError { return } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { progress = nil }
        }
    }
}

/// A report row with an id, for `CardSection`.
private struct Row<Value>: Identifiable {
    let id: String
    let value: Value
}

private extension Row where Value == HealthProblem {
    init(_ problem: HealthProblem) { self.init(id: problem.item.id, value: problem) }
    var problem: HealthProblem { value }
}

private extension Row where Value == ExpiringItem {
    init(_ entry: ExpiringItem) { self.init(id: entry.item.id, value: entry) }
    var expiring: ExpiringItem { value }
}
