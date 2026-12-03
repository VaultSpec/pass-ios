# Connecting the extension to the desktop app

The extension can be unlocked by VaultSpec Pass on the computer (today the Mac app; Windows and Linux apps would speak
the same protocol), and locks when the app locks. Nothing here goes over a network.

## Transport

- **Chrome, Edge, Brave, Vivaldi, Arc, Firefox**: native messaging, host name **`me.vaultspec.pass`**. The browser
  starts the host (on Mac: `VaultSpec Pass.app/Contents/MacOS/vsp`), which bridges to the app.
  - Chrome passes the caller as the first argument (`chrome-extension://<id>/`); Firefox passes the host manifest's
    path and the add-on ID (`pass@vaultspec.me`). The host recognises native-messaging mode from these.
  - Messages: 32-bit length (native byte order, little-endian on every supported Mac) then UTF-8 JSON, both ways.
  - The extension keeps one port open (`runtime.connectNative`) while it needs the app.
- **Safari**: `browser.runtime.sendNativeMessage(…)` to the Safari Web Extension's handler, one request per call, same
  JSON. Safari has no `watch`: it polls `status`.
- Allowed extensions in the host manifest:
  - Chrome-family: `chrome-extension://ehnikmlkfjjnhpdpcgdbpeljepoolkai/` (development builds, pinned by the `key` in
    `scripts/dev-key.pub.b64`) plus the store IDs once known.
  - Firefox: `pass@vaultspec.me`.

## Messages

Request `{ "id": <int>, "method": <string>, "params": { … } }`. Response `{ "id": <same>, "result": { … } }` or
`{ "id": <same>, "error": { "code": <string>, "message": <string> } }`. Events (native messaging only)
`{ "event": "state", "state": <State> }`.

`State` = `{ "signedIn": bool, "unlocked": bool, "email": string | null }` (the app's account and lock state).

All binary values are base64url without padding (as everywhere in VSP).

| Method | Params | Result | Errors |
|---|---|---|---|
| `hello` | `browser` (display name, e.g. "Chrome"), `publicKey` (the extension's X-Wing public key) | `app` ("VaultSpec Pass"), `version`, `paired` (this key is paired), `state` | |
| `pair` | `browser`, `publicKey` | `paired: true`, after the user approves in the app. The app shows the pairing code (below) and the browser name; the extension shows the same code. | `declined`, `disabled` |
| `unlock` | `publicKey`, `email` (the extension's account, lowercased), `nonce` (16 random bytes), `browser` | `email`, `ciphertext` (X-Wing, 1120 bytes), `sealed` (VSP envelope `{v, n, c}`) | `not_paired`, `not_signed_in`, `other_account`, `declined`, `locked` |
| `status` | | `paired`, `state` (also takes `publicKey`) | |
| `watch` | | `{}`; then a `state` event now and on every change, until the port closes | |
| `unpair` | `publicKey` | `{}` | |

Rules the app enforces:
- `unlock` needs a paired key, the same account signed in (else `other_account`), and approval each time: Touch ID
  or the Mac password, reason "Unlock VaultSpec Pass in <browser>". If the app is locked, it unlocks first (Touch ID),
  or answers `locked` if it can't.
- A connection that has used these methods can't use any other control method, and no other connection can use
  these.
- Turning off browser extensions in the app, or removing a pairing, makes every method answer `disabled` / `not_paired`.

## Unlock sealing

```
ss, ct   = X-Wing encapsulate(publicKey)                      # ML-KEM-768 + X25519 (CryptoKit XWingMLKEM768X25519)
key      = HKDF-SHA256(ss, info "vsp:v1:browser-unlock", 32)
aad      = "vsp:v1:browser-unlock:" + email + ":" + nonce     # email lowercased, nonce as sent (base64url)
sealed   = VSP seal(key, accountKey, aad)                      # AES-256-GCM, envelope {v: 1, n, c}
```

The extension decapsulates with its seed, opens `sealed`, and unlocks with the account key (the same key the
password would have opened). Only the paired extension can open it; the nonce makes each answer single-use.

## Pairing code

`SHA-256("vsp:v1:browser-pair:" || publicKey)`, first 30 bits, 5 bits per character (most significant first), alphabet
`ABCDEFGHJKLMNPQRSTUVWXYZ23456789`. Shown as `ABC-DEF`.

Test vector: [`browser-unlock-vector.json`](browser-unlock-vector.json).
