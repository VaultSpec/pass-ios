import Foundation

/// Known services and their websites (AppResources/service_directory, from 2FA Directory), for suggestions while
/// naming a login. Read from the app bundle: nothing typed leaves the device.
enum ServiceDirectory {
    struct Service: Hashable, Identifiable, Sendable {
        let name: String
        let domain: String
        var id: String { name + "\t" + domain }
        /// What goes in the login's website field.
        var website: String { "https://\(domain)" }
    }

    private struct Entry: Sendable {
        let service: Service
        let key: String          // name, letters and digits only, lowercased
        let words: [String]      // name words, lowercased
        let domainKey: String    // first label of the domain, e.g. "netflix"
    }

    private static let entries: [Entry] = {
        guard let url = AppBundle.resources.url(forResource: "service-directory", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t").map(String.init)
            guard parts.count == 2 else { return nil }
            let name = parts[0], domain = parts[1]
            let labels = domain.split(separator: ".").map(String.init)
            let domainKey = labels.count >= 2 ? labels[labels.count - 2] : domain
            return Entry(service: Service(name: name, domain: domain), key: normalize(name),
                         words: name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init),
                         domainKey: domainKey)
        }
    }()

    static var count: Int { entries.count }

    /// Services whose name (or website) starts with what's typed, best first: whole name, then a word of the name,
    /// then the website; shorter names first within each.
    static func search(_ query: String, limit: Int = 5) -> [Service] {
        let q = normalize(query)
        guard q.count >= 2 else { return [] }
        var ranked: [(rank: Int, length: Int, service: Service)] = []
        for entry in entries {
            let rank: Int
            if entry.key == q { rank = 0 }
            else if entry.key.hasPrefix(q) { rank = 1 }
            else if entry.words.contains(where: { $0.hasPrefix(q) }) { rank = 2 }
            else if entry.domainKey.hasPrefix(q) || entry.service.domain.hasPrefix(query.lowercased()) { rank = 3 }
            else { continue }
            ranked.append((rank, entry.service.name.count, entry.service))
        }
        ranked.sort { ($0.rank, $0.length, $0.service.name) < ($1.rank, $1.length, $1.service.name) }
        return Array(ranked.prefix(limit).map(\.service))
    }

    /// The service with exactly this name, if any.
    static func exact(_ name: String) -> Service? {
        let q = normalize(name)
        guard !q.isEmpty else { return nil }
        return entries.first { $0.key == q }?.service
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
