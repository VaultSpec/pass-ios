import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import PassCore
import SwiftUI

/// Pass's own approval prompt for the SSH agent: a floating panel near the top of the screen with the
/// Touch ID button inside it, instead of the system's Touch ID sheet. Without Touch ID (or with the lid
/// closed) "Allow…" falls back to the system prompt for the Mac's password.
@MainActor
enum ApprovalPanel {
    struct Request {
        /// The app that asked, and its icon if it's a regular app.
        let appName: String
        let appPID: pid_t
        let keyName: String
        /// "sign in to github.com as git", "sign a git commit or tag".
        let action: String
        let forwarded: Bool
        /// How long an approval lasts unless changed in the prompt: the key's setting.
        let lasts: SSHApproval
        /// For the system password prompt, when that's used instead.
        let reason: String
    }

    /// Unanswered prompts are denied after this, so a forgotten ssh doesn't hang forever.
    static let timeout: Duration = .seconds(60)

    /// How long the approval lasts, as chosen in the prompt, or nil if it was denied.
    static func ask(_ request: Request) async -> SSHApproval? {
        let context = LAContext()
        context.localizedCancelTitle = "Deny"
        let biometrics = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        let answer = Answer()
        let panel = Panel()
        // Until Pass locks reads as until the app quits: both end on lock, and the app usually quits first.
        let model = Model(context: context, biometrics: biometrics,
                          lasts: request.lasts == .untilLocked ? .untilAppQuits : request.lasts)

        return await withCheckedContinuation { continuation in
            answer.finish = { allowed in
                context.invalidate()
                panel.orderOut(nil)
                continuation.resume(returning: allowed ? model.lasts : nil)
            }
            model.deny = { answer.give(false) }
            model.allowWithPassword = {
                Task {
                    let ok = (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: request.reason)) ?? false
                    answer.give(ok)
                }
            }
            panel.contentView = NSHostingView(rootView: ApprovalView(request: request, model: model).font(.pass(.body)))
            panel.onEscape = { answer.give(false) }
            panel.present()

            // The embedded Touch ID view only takes over once it's in the panel on screen: asking before that
            // brings up the system's own Touch ID sheet instead.
            model.touchIDShown = {
                Task {
                    let ok = (try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                                localizedReason: request.reason)) ?? false
                    // A failed or cancelled Touch ID still leaves Deny and Use Password.
                    if ok { answer.give(true) } else { model.touchIDFailed = true }
                }
            }
            Task {
                try? await Task.sleep(for: timeout)
                answer.give(false)
            }
        }
    }

    /// Resumes once, whichever answer comes first.
    private final class Answer {
        var finish: ((Bool) -> Void)?
        func give(_ allowed: Bool) {
            guard let finish else { return }
            self.finish = nil
            finish(allowed)
        }
    }

    @Observable
    final class Model {
        let context: LAContext
        let biometrics: Bool
        var touchIDFailed = false
        var lasts: SSHApproval
        var deny: () -> Void = {}
        var allowWithPassword: () -> Void = {}
        /// Starts Touch ID; called once, when the Touch ID view is in the panel.
        var touchIDShown: (() -> Void)?
        init(context: LAContext, biometrics: Bool, lasts: SSHApproval) {
            self.context = context; self.biometrics = biometrics; self.lasts = lasts
        }
    }

    /// Floats over every app and Space without taking focus from the one you're in; Escape denies.
    private final class Panel: NSPanel {
        var onEscape: () -> Void = {}

        init() {
            super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                       styleMask: [.nonactivatingPanel, .borderless],
                       backing: .buffered, defer: false)
            isMovableByWindowBackground = true
            level = .floating
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            isReleasedWhenClosed = false
            backgroundColor = .clear
            isOpaque = false
            hasShadow = true
            title = "VaultSpec Pass SSH key request"
        }

        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onEscape() }

        func present() {
            if let view = contentView { setContentSize(view.fittingSize) }
            let screen = NSScreen.main ?? NSScreen.screens.first
            if let area = screen?.visibleFrame {
                setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.maxY - frame.height - 48))
            }
            orderFrontRegardless()
            makeKey()
        }
    }
}

private struct ApprovalView: View {
    let request: ApprovalPanel.Request
    let model: ApprovalPanel.Model
    @Environment(\.colorScheme) private var scheme

    /// When the next request from this app asks again.
    private func askAgain(_ lasts: SSHApproval) -> String {
        switch lasts {
        case .everyTime: "Every time"
        case .minutes(let n): "After \(ApprovalPicker.duration(n))"
        case .untilAppQuits, .untilLocked: "When \(request.appName) quits"
        }
    }

    private var appIcon: NSImage? {
        guard let app = NSRunningApplication(processIdentifier: request.appPID), app.activationPolicy == .regular else { return nil }
        return app.icon
    }

    var body: some View {
        let p = PassColors.current(scheme)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                LogoBadge(size: 22)
                Text("VaultSpec Pass").font(.pass(.callout, weight: .semibold))
                Spacer()
                Text("SSH key request").font(.pass(.callout)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 18)

            // Who is asking.
            Group {
                if let appIcon {
                    Image(nsImage: appIcon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(p.text)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(p.raised, in: .rect(cornerRadius: 13, style: .continuous))
                }
            }
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)

            Text("\(request.appName) wants to access an SSH key")
                .font(.passTitle(.title3))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.top, 12)

            // Which key, and what for.
            HStack(spacing: 12) {
                Image(systemName: "key.horizontal.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(LogoGradient.fill, in: .rect(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.keyName).font(.pass(.body, weight: .medium)).lineLimit(1)
                    Text("to \(request.action)").font(.pass(.callout)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(p.raised.opacity(p.dark ? 0.6 : 1), in: .rect(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 18)
            .padding(.top, 16)

            if request.forwarded {
                Label("This connection was forwarded. The request may come from another computer.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.pass(.callout))
                    .foregroundStyle(Warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Warning.opacity(0.12), in: .rect(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
            }

            if !request.forwarded {
                @Bindable var model = model
                HStack {
                    Text("Ask again").foregroundStyle(.secondary)
                    Spacer()
                    Picker("Ask again", selection: $model.lasts) {
                        ForEach(ApprovalPicker.choices, id: \.self) { Text(askAgain($0)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
            }

            Divider().padding(.top, 14)

            HStack(spacing: 12) {
                Button("Deny", action: model.deny)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if model.biometrics && !model.touchIDFailed {
                    Text("Touch ID to allow").foregroundStyle(.secondary)
                    TouchIDButton(context: model.context) {
                        let start = model.touchIDShown
                        model.touchIDShown = nil
                        start?()
                    }
                        .frame(width: 30, height: 30)
                } else {
                    if model.touchIDFailed { Text("Touch ID didn't match").font(.pass(.callout)).foregroundStyle(.secondary) }
                    Button("Allow…", action: model.allowWithPassword)
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

        }
        .frame(width: 400)
        .background(p.surface, in: .rect(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(p.dark ? 0.14 : 0.6), .white.opacity(0.02)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
        }
        .clipShape(.rect(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(request.appName) wants to access the SSH key \(request.keyName) to \(request.action)")
    }
}

/// The Touch ID control inside the panel, tied to the context being evaluated. `shown` runs once it's in a window.
private struct TouchIDButton: NSViewRepresentable {
    let context: LAContext
    let shown: () -> Void

    final class Host: NSView {
        var shown: (() -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let shown else { return }
            self.shown = nil
            // After this layout pass, so the view is on screen when Touch ID starts.
            DispatchQueue.main.async(execute: shown)
        }
    }

    func makeNSView(context _: Context) -> Host {
        let host = Host(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        let view = LAAuthenticationView(context: context, controlSize: .small)
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        host.addSubview(view)
        host.shown = shown
        return host
    }
    func updateNSView(_: Host, context _: Context) {}
    func sizeThatFits(_: ProposedViewSize, nsView _: Host, context _: Context) -> CGSize? {
        CGSize(width: 30, height: 30)
    }
}
