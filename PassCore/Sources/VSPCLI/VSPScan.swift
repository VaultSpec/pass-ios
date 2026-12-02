#if os(macOS)
import Foundation
import PassCore

/// `vsp scan`: secrets written in plain text in a project. Runs entirely here: nothing is sent, and a value is
/// never printed whole.
struct SecretScan {
    struct Finding: Encodable, Equatable { let file: String; let line: Int; let kind: String; let preview: String }

    static let patterns: [(kind: String, regex: String)] = [
        ("Private key", #"-----BEGIN (?:RSA |EC |OPENSSH |DSA |ENCRYPTED )?PRIVATE KEY-----"#),
        ("AWS access key", #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),
        ("GitHub token", #"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{60,})\b"#),
        ("Stripe key", #"\b[sr]k_live_[A-Za-z0-9]{16,}\b"#),
        ("Slack token", #"\bxox[abprs]-[A-Za-z0-9-]{20,}\b"#),
        ("Anthropic key", #"\bsk-ant-[A-Za-z0-9_-]{20,}"#),
        ("OpenAI key", #"\bsk-(?:proj-)?[A-Za-z0-9_-]{32,}"#),
        ("Google API key", #"\bAIza[0-9A-Za-z_-]{35}"#),
        ("JSON web token", #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#),
        ("Password in a URL", #"\b[a-z][a-z0-9+.-]*://[^\s:/@'"]+:([^\s@/'"$<{]{6,})@"#),
        ("Secret assignment", #"(?i)\b[A-Z0-9_]*(?:SECRET|TOKEN|PASSWORD|API_?KEY)[A-Z0-9_]*["']?\s*[:=]\s*["']([^"'\s$<{]{12,})["']"#),
    ]

    /// What's in one line, the most specific kind first.
    static func find(in line: String) -> (kind: String, value: String)? {
        for (kind, pattern) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { continue }
            let range = match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range
            guard let r = Range(range, in: line) else { continue }
            let value = String(line[r])
            let placeholder = ["example", "changeme", "placeholder", "xxxx", "your_", "your-", "vs://"].contains { value.lowercased().contains($0) }
            if !placeholder { return (kind, value) }
        }
        return nil
    }

    static func preview(_ value: String) -> String { value.hasPrefix("-----") ? "-----BEGIN…" : "\(value.prefix(4))… (\(value.count) characters)" }

    /// The files git would show, tracked or not yet ignored; outside git, every file that isn't hidden.
    static func files(_ root: URL) -> [URL] {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // Nothing the project configures may run.
        process.arguments = ["-c", "core.fsmonitor=false", "-C", root.path, "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus == 0 {
                return Set(data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }).sorted().map { root.appending(path: $0) }
            }
        }
        let skip: Set<String> = ["node_modules", ".git", ".build", "build", "dist", "Pods", "DerivedData"]
        var out: [URL] = []
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        for case let url as URL in walk { if skip.contains(url.lastPathComponent) { walk.skipDescendants() } else { out.append(url) } }
        return out.sorted { $0.path < $1.path }
    }

    static func run(_ root: URL) -> [Finding] {
        let base = root.standardizedFileURL.path
        var out: [Finding] = []
        for url in files(root) {
            // Links aren't followed: they can point anywhere, or at a pipe that never ends.
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
                  let size = values.fileSize, size <= 1_000_000,
                  let data = try? Data(contentsOf: url), !data.prefix(8000).contains(0) else { continue }
            let path = url.standardizedFileURL.path
            let name = path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
            for (index, line) in String(decoding: data, as: UTF8.self).components(separatedBy: .newlines).enumerated() where line.count <= 20_000 {
                if let (kind, value) = find(in: line) { out.append(Finding(file: name, line: index + 1, kind: kind, preview: preview(value))) }
            }
        }
        return out
    }
}

extension VSPCommand {
    func scan(_ args: [String]) throws -> Int32 {
        let a = try Arguments(args, valued: [], flags: ["json"])
        try a.expect(0...1, "vsp scan [folder] [--json]")
        let root = console.path(a.positional.first ?? ".")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { throw VSPError.failed("That folder doesn't exist.") }
        let found = SecretScan.run(root)
        if a.flag("json") { try printJSON(found) }
        else if found.isEmpty { console.line("No plain-text secrets found.") }
        else {
            // A file's name is the project's: control characters in it mustn't reach the terminal.
            for f in found { console.line("\(String(f.file.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 })):\(f.line)  \(f.kind)  \(f.preview)") }
            console.line("\n\(found.count) possible secret\(found.count == 1 ? "" : "s"). Move .env values with vsp env import, and replace what was ever committed.")
        }
        return found.isEmpty ? ExitCode.ok : ExitCode.failure
    }
}
#endif
