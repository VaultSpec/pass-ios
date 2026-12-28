import Foundation
import VaultSpecPassCore

/// A file picked or dropped for importing.
public struct ImportFile: Sendable, Equatable {
    public let name: String
    public let data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

/// Import and export, done by pass-core: the readers for every app Pass imports from, VaultSpec JSON and CSV, and
/// password-protected exports. The file is read and encrypted on this device; it is never uploaded.
extension PassStore {
    /// The apps Pass imports from, in the order to show them.
    public nonisolated static let importSources: [ImportSourceInfo] = VaultSpecPassCore.importSources()

    public nonisolated static func importSource(_ id: String) -> ImportSourceInfo? { importSources.first { $0.id == id } }

    /// Which app and format a file looks like it came from.
    public nonisolated static func detect(_ file: ImportFile) -> (source: ImportSourceInfo, format: ImportFormatInfo)? {
        guard let match = detectImport(name: file.name, data: file.data), let source = importSource(match.source),
              let format = source.formats.first(where: { $0.id == match.format }) else { return nil }
        return (source, format)
    }

    /// A password-protected VaultSpec export.
    public nonisolated static func isEncryptedExport(_ data: Data) -> Bool { VaultSpecPassCore.isEncryptedExport(data: data) }

    /// The shortest export password.
    public nonisolated static var exportPasswordMin: Int { Int(VaultSpecPassCore.exportPasswordMin()) }

    /// `vaultspec-export-2026-12-28.json`, and the like.
    public nonisolated static func exportFileName(_ kind: ExportKind, encrypted: Bool) -> String {
        VaultSpecPassCore.exportFileName(kind: kind, encrypted: encrypted)
    }

    /// Reads a file and says what's in it. Nothing is saved until `runImport`. `password` opens a protected export
    /// (Argon2id: about a second).
    public func readImport(source: String, format: String, file: ImportFile, password: String?) async throws -> ImportPreview {
        let app = app
        return try await core { try app.readImport(source: source, format: format, name: file.name, data: file.data, password: password) }
    }

    /// Makes the vaults the plan asks for and encrypts the items read into them.
    public func runImport(_ plan: ImportPlan, progress: @escaping @Sendable (Int, Int, String) -> Void) async throws -> ImportOutcome {
        let app = app, relay = ImportRelay(progress)
        defer { rebuild() }
        return try await core { try app.runImport(plan: plan, progress: relay) }
    }

    public func cancelImport() {
        let app = app
        Task { _ = try? await core { app.cancelImport() } }
    }

    /// The chosen vaults as VaultSpec JSON (sealed with `password` if given) or CSV. Vaults an organisation keeps from
    /// being exported are left out, and the export goes into the organisation's activity report.
    public func exportVaults(_ kind: ExportKind, vaultIDs: [String], password: String?) async throws -> Data {
        let app = app
        let data = try await core { try app.exportVaults(kind: kind, vaultIds: vaultIDs, password: password) }
        Task { _ = try? await core { app.sendReports() } }
        return data
    }
}

private final class ImportRelay: ImportProgress, @unchecked Sendable {
    private let report: @Sendable (Int, Int, String) -> Void
    init(_ report: @escaping @Sendable (Int, Int, String) -> Void) { self.report = report }
    func progress(done: UInt32, total: UInt32, label: String) { report(Int(done), Int(total), label) }
}

extension ImportSourceInfo: @retroactive Identifiable {}
extension ImportFormatInfo: @retroactive Identifiable {}
