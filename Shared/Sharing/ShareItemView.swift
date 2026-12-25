import SwiftUI
import PassCore

private extension View {
    /// The app's own page and cards, rather than the see-through sheet a half-height form gets.
    func linkSheet() -> some View { modifier(LinkSheet()) }
}

private struct LinkSheet: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        #if os(iOS)
        let p = PassColors.current(scheme)
        content.scrollContentBackground(.hidden).background(p.background).presentationBackground(p.background).tint(p.link)
        #else
        content
        #endif
    }
}

/// Small print under a group.
private struct Note: View {
    let text: String
    @Environment(\.colorScheme) private var scheme
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.pass(.footnote)).foregroundStyle(PassColors.current(scheme).muted)
            .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
    }
}

/// How long a link lasts: the presets, or a last day.
private struct PeriodRows: View {
    @Binding var period: LinkPeriod
    @Binding var date: Date
    var allowsOnce = true

    static func note(_ period: LinkPeriod, _ date: Date) -> String {
        period == .once ? "Stops working once it's opened, or after \(LinkPeriod.onceDays) days."
            : "Works until \(period.end(date).formatted(date: .long, time: .omitted))."
    }

    var body: some View {
        Picker("Link lasts", selection: $period) {
            ForEach(LinkPeriod.allCases.filter { allowsOnce || $0 != .once }) { Text($0.label).tag($0) }
        }
        if period == .custom {
            DatePicker("Last day", selection: $date, in: .now...Date.now.addingTimeInterval(Double(LinkPeriod.maxDays) * 86_400), displayedComponents: .date)
        }
    }
}

/// Sharing one item with a link (protocol §9): how long, who can open it, then the link itself.
struct ShareItemView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let item: Item
    @State private var period = LinkPeriod.week
    @State private var date = Date.now.addingTimeInterval(30 * 86_400)
    @State private var named = false
    @State private var people = ""
    @State private var codes = false
    @State private var working = false
    @State private var error: String?
    @State private var link: ItemLink?
    @State private var copied = false

    private var leftOut: String {
        let parts = [item.payload.passkeys.isEmpty ? nil : "passkeys", item.payload.attachments.isEmpty ? nil : "files"].compactMap { $0 }
        return parts.isEmpty ? "" : ", and \(parts.joined(separator: " and ")) aren't included"
    }

    var body: some View {
        NavigationStack {
            Group { if let link { ready(link) } else { options } }
                .formStyle(.grouped)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        }
        #if os(macOS)
        .frame(width: 460, height: link == nil ? 440 : 300)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .interactiveDismissDisabled(working)
    }

    private var options: some View {
        Form {
            Section {
                PeriodRows(period: $period, date: $date)
            } footer: {
                Note(PeriodRows.note(period, date))
            }
            Section {
                Picker("Who can open it", selection: $named) {
                    Text("Anyone with the link").tag(false)
                    Text("Only people I name").tag(true)
                }
                if named {
                    TextField("Email addresses", text: $people, prompt: Text("sam@example.com, maya@example.com"), axis: .vertical)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .labelsHidden()
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        #endif
                }
            } footer: {
                if named { Note("Each person confirms with a code we email them. They don't need Pass.") }
            }
            Section {
                if item.payload.asksAboutCodes { Toggle("Include one-time codes", isOn: $codes) }
            } footer: {
                VStack(alignment: .leading, spacing: Space.sm) {
                    if codes { Note("They'll be able to make codes for this account from now on.") }
                    Note("They get a copy as it is now. Later changes aren't shared\(leftOut).")
                    if let error { Text(error).font(.pass(.callout)).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
        }
        .linkSheet()
        .disabled(working)
        .navigationTitle("Share \(item.payload.displayTitle)")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if working { ProgressView().controlSize(.small) } else { Button("Create Link", action: make) }
            }
        }
    }

    private func ready(_ link: ItemLink) -> some View {
        Form {
            Section {
                Text(link.url ?? "").font(.passMono(.callout)).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Button { copy(link) } label: { Label(copied ? "Copied" : "Copy Link", systemImage: copied ? "checkmark" : "doc.on.doc") }
                if let url = link.url.flatMap(URL.init(string:)) {
                    ShareLink(item: url) { Label("Send…", systemImage: "square.and.arrow.up") }
                }
            } footer: {
                Note((link.emails.isEmpty ? "Anyone with this link can open it, so send it privately. "
                      : "Only \(link.emails.formatted(.list(type: .and))) can open it, with a code we email them. ")
                     + (link.once ? "It opens once. " : "It works until \(link.expires.formatted(date: .long, time: .omitted)). ")
                     + "You can change or end it under Shared.")
            }
        }
        .linkSheet()
        .navigationTitle("Link Ready")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }

    private func copy(_ link: ItemLink) {
        Clipboard.copy(link.url ?? "")
        withAnimation(.snappy) { copied = true }
    }

    private func make() {
        guard let emails = named ? LinkPeriod.emails(people) : [] else { error = "One of those isn't an email address."; return }
        if named, emails.isEmpty { error = "Add at least one email address."; return }
        working = true
        error = nil
        Task {
            do { link = try await store.share(item, once: period == .once, until: period.end(date), with: emails, codes: codes) }
            catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

/// A new end for a link that's still active.
struct LinkTimeView: View {
    @Environment(PassStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let link: ItemLink
    @State private var period: LinkPeriod
    @State private var date: Date
    @State private var working = false
    @State private var error: String?

    init(link: ItemLink) {
        self.link = link
        _period = State(initialValue: link.once ? .once : .custom)
        _date = State(initialValue: link.once ? .now.addingTimeInterval(30 * 86_400) : link.expires)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PeriodRows(period: $period, date: $date, allowsOnce: link.views == 0)
                } footer: {
                    Note(PeriodRows.note(period, date))
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .formStyle(.grouped)
            .linkSheet()
            .navigationTitle(link.title ?? "Shared item")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView().controlSize(.small) } else { Button("Save", action: save) }
                }
            }
        }
        #if os(macOS)
        .frame(width: 420, height: 220)
        #else
        .presentationDetents([.medium])
        #endif
    }

    private func save() {
        working = true
        error = nil
        Task {
            do { try await store.change(link, once: period == .once, until: period.end(date)); dismiss() }
            catch { self.error = error.localizedDescription }
            working = false
        }
    }
}
