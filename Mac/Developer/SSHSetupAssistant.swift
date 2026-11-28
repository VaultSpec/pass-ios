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

    @State private var keyID: String?
    @State private var keyName = "GitHub"
    @State private var signTags = true
    @State private var copied = false
    @State private var confirmingSwitch = false

    private var keys: [SSHAgentService.KeyStatus] { agent.keyStatuses.filter { $0.problem == nil } }
    private var key: SSHAgentService.KeyStatus? { keys.first { $0.id == keyID } ?? keys.first }
    private var unlocked: Bool { store.phase == .unlocked }
    private var onlyElsewhere: [String] { setup.keysOnlyInOtherAgent(agent.keyStatuses) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set Up SSH and Git Signing").font(.title2.weight(.semibold))
                Text("Use the SSH keys in Pass for ssh, git and GitHub. Private keys never leave Pass; each use asks for Touch ID.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    agentStep
                    keyStep
                    sshStep
                    gitHubStep
                    signingStep
                    loginStep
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
        .frame(width: 640, height: 680)
        .onAppear {
            setup.refresh()
            Shared.defaults.set(true, forKey: SSHAgentService.setupShownKey)
        }
        .onChange(of: keys.map(\.id)) { if keyID == nil || !keys.contains(where: { $0.id == keyID }) { keyID = keys.first?.id } }
    }

    // MARK: Steps

    private var agentStep: some View {
        @Bindable var agent = agent
        return SetupStep(number: 1, title: "Turn on the SSH agent", done: agent.isRunning) {
            if agent.isRunning {
                Text("Running at \(SSHAgentService.displayPath).").foregroundStyle(.secondary)
            } else {
                if let error = agent.error { Text(error).foregroundStyle(.red) }
                Button("Turn On") { agent.enabled = true }
            }
        }
    }

    private var keyStep: some View {
        SetupStep(number: 2, title: "Have an SSH key in Pass", done: !keys.isEmpty) {
            if !keys.isEmpty {
                Picker("Key", selection: Binding(get: { key?.id }, set: { keyID = $0 })) {
                    ForEach(keys) { Text("\($0.title) · \($0.type)").tag(Optional($0.id)) }
                }
                .frame(maxWidth: 380)
                Text("The next steps use this key.").font(.caption).foregroundStyle(.secondary)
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

    private var sshStep: some View {
        SetupStep(number: 3, title: "Have ssh use Pass", done: setup.usesPass) {
            if setup.usesPass {
                Text("~/.ssh/config sends every ssh connection to Pass.").foregroundStyle(.secondary)
                if let other = setup.otherAgentName {
                    Text("Your \(other) agent is still in the file, after Pass, but ssh uses the first one it finds.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Stop Using Pass for ssh") { setup.useForSSH(false) }
            } else {
                Text("Adds three lines to the top of ~/.ssh/config. The current file is kept as config.before-vaultspec, and you can undo this here.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let other = setup.otherAgentName {
                    Label("ssh uses \(other)'s agent now. After this it uses Pass for every host.", systemImage: "info.circle")
                    if !onlyElsewhere.isEmpty {
                        Text("These keys are only in \(other), so they'd stop working: \(onlyElsewhere.joined(separator: ", ")). Add them to Pass first: export each private key from \(other), then import it in a new SSH Key item.")
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button("Use Pass for ssh") {
                    if onlyElsewhere.isEmpty { setup.useForSSH(true) } else { confirmingSwitch = true }
                }
                .confirmationDialog("Use Pass for ssh anyway?", isPresented: $confirmingSwitch) {
                    Button("Use Pass for ssh") { setup.useForSSH(true) }
                } message: {
                    Text("\(onlyElsewhere.count) key\(onlyElsewhere.count == 1 ? "" : "s") in \(setup.otherAgentName ?? "the other agent") won't be offered until you add them to Pass.")
                }
            }
            outcome(.ssh)
        }
    }

    private var gitHubStep: some View {
        SetupStep(number: 4, title: "Add the key to GitHub", done: setup.outcome(for: .github)?.failed == false) {
            Text("In GitHub, add the public key twice: as an Authentication key (for push and pull) and as a Signing key (for Verified commits). Servers take the same line in ~/.ssh/authorized_keys.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let key {
                Text(key.publicKey)
                    .font(.caption.monospaced()).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            }
            HStack {
                Button(copied ? "Copied" : "Copy Public Key") {
                    if let key { Clipboard.copy(key.publicKey, secret: false); copied = true }
                }
                .disabled(key == nil)
                Button("Open GitHub SSH Keys") { openURL(URL(string: "https://github.com/settings/ssh/new")!) }
                Button("Test Connection") { setup.testGitHub() }
                    .disabled(!agent.isRunning || !setup.usesPass || setup.working == .github)
                    .help(setup.usesPass ? "Runs ssh -T git@github.com" : "Do step 3 first")
                if setup.working == .github { ProgressView().controlSize(.small) }
            }
            outcome(.github)
        }
    }

    private var signingStep: some View {
        SetupStep(number: 5, title: "Sign git commits", done: setup.git.enabled) {
            if let other = setup.git.otherSetup {
                Label("\(other) Pass takes over, and puts that back if you turn this off.", systemImage: "info.circle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if setup.git.enabled {
                let current = keys.first { SSHKeys.publicBlob($0.publicKey) == setup.git.publicKey.flatMap(SSHKeys.publicBlob) }
                Text("Every commit\(setup.git.signsTags ? " and tag" : "") is signed with \(current.map { "“\($0.title)”" } ?? "a key that isn't in Pass any more"), in every repository\(setup.git.email.map { ", as \($0)" } ?? "").")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let key, current?.id != key.id {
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
                Text("Sets git's global config to sign with the key above through Pass. A copy of ~/.gitconfig is kept as .gitconfig.before-vaultspec.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if setup.git.email == nil {
                    Label("Set your git email first: git config --global user.email you@example.com", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Toggle("Sign tags too", isOn: $signTags)
                HStack {
                    Button("Sign Commits with “\(key?.title ?? "this key")”") {
                        setup.setGitSigning(true, publicKey: key?.publicKey, signTags: signTags)
                    }
                    .disabled(key == nil || setup.working == .git)
                    if setup.working == .git { ProgressView().controlSize(.small) }
                }
            }
            outcome(.git)
            outcome(.test)
        }
    }

    private var loginStep: some View {
        SetupStep(number: 6, title: "Keep the agent available", done: loginItem.isEnabled) {
            Toggle("Open Pass at login, in the background", isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.set($0) }))
            Text("Otherwise ssh and git find no agent until you open Pass.").font(.caption).foregroundStyle(.secondary)
            if let error = loginItem.error { Text(error).foregroundStyle(.red).font(.callout) }
        }
    }

    @ViewBuilder
    private func outcome(_ job: DeveloperSetup.Job) -> some View {
        if let outcome = setup.outcome(for: job) {
            Label(outcome.text, systemImage: outcome.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(outcome.failed ? .red : .green)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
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
                    Text("\(number)").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number), \(title)\(done ? ", done" : "")")
    }
}
