#if os(macOS) // the vsp CLI, the importer's zip files and browser links are Mac-only
import Foundation
import Testing
@testable import PassCore
@testable import VSPCLI

struct ScanTests {
    // Built in pieces, so this file isn't itself a finding.
    static let aws = "AKIA" + "Q3EGRZ7XKD2MNOPV"
    static let gh = "ghp_" + String(repeating: "aB3", count: 12)
    static let stripe = "sk_" + "live_" + "4eC39HqLyjWDarjtT1zdp7dc"

    static let cases: [(String, String)] = {
        var out: [(String, String)] = [(aws, "AWS access key"), (gh, "GitHub token"), (stripe, "Stripe key")]
        out.append(("-----BEGIN OPENSSH PRIVATE " + "KEY-----", "Private key"))
        out.append(("sk-ant-" + String(repeating: "x9", count: 20), "Anthropic key"))
        out.append(("DB=postgres://app:" + "s3cr3tpw9@db/x", "Password in a URL"))
        out.append(("api_" + "key = 'f83hf8h3f8h3f8h3'", "Secret assignment"))
        out.append(("{\"dbPass" + "word\": \"f83hf8h3f8h3f8h3\"}", "Secret assignment"))
        return out
    }()

    @Test(arguments: cases)
    func finds(_ line: String, _ kind: String) { #expect(SecretScan.find(in: line)?.kind == kind) }

    @Test(arguments: ["const x = 5", "API_KEY=vs://Work/API/key", "password = \"${DB_PASSWORD}\"", "token: 'your_token_goes_here'",
                      "postgres://user:${PASS}@host/db", "https://example.com:8080/a@b", "AKIAIOSFODNN7EXAMPLE"])
    func ignores(_ line: String) { #expect(SecretScan.find(in: line) == nil) }

    @Test func scansAFolderWithoutPrintingValues() async throws {
        let dir = try tempDir()
        let outside = try tempDir()
        try "x=\(Self.stripe)\n".write(to: outside.appending(path: "o"), atomically: true, encoding: .utf8)
        try "ok\nkey=\(Self.gh)\n".write(to: dir.appending(path: "config.ini"), atomically: true, encoding: .utf8)
        try (Data([0, 1]) + Data(Self.gh.utf8)).write(to: dir.appending(path: "binary"))
        try FileManager.default.createSymbolicLink(at: dir.appending(path: "link"), withDestinationURL: outside.appending(path: "o"))
        mkfifo(dir.appending(path: "pipe").path, 0o600)
        for args in [["scan", dir.path], ["scan", dir.path, "--json"]] {
            let (command, out) = cli(FakeBackend(data: fixture()))
            let status = await command.main(args)
            #expect(status == 1)
            #expect(out.out.contains("config.ini") && out.out.contains("GitHub token"))
            #expect(!(out.out + out.err).contains(Self.gh) && !out.out.contains("link") && !out.out.contains("binary"))
        }
        try FileManager.default.removeItem(at: dir.appending(path: "config.ini"))
        #expect(SecretScan.run(dir).isEmpty)
    }

    /// A project can't make the scan run something.
    @Test func gitIsAskedSafely() throws {
        let dir = try tempDir()
        func git(_ args: String...) throws {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", dir.path] + args
            p.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "PATH": "/usr/bin:/bin"]
            try p.run(); p.waitUntilExit()
        }
        try git("init", "-q")
        try "#!/bin/sh\ntouch \(dir.path)/ran\n".write(to: dir.appending(path: "hook.sh"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appending(path: "hook.sh").path)
        try git("config", "core.fsmonitor", dir.path + "/hook.sh")
        try "ignored.txt\n".write(to: dir.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        for name in ["ignored.txt", "seen.txt"] { try "k=\(Self.gh)".write(to: dir.appending(path: name), atomically: true, encoding: .utf8) }
        #expect(SecretScan.run(dir).map(\.file) == ["seen.txt"])
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "ran").path))
    }
}

@Suite(.serialized)
struct TimeoutTests {
    private func run(_ script: String, _ seconds: Double) throws -> (Int32, String, Double) {
        let captured = Captured(), start = Date()
        let status = try Runner.run(["sh", "-c", script], environment: ["PATH": "/usr/bin:/bin"], cwd: URL(fileURLWithPath: "/tmp"), mask: ["hunter22"],
                                    out: { captured.addOut(String(decoding: $0, as: UTF8.self)) }, err: { _ in }, input: false, timeout: seconds)
        return (status, captured.out, Date().timeIntervalSince(start))
    }

    @Test func aQuickCommandIsUnaffected() throws {
        let (status, out, _) = try run("echo hi hunter22; exit 3", 20)
        #expect(status == 3 && out.contains("hi") && !out.contains("hunter22"))
    }

    @Test func aSlowCommandAndWhatItStartedAreEnded() throws {
        let mark = "31\(Int.random(in: 100...999)).5"
        let (status, _, took) = try run("sleep \(mark) & sleep \(mark)", 1)
        #expect(status == Runner.timedOut && took < 8)
        usleep(200_000)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); p.arguments = ["-f", "sleep \(mark)"]
        p.standardOutput = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 1, "nothing it started is left")
    }

    @Test func ignoringTheSignalDoesNotHelp() throws {
        let (status, _, took) = try run("trap '' TERM; while :; do sleep 0.1; done", 1)
        // About 4 seconds here (the timeout, two to give way, then the kill); shared CI machines can be much slower.
        // What matters is that it ends at all: the script never would.
        #expect(status == Runner.timedOut && took < 30)
    }

    @Test func aProcessLeftBehindCannotHoldItOpen() throws {
        let (status, out, took) = try run("sleep 60 & echo done", 30)
        #expect(status == 0 && out.contains("done") && took < 8)
    }
}

struct AgentLogTests {
    /// Nothing that's kept about a request can hold a value.
    @Test func plansHoldNoValues() throws {
        let data = try agentFixture()
        let agent = { () -> AgentData in
            var state = AgentState(); state.grants = [AgentGrant(vaultID: "v1", write: true)]
            return AgentData(state: state, client: claude, data: data)
        }()
        let secrets = ["sk_live_supersecret", "hunter22", "bank-pass-999", "JBSWY3DPEHPK3PXP"]
        for (method, params) in [(Control.Method.agentGetEnv, Control.Params(vault: "Work", item: "API")),
                                 (.agentResolve, .init(refs: ["vs://Work/Stripe/password", "vs://Work/Bank/password"]))] {
            let plan = try agent.plan(method, params)
            for target in plan.targets {
                let event = AgentEvent(client: "c", action: plan.verb, item: "\(target.name) (\(target.vault))", fields: target.fields, allowed: true)
                let text = String(decoding: try JSONEncoder().encode(event), as: UTF8.self) + plan.prompt(client: claude, reason: nil, detail: nil)
                for secret in secrets { #expect(!text.contains(secret)) }
            }
        }
    }
}
#endif
