#if os(macOS)
import Foundation

public nonisolated extension ControlPeer {
    /// Command line coding agents. Editors with a terminal of their own aren't here: from outside, what you type
    /// in it and what its agent runs look the same.
    static let agentNames: Set<String> = ["claude", "codex", "cursor-agent", "gemini", "aider", "opencode", "goose", "amp", "crush", "copilot"]

    /// The coding agent running this command, if one is. Its name comes from the program, not from what it says.
    static func agent(in ancestors: [Ancestor]) -> String? {
        for process in ancestors {
            let parts = (process.path ?? "").split(separator: "/").map { $0.lowercased() }
            // Claude Code's program is named after its version: …/claude/versions/2.1.0
            for name in [process.name.lowercased(), parts.last ?? ""] + (parts.contains("versions") ? Array(parts.dropLast()) : [])
            where agentNames.contains(name) { return name }
        }
        return nil
    }

    /// Whether a terminal's approval may cover this command: you'd have typed it there. A coding agent started in
    /// that terminal shares its session, so it asks every time. So does a process cut off from the session's first
    /// one, which is how a program would hide what started it.
    static func mayReuseApproval(ancestors: [Ancestor], pid: pid_t, session: pid_t, agentPIDs: Set<pid_t> = []) -> Bool {
        guard agent(in: ancestors) == nil, agentPIDs.isDisjoint(with: ancestors.map(\.pid)) else { return false }
        return pid == session || ancestors.contains { $0.pid == session }
    }

    func mayReuseApproval(agentPIDs: Set<pid_t> = []) -> Bool {
        Self.mayReuseApproval(ancestors: ancestors, pid: pid, session: session.sessionID, agentPIDs: agentPIDs)
    }
}
#endif
