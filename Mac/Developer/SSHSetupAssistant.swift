import SwiftUI
import PassCore

/// Settings ▸ Developer ▸ Set Up…: the SSH agent from nothing to a signed commit, one step at a time.
/// Each step shows whether it's done, so it doubles as a checkup.
struct SSHSetupAssistant: View {
    @Environment(PassStore.self) private var store
    @Environment(SSHAgentService.self) private var agent
    @Environment(LoginItem.self) private var loginItem
    @Environment(DeveloperSetup.self) private var setup
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    /// Only for git signing: ssh needs no choice, the agent offers every key and the server takes the one it knows.
    @State private var signingKeyID: String?
    @State private var keyName = "GitHub"
    @State private var signTags = true
    @State private var copiedID: String?
    @State private var confirmingSwitch = false

    /// The keys the agent offers to ssh.
    private var keys: [SSHAgentService.KeyStatus] { agent.keyStatuses.filter { $0.problem == nil && agent.offers($0) } }
    private var turnedOff: Int { agent.keyStatuses.filter { $0.problem == nil && !agent.offers($0) }.count }
    /// The key GitHub accepted in the last test.
    private var gitHubKey: SSHAgentService.KeyStatus? { setup.gitHubKey.flatMap { fp in keys.first { $0.fingerprint == fp } } }
    /// The key git signs with now, if it's in Pass.
    private var gitKey: SSHAgentService.KeyStatus? {
        guard let blob = setup.git.publicKey.flatMap(SSHKeys.publicBlob) else { return nil }
        return keys.first { SSHKeys.publicBlob($0.publicKey) == blob }
    }
    /// Picked for you: the one you chose, else the one git uses, else the one GitHub accepted, else the first.
    private var signingKey: SSHAgentService.KeyStatus? {
        keys.first { $0.id == signingKeyID } ?? gitKey ?? gitHubKey ?? keys.first
    }
    private var unlocked: Bool { store.phase == .unlocked }
    private var onlyElsewhere: [String] { setup.keysOnlyInOtherAgent(agent.keyStatuses) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set Up SSH and Git Signing").font(.passTitle(.title2))
                Text("ssh, git and GitHub use the keys in Pass. Private keys never leave Pass, and each use asks for Touch ID.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    keyStep
                    sshStep
                    gitHubStep
                    signingStep
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }

            Divider()
            HStack {
                if !unlocked {
                    Label("Unlock Pass to see and add keys.", systemImage: "lock.fill").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 640, height: 580)
        .onAppear {
            setup.refresh()
            Shared.defaults.set(true, forKey: SSHAgentService.setupShownKey)
        }
    }

    // MARK: Steps

    private var keyStep: some View {
        SetupStep(number: 1, title: "Your SSH keys", done: !keys.isEmpty) {
            if !keys.isEmpty {
                Text(keys.count == 1
                     ? "Pass found 1 key."
                     : "Pass found \(keys.count) keys and offers them all. Each server takes the one it knows, so there's nothing to choose.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(keys) { key in
                        HStack(spacing: 8) {
                            Image(systemName: "key.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(key.title).lineLimit(1)
                            Text(key.type).foregroundStyle(.secondary)
                            if key.id == gitHubKey?.id { Badge(text: "GitHub") }
                            if key.id == gitKey?.id && setup.git.enabled { Badge(text: "Signs commits") }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if keys.count > 5 {
                    Label("Servers usually stop after 6 tries, so with \(keys.count) keys some hosts may refuse you. In Settings ▸ Developer, use “Use for a Host…” on a key to send only that key to a host.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.pass(.callout)).fixedSize(horizontal: false, vertical: true)
                }
                if turnedOff > 0 {
                    Text("\(turnedOff) more \(turnedOff == 1 ? "key is" : "keys are") turned off for ssh in Settings ▸ Developer.")
                        .font(.pass(.caption)).foregroundStyle(.secondary)
                }
            } else {
                Text("Create a new Ed25519 key, the kind GitHub recommends, or add an existing one as an SSH Key item (File ▸ New Item…, then Import).")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("Name", text: $keyName).frame(width: 180)
                    Button("Create Key") { setup.createKey(in: store, name: keyName.isEmpty ? "SSH Key" : keyName) }
                        .disabled(!unlocked || setup.working == .key)
                    if setup.working == .key { ProgressView().controlSize(.small) }
                }
            }
            outcome(.key)
        }
    }

    /// ssh goes through Pass: the agent is running and ~/.ssh/config points at it.
    private var connected: Bool { agent.isRunning && setup.usesPass }

    /// One click: start the agent, point ssh at it, and open Pass at login so the agent is always there.
    private func turnOn() {
        agent.enabled = true
        if !setup.usesPass { setup.useForSSH(true) }
        if !loginItem.isEnabled { loginItem.set(true) }
    }

    private var sshStep: some View {
        SetupStep(number: 2, title: "Use Pass for ssh", done: connected) {
            if connected {
                Text("Every ssh connection, git push and pull goes through Pass.").foregroundStyle(.secondary)
                Toggle("Open Pass at login, in the background, so the agent is always there",
                       isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.set($0) }))
                Button("Stop Using Pass for ssh") { setup.useForSSH(false) }
            } else {
                Text("Turns on the agent, adds three lines to the top of ~/.ssh/config (the old file is kept as config.before-vaultspec) and opens Pass at login. You can undo it here.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let other = setup.otherAgentName {
                    Label("ssh uses \(other)'s agent now. After this it uses Pass for every host.", systemImage: "info.circle")
                    if !onlyElsewhere.isEmpty {
                        Text("These keys are only in \(other), so they'd stop working: \(onlyElsewhere.joined(separator: ", ")). Add them to Pass first: export each private key from \(other), then import it in a new SSH Key item.")
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let error = agent.error { Text(error).foregroundStyle(.red).font(.pass(.callout)) }
                Button("Turn On") {
                    if onlyElsewhere.isEmpty || setup.usesPass { turnOn() } else { confirmingSwitch = true }
                }
                .buttonStyle(.borderedProminent)
                .confirmationDialog("Use Pass for ssh anyway?", isPresented: $confirmingSwitch) {
                    Button("Use Pass for ssh") { turnOn() }
                } message: {
                    Text("\(onlyElsewhere.count) key\(onlyElsewhere.count == 1 ? "" : "s") in \(setup.otherAgentName ?? "the other agent") won't be offered until you add them to Pass.")
                }
            }
            if let error = loginItem.error { Text(error).foregroundStyle(.red).font(.pass(.callout)) }
            outcome(.ssh)
        }
    }

    private var gitHubStep: some View {
        SetupStep(number: 3, title: "Connect GitHub", done: setup.outcome(for: .github)?.failed == false || gitHubKey != nil) {
            Text("Add a public key in GitHub twice: as an Authentication key, and as a Signing key for Verified commits. If GitHub already has it, just test.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(keys) { key in
                    HStack {
                        Text(key.title).lineLimit(1)
                        Text(key.fingerprint).font(.passMono(.caption)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(copiedID == key.id ? "Copied" : "Copy Public Key") {
                            Clipboard.copy(key.publicKey, secret: false); copiedID = key.id
                        }
                        .controlSize(.small)
                    }
                }
            }
            if let gitHubKey {
                Text("GitHub accepted “\(gitHubKey.title)”.").font(.pass(.callout)).foregroundStyle(.secondary)
            }
            HStack {
                Button("Open GitHub SSH Keys") { openURL(URL(string: "https://github.com/settings/ssh/new")!) }
                Button("Test Connection") { setup.testGitHub() }
                    .disabled(!connected || setup.working == .github)
                    .help(connected ? "Runs ssh -T git@github.com" : "Turn on step 2 first")
                if setup.working == .github { ProgressView().controlSize(.small) }
            }
            outcome(.github)
        }
    }

    private var signingStep: some View {
        SetupStep(number: 4, title: "Sign git commits", done: setup.git.enabled) {
            if let other = setup.git.otherSetup {
                Label("\(other) Pass takes over, and puts that back if you turn this off.", systemImage: "info.circle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if setup.git.enabled {
                let current = gitKey
                Text("Every commit\(setup.git.signsTags ? " and tag" : "") is signed with \(current.map { "“\($0.title)”" } ?? "a key that isn't in Pass any more"), in every repository\(setup.git.email.map { ", as \($0)" } ?? "").")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if keys.count > 1 { signingPicker }
                HStack {
                    if let key = signingKey, current?.id != key.id {
                        Button("Use “\(key.title)” Instead") { setup.setGitSigning(true, publicKey: key.publicKey, signTags: setup.git.signsTags) }
                    }
                    Button("Test Signing") { if let current { setup.testSigning(publicKey: current.publicKey) } }
                        .disabled(current == nil || !agent.isRunning || setup.working != nil)
                    Button(setup.git.restoresPrevious ? "Stop and Restore Previous Signing" : "Stop Signing") {
                        setup.setGitSigning(false, publicKey: nil, signTags: false)
                    }
                    if setup.working == .git || setup.working == .test { ProgressView().controlSize(.small) }
                }
            } else {
                Text("Sets git's global config to sign through Pass. Git needs one key for this; Pass picks the one GitHub accepted, or you can choose. A copy of ~/.gitconfig is kept as .gitconfig.before-vaultspec.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if setup.git.email == nil {
                    Label("Set your git email first: git config --global user.email you@example.com", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                signingPicker
                Toggle("Sign tags too", isOn: $signTags)
                HStack {
                    Button("Sign Commits") {
                        setup.setGitSigning(true, publicKey: signingKey?.publicKey, signTags: signTags)
                    }
                    .disabled(signingKey == nil || setup.working == .git)
                    if setup.working == .git { ProgressView().controlSize(.small) }
                }
            }
            outcome(.git)
            outcome(.test)
        }
    }

    @ViewBuilder
    private var signingPicker: some View {
        if keys.count > 1 {
            Picker("Sign with", selection: Binding(get: { signingKey?.id }, set: { signingKeyID = $0 })) {
                ForEach(keys) { key in
                    Text(key.id == gitHubKey?.id ? "\(key.title) · \(key.type) (GitHub)" : "\(key.title) · \(key.type)").tag(Optional(key.id))
                }
            }
            .frame(maxWidth: 380)
        } else if let key = signingKey {
            Text("Signs with “\(key.title)”.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func outcome(_ job: DeveloperSetup.Job) -> some View {
        if let outcome = setup.outcome(for: job) {
            Label(outcome.text, systemImage: outcome.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(outcome.failed ? .red : .green)
                .font(.pass(.callout))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// A small tag next to a key: "GitHub", "Signs commits".
private struct Badge: View {
    let text: String
    var body: some View {
        Text(text).font(.pass(.caption2, weight: .medium)).foregroundStyle(.green)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(.green.opacity(0.15), in: .capsule)
    }
}

/// A numbered step with a done mark.
private struct SetupStep<Content: View>: View {
    let number: Int
    let title: String
    let done: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(done ? AnyShapeStyle(.green) : AnyShapeStyle(.quaternary))
                if done {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.pass(.callout, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.pass(.headline, weight: .semibold))
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number), \(title)\(done ? ", done" : "")")
    }
}
