#if os(macOS) // the vsp CLI, the importer's zip files and browser links are Mac-only
import Foundation
import Testing
@testable import PassCore
@testable import VSPCLI

/// Ways another process could end up speaking on vsp's connection to the app.
@Suite(.serialized) struct ControlSecurityTests {
    private func server(_ accept: @escaping @Sendable (ControlPeer) -> Bool) throws -> (ControlServer, String) {
        let path = FileManager.default.temporaryDirectory.appending(path: "vsp-\(UUID().uuidString.prefix(6)).sock").path
        let data = fixture()
        let server = ControlServer(path: path, accept: accept) { request, _ in
            Control.Response(id: request.id, result: Control.Result(resolved: data.resolve(request.params.refs ?? [])))
        }
        try server.start()
        return (server, path)
    }

    /// `vsp run -- npm start`: nothing it runs may inherit the approved connection.
    @Test func childrenDontInheritTheConnection() async throws {
        let (server, path) = try server { $0.pid == getpid() }
        defer { server.stop() }
        let backend = SocketBackend(path: path, bundleID: "com.vaultspec.invalid.test")
        _ = try await backend.call(.resolve, Control.Params(refs: ["vs://Work/Stripe/password"]))
        let script = """
        import os, socket, json
        for fd in range(3, 256):
            try: s = socket.socket(fileno=os.dup(fd))
            except OSError: continue
            try:
                s.settimeout(1)
                if s.family != socket.AF_UNIX or \(String(reflecting: path)) not in (s.getpeername(), s.getsockname()): continue
                print("INHERITED", fd)
            except OSError: pass
        """
        let out = Captured()
        _ = try Runner.run(["/usr/bin/python3", "-c", script], environment: ["PATH": "/usr/bin:/bin"],
                           cwd: FileManager.default.temporaryDirectory, mask: [],
                           out: { out.addOut(String(decoding: $0, as: UTF8.self)) }, err: { out.addErr(String(decoding: $0, as: UTF8.self)) })
        #expect(out.out.isEmpty, "\(out.out) \(out.err)")
        #expect(out.err.isEmpty, "\(out.err)")
    }

    /// Connect, fork, exec an allowed program, and let the fork talk: the connection belongs to the program
    /// that made it, not to whatever the process has become.
    @Test(arguments: [false, true], [false, true]) func execAfterConnectingIsntTrusted(beforeAccept: Bool, silent: Bool) async throws {
        let (server, path) = try server { peer in
            usleep(1_200_000) // the connecting process has exec'd by now
            return peer.executablePath == "/bin/sleep"
        }
        defer { server.stop() }
        let script = """
        import os, socket, time
        # A first connection keeps the server busy, so the second is accepted only after the exec.
        if \(beforeAccept ? "True" : "False"):
            decoy = socket.socket(socket.AF_UNIX); decoy.connect(\(String(reflecting: path)))
        s = socket.socket(socket.AF_UNIX); s.connect(\(String(reflecting: path))); s.set_inheritable(True)
        if os.fork() == 0:
            # The kernel reports the last process to use a socket, so staying silent hides the fork.
            if \(silent ? "True" : "False"): time.sleep(3.5)
            s.sendall(b'{"id":1,"method":"resolve","params":{"refs":["vs://Work/Stripe/password"]}}\\n')
            s.settimeout(4)
            try: print(s.recv(4096).decode(), flush=True)
            except OSError as e: print("closed", e, flush=True)
            os._exit(0)
        os.execv("/bin/sleep", ["sleep", "7"])
        """
        let out = Captured()
        _ = try Runner.run(["/usr/bin/python3", "-c", script], environment: ["PATH": "/usr/bin:/bin"],
                           cwd: FileManager.default.temporaryDirectory, mask: [],
                           out: { out.addOut(String(decoding: $0, as: UTF8.self)) }, err: { out.addErr(String(decoding: $0, as: UTF8.self)) })
        #expect(!out.out.contains("sk_live_supersecret"), "another process got a secret: \(out.out)")
        #expect(out.out.contains("not_allowed") || out.out.contains("closed") || out.err.contains("BrokenPipe"), "\(out.out) \(out.err)")
    }

    /// A client that hangs up before it's accepted can't be given SO_NOSIGPIPE, and writing to it would end the app.
    @Test func hangingUpEarlyDoesntEndTheApp() async throws {
        let (server, path) = try server { _ in usleep(300_000); return false }
        defer { server.stop() }
        let script = """
        import socket, time
        def c(): s = socket.socket(socket.AF_UNIX); s.connect(\(String(reflecting: path))); return s
        first = c()
        for _ in range(5): c().close()
        last = c(); last.settimeout(8); print(last.recv(400).decode(), flush=True)
        """
        let out = Captured()
        _ = try Runner.run(["/usr/bin/python3", "-c", script], environment: ["PATH": "/usr/bin:/bin"],
                           cwd: FileManager.default.temporaryDirectory, mask: [],
                           out: { out.addOut(String(decoding: $0, as: UTF8.self)) }, err: { out.addErr(String(decoding: $0, as: UTF8.self)) })
        #expect(out.out.contains("not_allowed"), "\(out.out) \(out.err)")
    }
}
#endif
