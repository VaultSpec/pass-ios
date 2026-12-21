# VaultSpec Pass for Mac: developer features

## SSH agent
Settings ▸ Developer. For each key: whether ssh may use it, and how often it asks. Approvals belong to the app that
asked (a coding agent's are separate from its terminal's), and end when Pass locks. Prompts name a server only after it
proves it holds its host key. Forwarded connections ask every time.

"Use for a Host…" saves the public key in `~/.ssh/vaultspec` and copies the `~/.ssh/config` lines that offer only that key.

## vsp
`vsp help` lists the commands. Your approval in a terminal lasts 10 minutes. A coding agent running in that terminal, or a
process cut off from it, asks for every command instead. An editor's own agent can't be told apart from you typing in its
terminal, and an agent not on the list in `ControlShell.swift` counts as you.

`vsp scan` finds secrets written in plain text in a project. It sends nothing and never prints a whole value.

## Agents (MCP)
`run_with_secrets` stops a command, and what it started, after `timeout` seconds (300 by default, 3600 at most).
Masking its output prevents accidents; it isn't a boundary.

## Browser extensions
Settings ▸ Browser Extensions lets the VaultSpec Pass extension be unlocked by the app, and locks it when Pass locks
(protocol: `spec/browser-desktop.md`). Turning it on writes `me.vaultspec.pass.json` host manifests for the installed
Chrome-family browsers and Firefox, pointing at the bundled `vsp`, which then runs as the native-messaging host; turning
it off removes them. Safari's extension handler talks to a socket in the App Group container instead. Each browser is
paired once (the app and the extension show the same code), and each unlock asks for Touch ID or the Mac password.

## Password Health
Weak and reused passwords and expiring credentials are found on the Mac. The breach check runs only when you ask, and
sends the first 5 characters of each password's SHA-1 hash to Have I Been Pwned.

## Releasing the Mac app
`scripts/release-mac.sh --dry-run` builds an unsigned DMG. `scripts/release-mac.sh` signs, notarizes and packages one:
it needs a Developer ID Application certificate and `xcrun notarytool store-credentials vaultspec-notary`.
