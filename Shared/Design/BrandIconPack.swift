import SwiftUI
import PassCore

/// A bundled brand glyph: a single path in a 24×24 viewport plus the brand colour (sRGB hex).
struct BrandIcon {
    let slug: String
    let rgb: UInt32
    let path: CGPath

    var color: Color { Color(hex: rgb) }
}

/// Offline brand icon pack (Simple Icons, CC0) under AppResources/brand_icons (app target only).
/// Lookups never touch the network; SiteIcons fetches a site's own icon when no bundled logo matches.
enum BrandIconPack {
    static let viewport: CGFloat = 24
    /// Xcode's synchronized AppResources group flattens `brand_icons/{index.tsv,p/<slug>}`
    /// into the app bundle root, so lookups use Bundle.main without a subdirectory.

    private final class Index {
        let colors: [String: UInt32]
        let names: [String: String]
        init(colors: [String: UInt32], names: [String: String]) {
            self.colors = colors
            self.names = names
        }
    }

    private static var resources: Bundle { AppBundle.resources }

    private static let lock = NSLock()
    private static var index: Index?
    private static var paths: [String: CGPath] = [:]
    private static var resolved: [String: String] = [:]

    /// Already-resolved icon for query, or nil if it hasn't been looked up yet.
    static func cached(_ query: String) -> BrandIcon? {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = index, let slug = resolved[query], !slug.isEmpty, let path = paths[slug],
              let rgb = idx.colors[slug] else { return nil }
        return BrandIcon(slug: slug, rgb: rgb, path: path)
    }

    /// True once query has been looked up and no bundled icon matched.
    static func isKnownMiss(_ query: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return resolved[query] == ""
    }

    /// Resolves query (name, domain or URL) to a bundled icon.
    static func find(_ query: String) -> BrandIcon? {
        let idx = loadIndex()
        lock.lock()
        let slug: String
        if let existing = resolved[query] {
            slug = existing
        } else {
            slug = match(idx, query) ?? ""
            resolved[query] = slug
        }
        lock.unlock()
        guard !slug.isEmpty else { return nil }
        guard let path = path(for: slug), let rgb = idx.colors[slug] else { return nil }
        return BrandIcon(slug: slug, rgb: rgb, path: path)
    }

    private static func path(for slug: String) -> CGPath? {
        lock.lock()
        if let cached = paths[slug] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        guard let url = resources.url(forResource: slug, withExtension: nil),
              let data = try? String(contentsOf: url, encoding: .utf8),
              let cgPath = SVGPathParser.parse(data) else { return nil }
        lock.lock()
        paths[slug] = cgPath
        lock.unlock()
        return cgPath
    }

    private static func loadIndex() -> Index {
        lock.lock()
        if let index { lock.unlock(); return index }
        lock.unlock()
        var colors: [String: UInt32] = [:]
        var names: [String: String] = [:]
        colors.reserveCapacity(4096)
        names.reserveCapacity(1024)
        if let url = resources.url(forResource: "index", withExtension: "tsv"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            for line in text.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 2, let rgb = UInt32(parts[1], radix: 16) else { continue }
                let slug = parts[0]
                colors[slug] = rgb
                if parts.count >= 3 {
                    for name in parts[2].split(separator: "|") where !name.isEmpty {
                        names[String(name)] = names[String(name)] ?? slug
                    }
                }
            }
        }
        let built = Index(colors: colors, names: names)
        lock.lock()
        index = built
        lock.unlock()
        return built
    }

    private static func match(_ idx: Index, _ query: String) -> String? {
        func lookup(_ key: String) -> String? {
            guard !key.isEmpty else { return nil }
            if idx.colors[key] != nil { return key }
            return idx.names[key]
        }

        let lower = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Whole query: "Proton Mail" → protonmail
        if let hit = lookup(normalize(lower)) { return hit }

        // 2. Domain labels inside the query
        let domainPattern = /[a-z0-9-]+(?:\.[a-z0-9-]+)+/
        for match in lower.matches(of: domainPattern) {
            let labels = String(match.0).split(separator: ".").dropLast()
                .map(String.init)
                .filter { !genericLabels.contains($0) }
            for label in labels.reversed() {
                if let hit = lookup(normalize(label)) { return hit }
            }
        }

        // 3. Leading words, longest first
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if words.count >= 2 {
            for n in stride(from: words.count - 1, through: 1, by: -1) {
                let key = words.prefix(n).joined()
                if key.count >= 3, let hit = lookup(key) { return hit }
            }
        }
        return nil
    }

    private static func normalize(_ text: String) -> String {
        text.filter { $0.isLetter || $0.isNumber }
    }

    private static let genericLabels: Set<String> = [
        "www", "my", "app", "accounts", "account", "login", "auth", "id", "co", "com", "https", "http",
    ]
}

/// Minimal SVG path → CGPath for Simple Icons single-path glyphs (M/L/C/Q/Z and relatives).
enum SVGPathParser {
    static func parse(_ data: String) -> CGPath? {
        let path = CGMutablePath()
        var i = data.startIndex
        var command: Character = "M"
        var cx: CGFloat = 0, cy: CGFloat = 0
        var startX: CGFloat = 0, startY: CGFloat = 0
        var lastCX: CGFloat = 0, lastCY: CGFloat = 0
        var hasPoint = false

        func skipSpace() {
            while i < data.endIndex, data[i].isWhitespace || data[i] == "," { i = data.index(after: i) }
        }
        func readNumber() -> CGFloat? {
            skipSpace()
            guard i < data.endIndex else { return nil }
            let start = i
            if data[i] == "+" || data[i] == "-" { i = data.index(after: i) }
            var sawDigit = false
            while i < data.endIndex, data[i].isNumber { sawDigit = true; i = data.index(after: i) }
            if i < data.endIndex, data[i] == "." {
                i = data.index(after: i)
                while i < data.endIndex, data[i].isNumber { sawDigit = true; i = data.index(after: i) }
            }
            if i < data.endIndex, data[i] == "e" || data[i] == "E" {
                i = data.index(after: i)
                if i < data.endIndex, data[i] == "+" || data[i] == "-" { i = data.index(after: i) }
                while i < data.endIndex, data[i].isNumber { i = data.index(after: i) }
            }
            guard sawDigit, let v = Double(data[start..<i]) else { return nil }
            return CGFloat(v)
        }
        func readFlag() -> Bool? {
            skipSpace()
            guard i < data.endIndex, data[i] == "0" || data[i] == "1" else { return nil }
            defer { i = data.index(after: i) }
            return data[i] == "1"
        }
        func nextCommand() -> Character? {
            skipSpace()
            guard i < data.endIndex else { return nil }
            let c = data[i]
            if c.isLetter { i = data.index(after: i); return c }
            return nil
        }

        while i < data.endIndex {
            if let next = nextCommand() { command = next }
            else if !hasPoint { break }
            let absolute = command.isUppercase
            let cmd = Character(command.lowercased())
            switch cmd {
            case "m":
                guard let x = readNumber(), let y = readNumber() else { return path }
                if absolute { cx = x; cy = y } else { cx += x; cy += y }
                path.move(to: CGPoint(x: cx, y: cy))
                startX = cx; startY = cy; hasPoint = true
                command = absolute ? "L" : "l"
            case "l":
                guard let x = readNumber(), let y = readNumber() else { return path }
                if absolute { cx = x; cy = y } else { cx += x; cy += y }
                path.addLine(to: CGPoint(x: cx, y: cy))
                hasPoint = true
            case "h":
                guard let x = readNumber() else { return path }
                cx = absolute ? x : cx + x
                path.addLine(to: CGPoint(x: cx, y: cy))
                hasPoint = true
            case "v":
                guard let y = readNumber() else { return path }
                cy = absolute ? y : cy + y
                path.addLine(to: CGPoint(x: cx, y: cy))
                hasPoint = true
            case "c":
                guard let x1 = readNumber(), let y1 = readNumber(),
                      let x2 = readNumber(), let y2 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { return path }
                let c1 = absolute ? CGPoint(x: x1, y: y1) : CGPoint(x: cx + x1, y: cy + y1)
                let c2 = absolute ? CGPoint(x: x2, y: y2) : CGPoint(x: cx + x2, y: cy + y2)
                let end = absolute ? CGPoint(x: x, y: y) : CGPoint(x: cx + x, y: cy + y)
                path.addCurve(to: end, control1: c1, control2: c2)
                lastCX = c2.x; lastCY = c2.y
                cx = end.x; cy = end.y; hasPoint = true
            case "s":
                guard let x2 = readNumber(), let y2 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { return path }
                let c1 = CGPoint(x: 2 * cx - lastCX, y: 2 * cy - lastCY)
                let c2 = absolute ? CGPoint(x: x2, y: y2) : CGPoint(x: cx + x2, y: cy + y2)
                let end = absolute ? CGPoint(x: x, y: y) : CGPoint(x: cx + x, y: cy + y)
                path.addCurve(to: end, control1: c1, control2: c2)
                lastCX = c2.x; lastCY = c2.y
                cx = end.x; cy = end.y; hasPoint = true
            case "q":
                guard let x1 = readNumber(), let y1 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { return path }
                let c1 = absolute ? CGPoint(x: x1, y: y1) : CGPoint(x: cx + x1, y: cy + y1)
                let end = absolute ? CGPoint(x: x, y: y) : CGPoint(x: cx + x, y: cy + y)
                path.addQuadCurve(to: end, control: c1)
                lastCX = c1.x; lastCY = c1.y
                cx = end.x; cy = end.y; hasPoint = true
            case "t":
                guard let x = readNumber(), let y = readNumber() else { return path }
                let c1 = CGPoint(x: 2 * cx - lastCX, y: 2 * cy - lastCY)
                let end = absolute ? CGPoint(x: x, y: y) : CGPoint(x: cx + x, y: cy + y)
                path.addQuadCurve(to: end, control: c1)
                lastCX = c1.x; lastCY = c1.y
                cx = end.x; cy = end.y; hasPoint = true
            case "z":
                path.closeSubpath()
                cx = startX; cy = startY
            case "a":
                // Flags are single digits and may run into the next number ("a.9.9 0 01.8.7").
                guard let rx = readNumber(), let ry = readNumber(), let rotation = readNumber(),
                      let large = readFlag(), let sweep = readFlag(),
                      let x = readNumber(), let y = readNumber() else { return path }
                let end = absolute ? CGPoint(x: x, y: y) : CGPoint(x: cx + x, y: cy + y)
                addArc(path, from: CGPoint(x: cx, y: cy), to: end, rx: rx, ry: ry, rotation: rotation,
                       large: large, sweep: sweep)
                cx = end.x; cy = end.y
                hasPoint = true
            default:
                return path.isEmpty ? nil : path
            }
            if cmd != "c" && cmd != "s" && cmd != "q" && cmd != "t" {
                lastCX = cx; lastCY = cy
            }
        }
        return path.isEmpty ? nil : path
    }

    /// An SVG elliptical arc (endpoint form, SVG 1.1 F.6.5) as a transformed unit-circle arc.
    private static func addArc(_ path: CGMutablePath, from start: CGPoint, to end: CGPoint, rx: CGFloat, ry: CGFloat,
                               rotation: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rx), ry = abs(ry)
        guard rx > 0, ry > 0, start != end else {
            path.addLine(to: end)
            return
        }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (start.x - end.x) / 2, dy = (start.y - end.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= lambda.squareRoot(); ry *= lambda.squareRoot() }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        let coefficient = (large == sweep ? -1 : 1) * (max(0, numerator / denominator)).squareRoot()
        let cxPrime = coefficient * rx * y1 / ry
        let cyPrime = -coefficient * ry * x1 / rx
        let center = CGPoint(x: cosPhi * cxPrime - sinPhi * cyPrime + (start.x + end.x) / 2,
                             y: sinPhi * cxPrime + cosPhi * cyPrime + (start.y + end.y) / 2)
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let ux = (x1 - cxPrime) / rx, uy = (y1 - cyPrime) / ry
        let vx = (-x1 - cxPrime) / rx, vy = (-y1 - cyPrime) / ry
        let theta = angle(1, 0, ux, uy)
        var delta = angle(ux, uy, vx, vy)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        let transform = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: phi).scaledBy(x: rx, y: ry)
        path.addRelativeArc(center: .zero, radius: 1, startAngle: theta, delta: delta, transform: transform)
    }
}
