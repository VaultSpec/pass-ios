# VaultSpec Pass for iPhone, iPad and Mac

VaultSpec Pass is an end-to-end encrypted password manager for passwords, passkeys, two-factor codes, secure notes
and SSH keys. Everything is encrypted on your device before it's synced, so the server only ever stores ciphertext.

This repository has the Apple apps:

- **iPhone and iPad**: the app, plus AutoFill for passwords, passkeys and one-time codes.
- **Mac**: the app, AutoFill, a built-in SSH agent that asks before any key is used, git commit signing, and the
  `vsp` command-line tool.
- **Safari** on Mac, iPhone and iPad: the VaultSpec Pass browser extension, bundled in the apps.

The Android app is in [pass-android](https://github.com/VaultSpec/pass-android), and the web app and protocol
specification are in [pass-FE](https://github.com/VaultSpec/pass-FE).

## Building

You need Xcode 26 or later.

```bash
open VaultSpecPass.xcodeproj                       # run the VaultSpecPass (iOS) or VaultSpecPassMac scheme
xcodebuild test -project VaultSpecPass.xcodeproj -scheme PassCore -destination 'platform=macOS'
```

To build on your own Mac or device, set your own development team and bundle identifiers in Signing & Capabilities.

### Safari extension

The Safari extension is the VaultSpec Pass browser extension from
[pass-extension](https://github.com/VaultSpec/pass-extension), the same code as the Chrome and Firefox builds. Its
built files are kept in `SafariExtensionResources/`, so the apps build without it. To update them after changing the
extension:

```bash
scripts/sync-safari-extension.sh path/to/pass-extension
```

Then build the Mac or iOS app, and turn the extension on in Safari ▸ Settings ▸ Extensions (on iPhone and iPad:
Settings ▸ Apps ▸ Safari ▸ Extensions).

## Layout

| Path | What |
|---|---|
| `PassCore/` | Shared code: the protocol (`Crypto/VSP.swift`), API client, storage, sync, SSH agent, health checks |
| `VaultSpecPass/`, `AutoFill/` | The iPhone and iPad app and its AutoFill extension |
| `Mac/`, `MacAutoFill/`, `MacCLI/` | The Mac app, its AutoFill extension and the `vsp` tool |
| `SafariExtension/`, `SafariExtensionResources/` | The Safari Web Extension targets (Mac and iOS) and the extension they bundle |
| `spec/` | Protocol, API and test vectors, shared by every client |
| `DEVELOPER.md` | The developer features: SSH agent, `vsp`, secret scanning |

The tests check the protocol against every vector in `spec/`.

## Security

Please report vulnerabilities privately to support@vaultspec.in or through a
[GitHub security advisory](https://github.com/VaultSpec/pass-ios/security/advisories/new), not in a public issue.
How Pass keeps your data private: [vaultspec.me/privacy](https://vaultspec.me/privacy/).

## Licence

[GPL-3.0](LICENSE). The bundled Argon2 reference implementation is CC0, and brand icons come from
[Simple Icons](https://simpleicons.org) (CC0), and item and field icons are [Phosphor Icons](https://phosphoricons.com)
(MIT). Brand names and logos remain trademarks of their owners. Sources of each card and bank logo: [ICONS.md](ICONS.md).
