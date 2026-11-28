#if os(macOS)
import Foundation
import PassCore

/// Where vsp gets its answers: the Mac app over the control socket, or a fake in tests.
public protocol VSPBackend: Sendable {
    func call(_ method: Control.Method, _ params: Control.Params) async throws -> Control.Result
}

/// Exit codes, documented in `vsp help`.
public enum ExitCode {
    public static let ok: Int32 = 0
    /// Something failed: a value wasn't found, a file couldn't be written.
    public static let failure: Int32 = 1
    /// The command line was wrong.
    public static let usage: Int32 = 2
    /// VaultSpec Pass isn't running or can't be reached.
    public static let unavailable: Int32 = 3
    /// You declined the approval, or Pass is locked or signed out.
    public static let denied: Int32 = 4
}

public struct VSPError: Error, Equatable {
    public let code: Int32
    public let message: String
    public init(_ code: Int32, _ message: String) { self.code = code; self.message = message }

    static func usage(_ message: String) -> VSPError { VSPError(ExitCode.usage, message) }
    static func failed(_ message: String) -> VSPError { VSPError(ExitCode.failure, message) }

    /// How an answer from the app maps to an exit code.
    static func from(_ failure: Control.Failure) -> VSPError {
        switch failure.code {
        case .denied, .locked, .signedOut, .notAllowed: VSPError(ExitCode.denied, failure.message)
        case .invalid: VSPError(ExitCode.usage, failure.message)
        default: VSPError(ExitCode.failure, failure.message)
        }
    }
}

/// Output, input, environment and working directory, swappable in tests.
public struct Console: Sendable {
    public var out: @Sendable (String) -> Void
    public var err: @Sendable (String) -> Void
    public var readInput: @Sendable () -> Data
    public var environment: [String: String]
    public var cwd: URL
    public var outIsTerminal: Bool
    /// A child's output in `vsp run`, as bytes.
    public var rawOut: @Sendable (Data) -> Void
    public var rawErr: @Sendable (Data) -> Void

    public init(out: @escaping @Sendable (String) -> Void, err: @escaping @Sendable (String) -> Void,
                readInput: @escaping @Sendable () -> Data, environment: [String: String], cwd: URL, outIsTerminal: Bool,
                rawOut: (@Sendable (Data) -> Void)? = nil, rawErr: (@Sendable (Data) -> Void)? = nil) {
        self.out = out; self.err = err; self.readInput = readInput
        self.environment = environment; self.cwd = cwd; self.outIsTerminal = outIsTerminal
        self.rawOut = rawOut ?? { out(String(decoding: $0, as: UTF8.self)) }
        self.rawErr = rawErr ?? { err(String(decoding: $0, as: UTF8.self)) }
    }

    public static var standard: Console {
        Console(
            out: { FileHandle.standardOutput.write(Data($0.utf8)) },
            err: { FileHandle.standardError.write(Data($0.utf8)) },
            readInput: { FileHandle.standardInput.readDataToEndOfFile() },
            environment: ProcessInfo.processInfo.environment,
            cwd: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            outIsTerminal: isatty(STDOUT_FILENO) == 1,
            rawOut: { FileHandle.standardOutput.write($0) },
            rawErr: { FileHandle.standardError.write($0) }
        )
    }

    func line(_ text: String = "") { out(text + "\n") }
    func warn(_ text: String) { err("vsp: " + text + "\n") }

    func path(_ text: String) -> URL {
        let expanded = (text as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : cwd.appending(path: expanded)
    }
}

/// A small argument parser: `--name value`, `--name=value`, `-n value`, flags, and `--` ending options.
struct Arguments {
    private(set) var positional: [String] = []
    private var options: [String: [String]] = [:]
    private var flags: Set<String> = []
    /// Everything after `--`.
    private(set) var rest: [String]?

    /// `valued` names take a value; others are flags. Names are given without dashes; `aliases` maps "o" → "output".
    init(_ args: [String], valued: Set<String>, flags known: Set<String>, aliases: [String: String] = [:]) throws {
        var index = 0
        while index < args.count {
            let arg = args[index]
            index += 1
            if arg == "--" { rest = Array(args[index...]); break }
            guard arg.hasPrefix("-"), arg.count > 1, !(arg.dropFirst().allSatisfy(\.isNumber)) else {
                positional.append(arg)
                continue
            }
            var name = String(arg.drop { $0 == "-" })
            var inline: String?
            if let eq = name.firstIndex(of: "=") {
                inline = String(name[name.index(after: eq)...])
                name = String(name[..<eq])
            }
            name = aliases[name] ?? name
            if valued.contains(name) {
                if let inline { options[name, default: []].append(inline); continue }
                guard index < args.count else { throw VSPError.usage("--\(name) needs a value.") }
                options[name, default: []].append(args[index])
                index += 1
            } else if known.contains(name) {
                guard inline == nil else { throw VSPError.usage("--\(name) doesn't take a value.") }
                flags.insert(name)
            } else {
                throw VSPError.usage("Unknown option \(arg). See `vsp help`.")
            }
        }
    }

    func value(_ name: String) -> String? { options[name]?.last }
    func values(_ name: String) -> [String] { options[name] ?? [] }
    func flag(_ name: String) -> Bool { flags.contains(name) }

    func int(_ name: String) throws -> Int? {
        guard let text = value(name) else { return nil }
        guard let number = Int(text), number > 0 else { throw VSPError.usage("--\(name) must be a positive number.") }
        return number
    }

    func expect(_ count: ClosedRange<Int>, _ usage: String) throws {
        guard count.contains(positional.count) else { throw VSPError.usage("Usage: \(usage)") }
    }
}

/// "Work/Stripe", "vs://Work/Stripe", "Stripe" or an item ID, as the app's item locator.
struct ItemLocator {
    let vault: String?
    let item: String

    init(_ text: String) throws {
        var body = text
        if SecretReference.isReference(text) { body = String(text.trimmingCharacters(in: .whitespaces).dropFirst(SecretReference.scheme.count)) }
        let parts = body.split(separator: "/", omittingEmptySubsequences: false).map { String($0).removingPercentEncoding ?? String($0) }
        switch parts.count {
        case 1 where !parts[0].isEmpty: vault = nil; item = parts[0]
        case 2 where !parts[0].isEmpty && !parts[1].isEmpty: vault = parts[0]; item = parts[1]
        default: throw VSPError.usage("Name an item as Vault/Item, Item, or its ID (got “\(text)”). Encode a / in a name as %2F.")
        }
    }

    var params: Control.Params { Control.Params(vault: vault, item: item) }
}

extension Control.Params {
    func with(command: String, cwd: URL) -> Control.Params {
        var copy = self
        copy.command = command
        copy.cwd = cwd.path
        return copy
    }
}
#endif
