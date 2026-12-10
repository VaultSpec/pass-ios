import Foundation
import ImageIO
import CoreGraphics

/// Website icons for items with no bundled brand logo, fetched straight from the item's own website (never from a
/// third-party icon service), so only that site sees the request. No cookies or referrer are sent. Results, including
/// "no icon", are cached on the device; spec/protocol.md § Website icons describes the same order for every app.
enum SiteIcons {
    /// The host to fetch an icon for: from a URL or a bare domain ("amazon.in"), never from a plain name.
    nonisolated static func host(_ query: String) -> String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        let url = text.contains("://") ? URL(string: text) : URL(string: "https://" + text)
        guard let url, ["http", "https"].contains(url.scheme ?? ""), let host = url.host(), host.contains(".") else { return nil }
        // Nothing on the local network: bare IPs, .local and .internal names.
        if host.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) || host.hasPrefix("[") { return nil }
        if ["local", "internal", "lan", "home", "localhost"].contains(where: { host.hasSuffix("." + $0) }) { return nil }
        guard host.split(separator: ".").last.map({ $0.count >= 2 && $0.allSatisfy(\.isLetter) }) == true else { return nil }
        return host
    }

    /// Decoded icons this launch, by host; `nil` value means "looked, none".
    @MainActor private static var images: [String: CGImage?] = [:]

    @MainActor static func cached(_ host: String) -> CGImage?? { images[host] }

    @MainActor static func image(_ host: String) async -> CGImage? {
        if let known = images[host] { return known }
        let data = await Fetcher.shared.icon(host)
        let image = data.flatMap(decode)
        images[host] = .some(image)
        return image
    }

    /// The largest frame of a PNG, ICO, JPEG, GIF or WebP, if at least 16 px.
    nonisolated static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var best: CGImage?
        for i in 0..<CGImageSourceGetCount(source) {
            guard let img = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            if img.width > (best?.width ?? 0) { best = img }
        }
        guard let best, best.width >= 16, best.height >= 16 else { return nil }
        return best
    }

    /// `<link rel="…icon…" href="…" sizes="…">` from a page's head, best first: apple-touch-icon, then larger sizes;
    /// SVG is skipped because it can't be decoded here.
    nonisolated static func links(in html: String, base: URL) -> [URL] {
        let tag = /<link\b[^>]*>/.ignoresCase()
        var found: [(rank: Int, url: URL)] = []
        for match in html.matches(of: tag) {
            let t = String(match.output)
            guard let rel = attribute("rel", in: t)?.lowercased(), rel.contains("icon"), !rel.contains("mask"),
                  let href = attribute("href", in: t), let url = URL(string: href, relativeTo: base)?.absoluteURL,
                  url.scheme == "https", !url.path.lowercased().hasSuffix(".svg"),
                  attribute("type", in: t)?.contains("svg") != true else { continue }
            let size = attribute("sizes", in: t).flatMap { Int($0.lowercased().split(separator: "x").first ?? "") } ?? 32
            found.append((rel.contains("apple-touch-icon") ? 1000 + size : min(size, 512), url))
        }
        return found.sorted { $0.rank > $1.rank }.map(\.url)
    }

    nonisolated private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = try? Regex("\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))").ignoresCase()
        guard let pattern, let m = tag.firstMatch(of: pattern) else { return nil }
        for i in 2...4 { if let s = m.output[i].substring { return String(s).replacingOccurrences(of: "&amp;", with: "&") } }
        return nil
    }

    /// Downloads and the on-disk cache; one request per host at a time.
    private actor Fetcher {
        static let shared = Fetcher()
        private var running: [String: Task<Data?, Never>] = [:]

        private let session: URLSession = {
            let c = URLSessionConfiguration.ephemeral
            c.httpCookieAcceptPolicy = .never
            c.httpShouldSetCookies = false
            c.urlCache = nil
            c.timeoutIntervalForRequest = 8
            c.timeoutIntervalForResource = 15
            c.httpMaximumConnectionsPerHost = 2
            c.httpAdditionalHeaders = ["Accept": "image/avif,image/webp,image/png,image/*;q=0.8,text/html;q=0.5,*/*;q=0.2"]
            return URLSession(configuration: c)
        }()

        private let folder: URL? = {
            guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
            let dir = caches.appending(path: "SiteIcons", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }()

        func icon(_ host: String) async -> Data? {
            if let hit = fromDisk(host) { return hit.data }
            if let task = running[host] { return await task.value }
            let task = Task { await self.download(host) }
            running[host] = task
            let data = await task.value
            running[host] = nil
            save(host, data)
            return data
        }

        /// The site's apple-touch-icon, then the icons its home page links to, then /favicon.ico.
        private func download(_ host: String) async -> Data? {
            guard let root = URL(string: "https://\(host)/") else { return nil }
            if let d = await image(root.appending(path: "apple-touch-icon.png")) { return d }
            if let (html, base) = await page(root) {
                for url in SiteIcons.links(in: html, base: base).prefix(3) { if let d = await image(url) { return d } }
            }
            return await image(root.appending(path: "favicon.ico"))
        }

        private func image(_ url: URL) async -> Data? {
            guard let (data, response) = try? await session.data(for: request(url)),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000,
                  SiteIcons.decode(data) != nil else { return nil }
            return data
        }

        /// The start of the home page (its head), after redirects.
        private func page(_ url: URL) async -> (String, URL)? {
            guard let (bytes, response) = try? await session.bytes(for: request(url)),
                  let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            var data = Data()
            do {
                for try await byte in bytes {
                    data.append(byte)
                    if data.count >= 256_000 { break }
                    if byte == UInt8(ascii: ">"), data.count > 7,
                       String(decoding: data.suffix(7), as: UTF8.self).lowercased() == "</head>" { break }
                }
            } catch { return nil }
            return (String(decoding: data, as: UTF8.self), http.url ?? url)
        }

        private func request(_ url: URL) -> URLRequest {
            var r = URLRequest(url: url)
            r.httpShouldHandleCookies = false
            return r
        }

        // Found icons are kept 30 days, "none" for 7.
        private func fromDisk(_ host: String) -> (data: Data?, Void)? {
            guard let folder else { return nil }
            let fm = FileManager.default
            for (name, days) in [(host, 30.0), (host + ".none", 7.0)] {
                let file = folder.appending(path: name)
                guard let date = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { continue }
                guard -date.timeIntervalSinceNow < days * 86_400 else { try? fm.removeItem(at: file); continue }
                return name == host ? ((try? Data(contentsOf: file)), ()) : (nil, ())
            }
            return nil
        }

        private func save(_ host: String, _ data: Data?) {
            guard let folder else { return }
            if let data { try? data.write(to: folder.appending(path: host), options: .atomic) }
            else { try? Data().write(to: folder.appending(path: host + ".none")) }
        }
    }
}
