#if os(macOS)
import Foundation
import Synchronization

public nonisolated extension ControlPeer {
    /// Command line coding agents. Editors with a terminal of their own aren't here: from outside, what you type
    /// in it and what its agent runs look the same.
    static let agentNames: Set<String> = ["claude", "codex", "cursor-agent", "gemini", "aider", "opencode", "goose", "amp", "crush", "copilot"]

    /// More program names to treat as coding agents, from Settings ▸ Developer. Lowercased.
    static var extraAgentNames: Set<String> {
        get { extraAgents.withLock { $0 } }
        set { extraAgents.withLock { $0 = Set(newValue.map { $0.lowercased() }.filter { !$0.isEmpty }) } }
    }
    private static let extraAgents = Mutex<Set<String>>([])

    /// The coding agent running this command, if one is. Its name comes from the program, not from what it says.
    static func agent(in ancestors: [Ancestor]) -> String? {
        let names = agentNames.union(extraAgentNames)
        for process in ancestors {
            let parts = (process.path ?? "").split(separator: "/").map { $0.lowercased() }
            // Claude Code's program is named after its version: …/claude/versions/2.1.0
            for name in [process.name.lowercased(), parts.last ?? ""] + (parts.contains("versions") ? Array(parts.dropLast()) : [])
            where names.contains(name) { return name }
            if let editor = extensionHost(process) { return editor }
        }
        return nil
    }

    /// What an editor's extensions run comes from its extension host, a helper inside the editor's app named
    /// "… Helper (Plugin)": VS Code, Cursor, Windsurf and other VS Code relatives. That's an extension (often an AI
    /// agent), not you typing in the editor's terminal, which runs under a different helper.
    static func extensionHost(_ process: Ancestor) -> String? {
        guard let path = process.path, path.hasSuffix(" Helper (Plugin)"),
              let editor = SSHAgentServer.appName(path) else { return nil }
        return "\(editor) extension"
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
