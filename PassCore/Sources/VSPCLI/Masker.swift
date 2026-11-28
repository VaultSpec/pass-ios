#if os(macOS)
import Foundation

/// Hides secret values in a stream of output, including when a value is split across reads. Also hides
/// the base64, base64url and URL-encoded forms of each value, since programs often print those.
final class Masker {
    static let replacement = Data("<concealed by VaultSpec>".utf8)

    private let patterns: [[UInt8]]
    private let firstBytes: Set<UInt8>
    private var pending: [UInt8] = []

    /// Values shorter than 3 characters aren't masked: they'd hide ordinary text.
    init(secrets: [String]) {
        var set = Set<[UInt8]>()
        for value in secrets where value.count >= 3 {
            for variant in Self.variants(value) where variant.count >= 3 { set.insert(Array(variant.utf8)) }
        }
        patterns = set.sorted { $0.count > $1.count }
        firstBytes = Set(patterns.compactMap(\.first))
    }

    static func variants(_ value: String) -> [String] {
        let data = Data(value.utf8)
        let base64 = data.base64EncodedString()
        let unpadded = base64.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        let url = unpadded.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let percent = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
        return [value, base64, unpadded, url, percent]
    }

    var isEmpty: Bool { patterns.isEmpty }

    /// Output that is safe to write now. Bytes that might begin a secret are held until the next call.
    func feed(_ chunk: Data) -> Data {
        guard !patterns.isEmpty else { return chunk }
        let buffer = pending + Array(chunk)
        pending = []
        return scan(buffer, final: false)
    }

    /// Whatever was held back, masked, at the end of the stream.
    func finish() -> Data {
        let buffer = pending
        pending = []
        return scan(buffer, final: true)
    }

    private func scan(_ buffer: [UInt8], final: Bool) -> Data {
        var out = Data()
        out.reserveCapacity(buffer.count)
        var i = 0
        scan: while i < buffer.count {
            let byte = buffer[i]
            if firstBytes.contains(byte) {
                for pattern in patterns {
                    let available = buffer.count - i
                    if available >= pattern.count {
                        if buffer[i..<(i + pattern.count)].elementsEqual(pattern) {
                            out.append(Self.replacement)
                            i += pattern.count
                            continue scan
                        }
                    } else if !final, buffer[i...].elementsEqual(pattern[0..<available]) {
                        // Could be the start of a secret that continues in the next read.
                        pending = Array(buffer[i...])
                        break scan
                    }
                }
            }
            out.append(byte)
            i += 1
        }
        return out
    }
}
#endif
