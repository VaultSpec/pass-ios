# VaultSpec Pass protocol, version 1

This is the contract between the iOS app, the Android app and the backend. The executable
reference is `BE/shared/vaultspec_shared/protocol.py`; `test-vectors.json` is generated from it and
every platform's tests must pass every vector. If this document and the reference disagree, the
reference wins and this document is a bug.

The server is **zero-knowledge**: it stores ciphertext, public keys, and a keyed hash of a value
derived from the password. It never sees the password, the master key, the account key, private
keys, vault keys or item contents.

## 1. Encoding

- Binary values in JSON are **base64url without padding** (RFC 4648 §5).
- Every encrypted value is an envelope with a version: `{"v": 1, ...}`. Clients must reject any
  other version.
- Item and vault ids are lowercase UUID v4 strings chosen by the client.

## 2. Password → keys

```
password   = NFC(password) as UTF-8
masterKey  = Argon2id(password, salt, m, t, p, length 32, version 0x13)
authKey    = HKDF-SHA256(ikm = masterKey, salt = empty, info = "vsp:v1:auth", length 32)
encKey     = HKDF-SHA256(ikm = masterKey, salt = empty, info = "vsp:v1:enc",  length 32)
```

- `salt` is 16 random bytes made at sign-up. Default cost: **m = 65536 KiB, t = 3, p = 4**.
  `kdf` is stored per user as `{"alg": "argon2id", "m": 65536, "t": 3, "p": 4}` so it can be raised
  later.
- An empty HKDF salt means 32 zero bytes (RFC 5869).
- `authKey` is the only password-derived value the server ever receives. It stores
  `HMAC-SHA256(pepper, authKey)`, where `pepper` is a server secret.
- `masterKey` and `encKey` never leave the device.

## 3. Envelopes (AES-256-GCM)

```
seal(key, plaintext, aad) = {"v": 1, "n": nonce(12 random bytes), "c": ciphertext ‖ tag(16)}
```

`aad` is a UTF-8 string that names what the ciphertext is, so one ciphertext can't be substituted
for another:

| What | Key | AAD |
|---|---|---|
| accountKey (password slot) | encKey | `vsp:v1:account-key:password` |
| accountKey (recovery slot) | recoveryKey | `vsp:v1:account-key:recovery` |
| Private keys (JSON) | accountKey | `vsp:v1:private-keys` |
| Vault key for one member | HKDF(X-Wing secret, "vsp:v1:vault-key") | `vsp:v1:vault-key:<vault_id>:<user_id>` |
| Vault metadata (JSON) | vaultKey | `vsp:v1:vault:<vault_id>` |
| Item (JSON) | vaultKey | `vsp:v1:item:<vault_id>:<item_id>` |
| Attachment (file bytes, see §6) | fileKey | `vsp:v1:attachment:<attachment_id>` |

JSON plaintexts are UTF-8 JSON objects. Readers must not depend on key order or whitespace.

## 4. Account key and recovery

- `accountKey` is 32 random bytes made at sign-up. It is stored on the server twice:
  - sealed with `encKey`
  - sealed with `recoveryKey`
- `recoveryKey` is 32 random bytes shown once at sign-up as text: base32 (RFC 4648 alphabet) of the
  key followed by 4 zero bits, giving 52 characters in groups of 4 joined by `-`.
  Example: `AEAQ-CAIB-…-AEAQ`.
  - Parsing ignores case, spaces and dashes.
  - It rejects any other length, characters outside the alphabet, or non-zero padding bits.
- `recoveryAuthKey = HKDF-SHA256(recoveryKey, salt = empty, info = "vsp:v1:recovery-auth")` is sent
  at sign-up and stored as `HMAC-SHA256(pepper, recoveryAuthKey)`. Recovery requires it, so control
  of the email inbox alone can't overwrite someone's password slot.
- **Changing the password** re-seals only the password slot of `accountKey` with the new `encKey`.
  Vaults and items are untouched.
- **Recovering** the account opens the recovery slot, then sets a new password the same way.

## 5. User keys

Every user has three keypairs. Each private key is a **32-byte seed**:

| Key | Algorithm | Public key | Used for |
|---|---|---|---|
| `xwing` | X-Wing (ML-KEM-768 + X25519), draft-connolly-cfrg-xwing-kem-11 | 1216 B | Receiving vault keys |
| `ed25519` | Ed25519 | 32 B | Hybrid signatures |
| `mldsa65` | ML-DSA-65 (FIPS 204), empty context | 1952 B | Hybrid signatures |

- **Private keys** are stored on the server as
  `seal(accountKey, {"v":1,"xwing":…,"ed25519":…,"mldsa65":…}, "vsp:v1:private-keys")`.
- **Public keys** are `{"v":1,"xwing":…,"ed25519":…,"mldsa65":…}`.
- **encoded(public)** = xwing ‖ ed25519 ‖ mldsa65 (fixed lengths, 3200 bytes).
- **Fingerprint:** the first 16 bytes of SHA-256(encoded), as 32 hex characters in groups of 4.
  Users compare it out of band before sharing.

### X-Wing (must match `xwing-vectors.json`)

```
expand(seed):  e = SHAKE256(seed, 96)
               (pkM, skM) = ML-KEM-768.KeyGen(d = e[0:32], z = e[32:64])
               skX = e[64:96];  pkX = X25519(skX, 9)
public key  = pkM ‖ pkX
encapsulate = ekX random; ctX = X25519(ekX, 9); ssX = X25519(ekX, pkX)
              (ssM, ctM) = ML-KEM-768.Encaps(pkM)
              ct = ctM ‖ ctX (1120 B);  ss = Combiner(ssM, ssX, ctX, pkX)
decapsulate = ssM = ML-KEM-768.Decaps(skM, ctM);  ssX = X25519(skX, ctX)
Combiner    = SHA3-256(ssM ‖ ssX ‖ ctX ‖ pkX ‖ 0x5c2e2f2f5e5c)
```

### Hybrid signatures

`sign(message) = {"v":1, "ed25519": Ed25519(message), "mldsa65": ML-DSA-65(message, context "")}`.
A signature is valid only if **both** parts verify.

| Message | Signed by | Purpose |
|---|---|---|
| `"vsp:v1:public-keys:" ‖ encoded(public)` | The keys themselves | Proves the uploader holds them (sign-up) |
| `"vsp:v1:rotate:" ‖ user_id ‖ ":" ‖ encoded(new public)` | The **current** keys | Key rotation; a stolen session can't swap keys |
| `"vsp:v1:reset-unlock:" ‖ user_id ‖ ":" ‖ salt (16 bytes) ‖ authKey (32 bytes)` | The account's keys | Replacing a forgotten second password from a device where the vault is open (`POST /auth/second-password/reset`, which also needs the account password); a stolen session can't lock the owner out |

## 6. Vaults and items

- `vaultKey` is 32 random bytes per vault.
- **Wrapping it for a member:**
  ```
  (ss, kem) = X-Wing.encapsulate(member.xwing)
  sealed    = seal(HKDF-SHA256(ss, salt = empty, info = "vsp:v1:vault-key"), vaultKey,
                   "vsp:v1:vault-key:<vault_id>:<member_user_id>")
  wrapped   = {"v": 1, "kem": kem, "n": sealed.n, "c": sealed.c}
  ```
- **Vault metadata**: `seal(vaultKey, {"name": …, "icon": …}, "vsp:v1:vault:<vault_id>")`.
- **Item**: `seal(vaultKey, item JSON, "vsp:v1:item:<vault_id>:<item_id>")`.

Item JSON:

```json
{"type": "login", "title": "GitHub", "username": "alex", "password": "…",
 "urls": ["https://github.com"], "totp": "otpauth://…", "notes": "…", "favorite": false}
{"type": "note", "title": "Wi-Fi", "notes": "…", "favorite": false}
```

Every item has `type`, `title`, `notes`, `favorite` and, optionally, `fields` (custom fields). Built-in values are
top-level strings; blank ones are left out. Dates are `YYYY-MM-DD`.

| `type` | Built-in keys |
|---|---|
| `login` | `username`, `password`, `totp`, `urls` (array of strings) |
| `password` | `password` |
| `note` | none (the text is `notes`) |
| `api_credential` | `username`, `credential`, `key_type`, `hostname`, `expires` |
| `card` | `cardholder`, `number`, `expiry` (as typed, e.g. `08/29`), `cvv`, `pin`, `card_type` (network, see below), `bank_name` |
| `identity` | `full_name`, `email`, `phone`, `company`, `address`, `birthday` |
| `bank_account` | `bank_name`, `account_holder`, `account_number`, `routing_code`, `swift`, `pin` |
| `wifi` | `ssid`, `password`, `security` |
| `ssh_key` | `private_key`, `public_key`, `passphrase`, `key_type` (see below) |
| `database` | `db_type`, `hostname`, `port`, `database`, `username`, `password` |
| `server` | `url`, `username`, `password` |
| `software_license` | `license_key`, `version`, `licensed_to`, `registered_email`, `expires` |
| `crypto_wallet` | `network`, `address`, `recovery_phrase`, `password` |
| `email_account` | `email`, `password`, `imap_server`, `smtp_server` |
| `passport` | `full_name`, `passport_number`, `nationality`, `issued`, `expires` |
| `driver_license` | `full_name`, `license_number`, `license_class`, `authority`, `expires` |
| `aadhaar` | `full_name`, `aadhaar_number` (12 digits, as typed), `vid` (16-digit Virtual ID), `birthday`, `address` |
| `pan` | `full_name`, `pan_number` (10 characters, e.g. `ABCDE1234F`), `father_name`, `birthday` |
| `membership` | `organization`, `member_name`, `member_id`, `pin`, `expires` |
| `one_time_code` | `issuer`, `username`, `totp` (a code without a password, e.g. for an account signed in elsewhere) |
| `environment` | `project`, `stage`, `variables` (array, see *Environments*) |

**Cards** (`card`). `card_type` names the payment network: `Visa`, `Mastercard`, `RuPay`, `American Express`,
`Discover`, `Diners Club` or `JCB` (anything else is kept as typed). Blank means "detect it": apps read the network
from the number's leading digits (Visa 4; Mastercard 51–55 and 2221–2720; American Express 34, 37; JCB 3528–3589;
Diners Club 36, 38, 39, 300–305, 309; Discover 6011, 622126–622925, 644–649, 65; RuPay 60, 6521–6522, 81, 82, 508),
and never store or log the number for it. `bank_name` is the issuing bank as typed, the same key a `bank_account` uses.
Other password managers export the network as a custom field (e.g. `type: Visa` or `Brand: Visa`); apps show it as the
card type, and move it into `card_type` when the item is next edited.

**Website icons.** A login shows, in order: the Pass logo for VaultSpec's own domains; a bundled brand logo (Simple
Icons, CC0) matching its website or title; the site's own icon; its initial. The site's own icon is fetched only from
the host of the item's website (never from its title, and never from a third-party icon service), and never for bare
IP addresses or `.local`, `.internal`, `.lan` and `.home` names. Native apps try `https://<host>/apple-touch-icon.png`,
then up to three icons the home page's `<link rel="…icon…">` tags name (apple-touch-icon and larger sizes first, no SVG),
then `/favicon.ico`; browsers, which can't read another site's page, try the first and last. Requests carry no cookies
or referrer. Native apps cache the result on the device, including "no icon": found icons for 30 days, misses for 7.

**SSH keys** (`ssh_key`). Reference: `BE/shared/vaultspec_shared/ssh.py`; vectors: `ssh-vectors.json`.

- `private_key` is the key file's text, kept exactly as pasted or imported. Accepted formats: OpenSSH
  (`BEGIN OPENSSH PRIVATE KEY`, any key type, encrypted or not), PKCS#1 (`BEGIN RSA PRIVATE KEY`, optionally with an
  encrypted-PEM header) and PKCS#8 (`BEGIN PRIVATE KEY` for RSA or Ed25519, `BEGIN ENCRYPTED PRIVATE KEY`).
- `public_key` is one `authorized_keys` line: `<type> <base64 blob> [comment]`.
- `passphrase` is the key file's own passphrase, only for keys that have one.
- `key_type` is the SSH key type name (`ssh-ed25519`, `ssh-rsa`, `ecdsa-sha2-nistp256`, …), for display. Apps
  that don't set it read it from `public_key`.
- **Generated keys** are Ed25519 (default), ECDSA P-256 or RSA 4096, written unencrypted in OpenSSH format exactly as
  `ssh-keygen` would (the item is already encrypted): cipher and KDF `none`, two equal random 32-bit checkints,
  the comment, then padding bytes 1, 2, 3… to a multiple of 8, base64 wrapped at 70 characters. The comment
  defaults to the item title.
- **Reading a key:** the public key comes from the file when it can (an encrypted OpenSSH file still holds its
  public key; an encrypted PEM file doesn't). An unencrypted OpenSSH key is rejected if its checkints differ or its
  public and private parts disagree. Apps warn when `public_key` doesn't belong to `private_key`.
- **Fingerprint:** `SHA256:` + unpadded base64 of SHA-256 over the decoded public blob, as `ssh-keygen -l` prints.

**Environments** (`environment`). A project's configuration: many `KEY=value` pairs, for example
"acme-api / development". Vectors: `env-vectors.json`.

```json
{"type": "environment", "title": "acme-api / development", "project": "acme-api", "stage": "development",
 "variables": [
   {"key": "DATABASE_URL", "value": "postgres://app:…@localhost/acme", "secret": true},
   {"key": "PORT", "value": "3000", "secret": false}
 ], "notes": "", "favorite": false}
```

- `variables` keeps its order. A `key` matches `[A-Za-z_][A-Za-z0-9_.-]*` and appears once (compared exactly).
  `value` may be empty (`KEY=` means something to most programs), unlike other built-in values.
- `secret`: whether the value is hidden until revealed. Absent means `true`. Apps also mark it `true` for keys
  that look secret when imported (they contain `SECRET`, `TOKEN`, `PASSWORD`, `PASS`, `KEY`, `PRIVATE`,
  `CREDENTIAL`, `AUTH`, `DSN` or `_URL` with a password in it), and `false` otherwise.
- `project` and `stage` (`development`, `staging`, `production`, or anything else) are optional, for display and
  for finding the right item. Unknown properties on a variable are preserved, like unknown item fields.

**`.env` files.** Import reads this subset of the common format; anything else on a line makes that line
invalid, and import lists invalid lines by number instead of guessing.

- Lines are split on `\n` (a trailing `\r` is dropped). Blank lines and lines whose first non-space character is
  `#` are skipped. A line may start with `export `.
- `KEY=value`, with optional spaces around `KEY` and before the value. `KEY` follows the rule above.
- **Unquoted value:** the rest of the line, ending at a space or tab followed by `#` (a comment), with trailing
  spaces and tabs removed.
- **Double-quoted value:** up to the next unescaped `"`, and it may span lines. `\n`, `\r`, `\t`, `\"`, `\\`
  and `\$` are escapes; any other backslash is kept as typed. After the closing quote, only spaces and an optional
  `# comment` may follow.
- **Single-quoted value:** taken literally up to the next `'`, and it may span lines. Same rule after the quote.
- No expansion: `${OTHER}` is kept as typed. A key that appears again replaces the earlier value and keeps the
  earlier position.

Writing a `.env` file (export, `vsp env write`): one `KEY=value` line per variable, in order. A value made only of
`A–Z a–z 0–9 _ . / : @ % + , = -` (or empty) is written as is; any other value is written in double quotes with
`\` → `\\`, `"` → `\"`, newline → `\n`, carriage return → `\r` and `$` → `\$`. Writers may add `#` comment lines
at the top. Parsing a written file gives back the same variables.

**Secret references.** A reference names one value: `vs://<vault>/<item>/<field>`. A `.env.vsp` file is a `.env`
file whose values may be references; it's safe to commit, and `vsp run` resolves it.

- Split on `/` into exactly three non-empty parts, then percent-decode each (`%XX`, UTF-8). Writers encode `%`,
  `/`, `?` and `#` in names; readers accept everything else, spaces included, as typed.
  An incomplete or non-hex escape, or bytes that aren't valid UTF-8, make the reference invalid (`bad_encoding`).
- **Vault:** the vault whose ID equals the part, else whose name equals it ignoring case. **Item:** in that vault,
  the item whose ID equals the part, else whose `title` equals it ignoring case.
- **Field**, tried in this order, first stage with a match wins: an Environment variable whose `key` equals the
  part exactly, then ignoring case; a built-in key (`password`, `credential`, `private_key`, `notes`, …); a
  built-in field's label ignoring case (`API key` style labels shown in the apps); a custom field's `id`; a custom
  field's `label` ignoring case.
- More than one match at any step is an error that lists the candidates' IDs, never a guess. So is no match.
- The value is the stored text. For a `totp` field it's the setup key or link, not a code (`vsp totp` gives codes).

A type an app doesn't know is shown as a generic item (title, notes, custom fields) and its `type` is kept.

**Attachments.** Any item may carry files, listed in display order:

```json
"attachments": [
  {"id": "5e6f…", "name": "passport.pdf", "mime": "application/pdf", "size": 182344, "key": "<base64url, 32 bytes>"}
]
```

- `id`: random UUID v4, also the attachment's id on the server. `size`: bytes **before** encryption.
  `mime`: the file's media type, or `application/octet-stream`.
- `key` (`fileKey`): 32 random bytes per file. Because each file has its own key, held only in the sealed item,
  moving an item to another vault moves its files without re-encrypting them.
- The stored file is binary, not JSON:
  ```
  blob = 0x01 ‖ nonce(12 random bytes) ‖ AES-256-GCM(fileKey, file bytes, aad = "vsp:v1:attachment:<id>")
  ```
  It is exactly 29 bytes longer than the file. Readers reject any first byte other than `0x01`.
- Vectors: `attachments` in `test-vectors.json`. Upload and download: `api.md`, *Attachments*.
- At most 25 MB per file (before encryption) and 50 files per item.

**One-time codes (TOTP).** `totp` (on `login` and `one_time_code`, or a custom field of kind `totp`) is either an
`otpauth://totp/…` link or a bare base32 setup key (spaces and case ignored; defaults SHA-1, 6 digits, 30 s).
Apps read `secret`, `algorithm` (`SHA1`, `SHA256`, `SHA512`), `digits` (6–8), `period` and `issuer` from the link
and compute codes as RFC 6238. Scanning a QR code stores the link exactly as scanned. `otpauth://hotp` and
`otpauth-migration://` links are rejected with a clear message.

**Passkeys.** A `login` may carry passkeys. Reference: `BE/shared/vaultspec_shared/webauthn.py`; vectors:
`passkeys` in `test-vectors.json`.

```json
"passkeys": [
  {"id": "c1d2…", "credential_id": "<base64url>", "rp_id": "github.com", "rp_name": "GitHub",
   "user_handle": "<base64url>", "user_name": "alex", "user_display_name": "Alex Doe",
   "key": "<base64url PKCS#8 DER, P-256>", "created": "2026-11-24T10:00:00Z"}
]
```

- `id`: random UUID, stable. `credential_id`: 16 random bytes for passkeys made by VaultSpec; imported ones keep
  theirs. `rp_name`, `user_display_name`: optional, for display.
- Only ES256 (COSE alg −7, ECDSA P-256 with SHA-256). A request that doesn't allow −7 is declined.
- AAGUID `4ae848f4-c645-4695-beb7-91d35893e63e`. Attestation is always `none`. The counter is always 0. Flags are
  UP, UV, BE and BS (`0x1D`), plus AT (`0x40`) when registering.
  ```
  registration authData = SHA-256(rp_id) ‖ 0x5D ‖ 00000000 ‖ AAGUID ‖ len(credential_id) (2 bytes, big-endian)
                          ‖ credential_id ‖ COSE key {1: 2, 3: -7, -1: 1, -2: x, -3: y}
  attestationObject     = CBOR {"fmt": "none", "attStmt": {}, "authData": …}     (CTAP2 canonical order)
  assertion authData    = SHA-256(rp_id) ‖ 0x1D ‖ 00000000
  signature             = ECDSA-P256-SHA256(authData ‖ clientDataHash), DER-encoded
  ```
- **Saving:** a new passkey goes onto the login in the chosen vault whose `urls` match `rp_id` (the host equals
  `rp_id` or ends with `.` + `rp_id`) and whose `username` equals `user_name`; else onto a matching login without a
  username; else a new login is made with `title` = `rp_name` or `rp_id`, `urls` = `["https://<rp_id>"]` and
  `username` = `user_name`. A passkey with the same `rp_id` and `user_handle` is replaced, as WebAuthn requires.
- **Signing in:** offer every passkey whose `rp_id` equals the request's; if the request lists
  `allowCredentials`, only those.
- Exports keep passkeys (CSV leaves them out). Importers bring in passkeys where the source exports them
  (Bitwarden `fido2Credentials`).

Custom fields, in display order:

```json
"fields": [
  {"id": "9b1c…", "label": "Recovery codes", "kind": "concealed", "value": "…"},
  {"id": "41fe…", "label": "Renewal", "kind": "month_year", "value": "2027-03", "section": "Billing"}
]
```

- `id`: random UUID, stable across edits.
- `kind`: `text`, `concealed` (hidden until revealed), `totp` (setup key or `otpauth://` link), `url`, `email`,
  `phone`, `date` (`YYYY-MM-DD`), `month_year` (`YYYY-MM`) or `multiline`. Unknown kinds are shown as text.
- `section`: optional group name. Fields without one come first; each named section is shown as its own group, in
  order of first appearance.

Unknown fields must be preserved when an item is edited, so newer apps can add fields safely.

### Encrypted exports

An export can be protected with a password chosen when exporting, separate from the account, so the file opens on
any device or account. The plain export (the VaultSpec JSON, or the web's ZIP with files) is sealed inside a small
JSON file:

```json
{
  "format": "vaultspec-pass-encrypted-export",
  "version": 1,
  "kdf": {"alg": "argon2id", "m": 65536, "t": 3, "p": 4},
  "salt": "<16 random bytes>",
  "contents": "json",
  "data": {"v": 1, "n": "…", "c": "…"}
}
```

```
exportKey = HKDF-SHA256(ikm = Argon2id(NFC(password), salt, m, t, p), salt = empty, info = "vsp:v1:export", length 32)
data      = seal(exportKey, plain export, aad = "vsp:v1:export:" + contents)        (§3)
```

- `contents` is `json` (a `vaultspec-pass-export` document) or `zip` (an archive with `vaultspec-export.json` and
  the files). It is bound into the AAD, so it can't be swapped.
- Writers use the default KDF parameters, a fresh salt and a fresh nonce for every file. Readers refuse parameters
  outside `m` 1024–262144, `t` 1–10, `p` 1–8, so a crafted file can't stall the device.
- A failed `open` means the password is wrong (or the file was changed); the app says so and asks again.
- Export passwords are at least 10 characters. Vectors: `export-vectors.json`.

## 7. API

See `api.md` (flows and rules) and `openapi.json` (exact schemas, generated from the backend).

## 8. Sharing and organisations (draft)

**Status:** draft, 2026-12-14. No released app or server uses this section yet, and it can still change. The
reference is `BE/shared/vaultspec_shared/orgs.py`; vectors: `org-vectors.json`. Who it protects against, and what it
doesn't: `org-security.md`.

Signed messages and AADs join their fields with `:`. Ids are lowercase UUIDs, numbers are decimal without leading
zeros (1 to 999999999), and hashes are 64 lowercase hex characters. Anything else is refused before it is joined, so
two different sets of fields can never give the same text.

### 8.1 Wrapped keys

Vaults, teams and the organisation recovery key each have an **epoch**: the version of their key, starting at 1 and
going up by one. A person's is their `key_version`. Teams and the recovery key have one X-Wing key pair, whose
private key is a 32-byte seed.

| Key being wrapped (`what`) | Wrapped for (`kind`) | Why |
|---|---|---|
| `vault-key` | `user`, `team`, `recovery` | Opens a vault |
| `team-key` (the team's seed) | `user`, `recovery` | Opens everything shared with the team |
| `org-recovery-key` (the recovery seed) | `user` (owners only) | Opens every organisation vault |

```
(ss, kem) = X-Wing.encapsulate(recipient's X-Wing public key)
wrapped   = {"v": 1, "kem": kem, "n", "c"}, where n, c come from
            seal(HKDF-SHA256(ss, info = "vsp:v1:<what>"), key,
                 "vsp:v1:<what>:<key_id>:<epoch>:<kind>:<recipient_id>:<recipient_epoch>")
```

- For `recovery`, `recipient_id` is the organisation's id.
- Keys wrapped the §6 way (`vsp:v1:vault-key:<vault_id>:<user_id>`) stay valid for personal vaults at epoch 1.
- **Printed recovery kit:** a random 32-byte `kitKey`, shown as text like a personal recovery key (§4). The server
  stores `seal(kitKey, recovery seed, "vsp:v1:org-recovery-kit:<org_id>:<epoch>")`, so paper alone opens nothing.

### 8.2 Items, version 2

```
itemKey = 32 random bytes, new on every save
k       = seal(vaultKey, itemKey, "vsp:v2:item-key:<vault_id>:<item_id>:<epoch>")
body    = seal(itemKey, item JSON, "vsp:v2:item:<vault_id>:<item_id>")
item    = {"v": 2, "e": <vault key epoch>, "k": {"n", "c"}, "n": body.n, "c": body.c}
```

- **Changing a vault's key** re-wraps each `k` under the new key with `e` + 1, and seals the vault metadata again. Item
  contents and files aren't touched.
- A new key on every save means that someone who kept an old item key can't read later edits.
- Version 1 items (§6) are valid only at epoch 1. Changing the vault's key turns them into version 2.
- **Before writing** with a vault key at epoch 2 or later, an app checks its grant (§8.3) and refuses a lower epoch
  than it has already accepted. Otherwise the server could offer a key of its own, or an old one.
- Whoever changes the key checks every member's public key as when sharing, and stops if any item doesn't open.
- **Rollout:** apps released before this section skip items they can't read. Every app must be able to *read* version 2
  for at least one release before any app *writes* it.

### 8.3 Grants

Every wrapped vault key comes with a statement signed (§5, hybrid) by whoever gave the access:

```
vsp:v1:grant:<org_id or "personal">:<vault_id>:<epoch>:<kind>:<recipient_id>:<recipient_epoch>:<role>:<commitment>:<signer_id>
commitment = hex(HKDF-SHA256(vaultKey, info = "vsp:v1:key-commitment"))
```

`role` is `viewer`, `editor` or `admin`, or `recovery` when `kind` is `recovery`. From epoch 2 on, a personal
vault's owner has a grant too: `admin`, signed by themselves. A recipient accepts a vault key only
if the signature verifies, the signer is a current member (or, for a personal vault, someone whose key they've
accepted), and the commitment matches the key they unwrapped. Roles themselves are enforced by the server.

### 8.4 Organisation log

A signed, hash-chained list of who belongs to an organisation, which keys are theirs, and which teams exist. Apps take
people's and teams' public keys from the server but trust them only if their hash is in the log.

```
entry   = {"v": 1, "org", "seq", "prev", "signer", "type", "args": [text, …], "sig"}
message = vsp:v1:org-log:<org>:<seq>:<prev>:<signer>:<type>:<args joined by ":">
hash    = hex(SHA-256(message))          the next entry's "prev"; the first has 64 zeros
```

| `type` | `args` | Who may sign |
|---|---|---|
| `create` | key version, key hash | The founder, who becomes the first owner |
| `member` | user, role, key version, key hash | Adds someone, changes a role or accepts new keys: owners for anyone; admins for `billing`, `auditor` and `member`. Anyone may replace their own keys, signing with the old ones. |
| `remove` | user | The same, or the person leaving |
| `team` | team, epoch, key hash | A new team: owners and admins. Its next key: also its managers. |
| `team-member` | team, user, `member`, `manager` or `none` | Owners and admins. Managers, for plain members of their own team. Anyone, to leave. |
| `team-remove` | team | Owners and admins. The id can't be used again. |
| `recovery` | epoch, key hash | Owners |

- Organisation roles: `owner`, `admin`, `billing`, `auditor`, `member`. There is always at least one owner.
- A person's key hash is SHA-256 of encoded(public) (§5); a team's or the recovery key's is SHA-256 of its X-Wing key.
- Removing someone removes them from their teams. A team that loses anyone, and the recovery key when an owner leaves
  or steps down, is marked **stale** until it gets a new key.
- **Checks run in this order**, and the first failure decides the error: format (`unsupported` for a newer version, type
  or role; `invalid` for a bad field), `chain`, whether the signer is a member (`forbidden`), `signature`, then the
  rules above (`forbidden` or `invalid`, in the order the reference checks them).
- Apps **stop** at an entry they can't accept; they never skip one. `unsupported` means "update the app".
- **Remembering the log:** an invite carries the hash of entry 1. Apps then keep the `seq` and `hash` of the last entry
  they saw. A log that is shorter, or differs there, is refused (`rollback`).

## 9. Links to one item

A link opens a copy of one item for someone who may not have Pass. Vectors: `item-link-vectors.json`.

```
secret     = 32 random bytes
url        = https://pass.vaultspec.me/s/<link id>#<b64(secret)>
key        = HKDF(secret, "vsp:v1:item-link:key")
access     = HKDF(secret, "vsp:v1:item-link:access")        the server keeps SHA-256(access)
data       = seal(key, payload, aad "vsp:v1:item-link:<link id>")
owner      = seal(HKDF(accountKey, "vsp:v1:item-link:owner"), {"secret", "title", "type"},
                  aad "vsp:v1:item-link-owner:<link id>")
```

- Browsers don't send what comes after `#`, so the server can't open `data`. It hands `data` over only for `access`, so
  an id alone can't open a link, use one up or show that it exists.
- `owner` lets the sharer's other devices list a link and copy it again. If the account key was replaced it can't be
  opened; apps then show "Shared item", which can still be revoked.
- `payload` is a copy made when the link is made. Later edits aren't in it. It never holds `passkeys`, `attachments` or
  `favorite`. One-time code setup keys (`totp`, and custom fields of kind `totp`) are left out unless the person
  sharing includes them; a `one_time_code` item always keeps its own.
- "View once" ends when it's first opened, or after 30 days. Other links end at their time, at most 90 days away.
- Ending a link can't take back what someone already saw. Apps say so.

## 10. Password health

Worked out on the device from `password` on `login`, `password`, `email_account`, `wifi`, `database` and `server` items.
Vectors: `strength-vectors.json`.

**Strength.** `bits = length × log2(pool)`; below 45 is weak, below 60 fair, below 80 good, otherwise strong.
- `pool`: 26 for a lower-case letter, 26 for an upper-case one, 10 for a digit, 32 for anything else.
- `length` counts Unicode scalars of the lower-cased password, after each of these words becomes one character (in this
  order): password, passw0rd, p@ssword, p@ssw0rd, iloveyou, football, sunshine, princess, letmein, welcome, qwerty,
  asdfgh, zxcvbn, monkey, dragon, master, secret, admin, login. Then, from the left, a run of 3 or more that repeats or
  steps by one (`aaa`, `abc`, `321`) also counts as one.

**An item needs attention** if its password is weak, is used by another item, or was found in a breach. The score is
the share of items with a password that need none, as a whole percentage rounded down.

**Breaches** are checked only when asked, with Have I Been Pwned: the first 5 characters of each password's SHA-1 are
sent (`GET https://api.pwnedpasswords.com/range/<prefix>`, `Add-Padding: true`), and the answer is compared on the device.
