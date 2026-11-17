# VaultSpec Pass API, version 1

The exact request and response schemas are in `openapi.json`, generated from the backend with
`BE/scripts/gen-openapi.py`. This page explains the flows and rules. Crypto terms (authKey,
envelope, wrapped key, …) are defined in `protocol.md`.

**Base URL:** production `https://pass-api.vaultspec.in`. Locally, `http://localhost:8000` (nginx in front of the API).

**Errors** are always `{"error": "<code>", "message": "<text for people>"}`. Apps branch on `error`
and may show `message`.

| HTTP | `error` codes |
|---|---|
| 400 | `invalid_signature` |
| 401 | `unauthorized` (sign in again; on `/auth/cloud`, the Cloud token was refused), `invalid_credentials`, `invalid_code`, `code_expired` |
| 403 | `email_not_verified`, `forbidden`, `invalid_signature` |
| 503 | `cloud_unavailable` (couldn't reach VaultSpec Cloud; try again), `attachments_unavailable` |
| 404 | `not_found` (also for vaults you can't access) |
| 409 | `version_conflict` (header `X-Current-Version`), `exists`, `vault_keys_mismatch`, `too_many`, `upload_missing` |
| 413 | `too_large` (file over 25 MB), `quota_exceeded` (the vault owner's 1 GB of files is used up) |
| 422 | `invalid_request`, `size_mismatch` |
| 429 | `rate_limited` (header `Retry-After`) |

**Auth header:** `Authorization: Bearer <access_token>`.
- Access tokens last 15 minutes.
- On a 401 `unauthorized`, call `/auth/refresh` once and retry. If that also fails, sign out locally.

## Accounts: VaultSpec Cloud

People use their VaultSpec account (the one the authenticator uses), at VaultSpec Cloud
(`https://api.vaultspec.in/v1`, `CLOUD_BASE_URL` in the apps):

| Cloud call | Does |
|---|---|
| `POST /auth/register {email, password}` | New account; emails a 6-digit code. Always 202. |
| `POST /auth/login {email, password}` | Checks the password; emails a 6-digit code. No tokens. |
| `POST /auth/login/verify {email, password, code}` | `{email, accessToken, refreshToken}`. Also confirms a new account. |
| `POST /auth/refresh {refreshToken}` | New Cloud pair (single use). |
| `POST /account/password {currentPassword, newPassword}` | Changes the account password; signs out other Cloud sessions; returns a new pair. |
| `POST /account/verify-password {password}` | 204 if it's the account password (no code sent). |

Cloud errors look the same (`{error, message}`): `invalid_credentials`, `invalid_code`, `code_expired`,
`too_many_codes`, `invalid_request`.

## Sign in

1. Cloud: `/auth/login`, then `/auth/login/verify` with the emailed code → Cloud tokens.
   Keep the Cloud refresh token in the Keychain / Keystore (needed to change the account password).
2. Pass: `POST /auth/cloud {cloud_token, device_name}` →
   - `{"status": "signed_in", "email", "session": {…}}`, or
   - `{"status": "setup_required", "email"}`: first use of Pass, see **Set up**.
3. Unlock with the password `session.account.unlock_mode` names:
   - `account`: the account password just typed (no second prompt).
   - `second_password`: ask for the second password.

   masterKey from that password with `account.kdf` and `account.salt` → encKey opens
   `account.account_key_password` → accountKey, which opens `account.private_keys`.
   If the account password doesn't open it (it was reset by email), say so and offer the
   recovery key.

A **session** is `{access_token, refresh_token, expires_in, account: {user_id, email, kdf, salt, public_keys, account_key_password, private_keys, key_version, unlock_mode}}`.

## Set up (first use of Pass)

1. Make keys on the device with `create_account(account password)` (`protocol.md` §2–5).
2. Show the recovery kit (`recovery_key_to_text`) and make the user confirm they saved it.
3. `POST /auth/setup` with
   `{cloud_token, device_name, kdf, salt, auth_key, recovery_auth_key, public_keys, public_keys_signature, account_key_password, account_key_recovery, private_keys}`
   → **session**. 409 `exists` if Pass is already set up for this account.

**Storage:**
- Keep the Pass refresh token, the Cloud refresh token and accountKey in the Keychain / Keystore.
  They can sit behind biometrics for quick unlock.
- Never store a password, masterKey or encKey.

## Session management

| Call | Does |
|---|---|
| `POST /auth/refresh {refresh_token}` | New `{access_token, refresh_token}`. The old refresh token stops working; presenting it again revokes the session (theft detection). |
| `POST /auth/logout` | Ends this session; its access token stops working immediately. |
| `GET /auth/sessions` | Signed-in devices, with `current: true` for this one. |
| `DELETE /auth/sessions/{id}` | Signs a device out. |

## Password, recovery, deletion

Every unlock password change goes through `POST /auth/password {current_auth_key, unlock_mode, new: {kdf, salt, auth_key, account_key_password}}`.
`new.account_key_password` is the **same** accountKey sealed with the new encKey. Other Pass devices are
signed out. Vault data is untouched.

- **Change account password** (Settings → Account password):
  1. Cloud `POST /account/password {currentPassword, newPassword}` (refresh the Cloud token first).
  2. If `unlock_mode` is `account`: Pass `/auth/password` with `unlock_mode: "account"`, sealed with
     the new account password. `current_auth_key` comes from the old one.
- **Add a second password** (Settings → Extra security): `/auth/password` with
  `unlock_mode: "second_password"`, sealed with the second password; `current_auth_key` from the
  account password.
- **Change the second password:** the same, with `current_auth_key` from the old second password.
- **Remove the second password:** first Cloud `/account/verify-password` with the account password
  (so the vault is never sealed with a mistyped one), then `unlock_mode: "account"`, sealed with the
  account password; `current_auth_key` from the second password.
- **Recover with the recovery key:**
  1. `POST /auth/recover/start {email, recovery_auth_key}` → `{account_key_recovery}` and an emailed
     code.
  2. Open it with the recovery key to get accountKey.
  3. `POST /auth/recover/finish {email, recovery_auth_key, code, new: {…}, device_name}` →
     **session**. Every other device is signed out.
- Recovery (below) is for the web app's "Recover account", later. The apps don't call it yet.
- **Delete account:** `DELETE /auth/account {auth_key}` (from the current unlock password). Deletes
  the Pass account only; the VaultSpec account stays.
  - Erases the account and the items of every vault it owns.
  - Other members see those vaults as deleted on their next sync.

## Keys and people

- `GET /auth/keys/{user_id}` → `{user_id, email, public_keys, public_keys_signature, key_version}`.
- `POST /users/lookup {email}` → the same, for verified accounts only. Limited to 30 an hour.
- **Always verify `public_keys_signature`** (both parts) before wrapping a vault key for someone, and
  offer the fingerprint for comparison.
- **Rotate keys:** `POST /auth/keys/rotate` with
  `{public_keys, public_keys_signature, rotation_signature, private_keys, vault_keys: {vault_id: wrapped_key}}`.
  - `rotation_signature` is made with the **current** keys over `rotation_message`.
  - `vault_keys` must cover every vault you belong to, or the server returns 409
    `vault_keys_mismatch`.

## Vaults, members, items

- Vault ids and item ids are UUID v4 strings made by the client; they are part of the encryption AAD.
- **Roles:** `viewer` reads · `editor` also writes items · `admin` also manages members and the name ·
  `owner` (the creator) also deletes the vault.

| Call | Needs | Notes |
|---|---|---|
| `POST /vaults {id, metadata, wrapped_key}` | signed in | `wrapped_key` is the vault key wrapped for yourself; you become owner |
| `PATCH /vaults/{id} {metadata}` | admin | |
| `DELETE /vaults/{id}` | owner | Items and files are erased; the vault becomes a tombstone |
| `GET /vaults/{id}/members` | viewer | `[{user_id, email, role, added_by}]` |
| `POST /vaults/{id}/members {user_id, role, wrapped_key}` | admin | Wrap with *their* verified X-Wing key |
| `PATCH /vaults/{id}/members/{uid} {role}` | admin | The owner can't be changed |
| `DELETE /vaults/{id}/members/{uid}` | admin, or yourself to leave | Then rotate the vault key (re-wrap for the rest) |
| `PUT /vaults/{id}/items/{item_id} {data, expected_version}` | editor | `expected_version` 0 creates; otherwise it must equal the current version |
| `DELETE /vaults/{id}/items/{item_id}?expected_version=N` | editor | Leaves a tombstone; the item's files are deleted |
| `POST /vaults/{id}/items/{item_id}/move {expected_version, to_vault_id, to_item_id, data}` | editor in both | See *Moving an item* |

**409 `version_conflict`:** another device changed the item.
1. Sync.
2. Decrypt the newer version.
3. Re-apply the user's edit (or ask the user).
4. Retry with the new version.

**Moving an item** to another vault happens in one call. Pick a new `to_item_id`, then re-seal the item with
the target vault's key and `aad_item(to_vault_id, to_item_id)`. The old item becomes a tombstone, so members of
the old vault drop it; the new item appears in the target vault at version 1. Its files move with it unchanged:
each has its own key, kept in the item. If the vaults have different owners, the files count against the new
owner's quota.

## Attachments

Files are encrypted on the device (protocol §6, *Attachments*) and go straight to the storage bucket through
short-lived presigned URLs. The server sees only each file's encrypted size. **Limits:** 25 MB per file before
encryption, 50 files per item, 1 GB per account across the vaults it owns (pending uploads count).

| Call | Needs | Does |
|---|---|---|
| `POST /vaults/{id}/items/{item_id}/attachments {id, size}` | editor | Reserves an upload. `id` is a new UUID v4; `size` is the **encrypted** length. Returns `{id, upload_url, upload_headers, expires_in}`. The item doesn't need to exist yet. |
| `PUT <upload_url>` | | Upload the encrypted bytes, sending exactly `upload_headers` (`Content-Type: application/octet-stream`). Not to the API: no `Authorization` header. |
| `POST /vaults/{id}/attachments/{attachment_id}/complete` | editor | Checks the upload. `409 upload_missing`: retry shortly. `422 size_mismatch`: the upload was deleted; start again. |
| `GET /vaults/{id}/attachments/{attachment_id}` | viewer | `{id, download_url, size, expires_in}`. `GET` the URL (no `Authorization`), then decrypt. |
| `DELETE /vaults/{id}/attachments/{attachment_id}` | editor | Deletes the file. |
| `GET /attachments/usage` | signed in | `{used, limit, max_file_size}` for the vaults you own (`used` is encrypted bytes). |

**Saving an item with new files:** upload and complete each file first, then save the item with the files in its
`attachments`. If saving fails or is cancelled, delete the files you uploaded. **Removing a file:** save the item
without it, then `DELETE` it. Uploads that are never completed are deleted after an hour.

## Sync

`GET /sync?since=<revision>` → `{revision, full, vaults: [...], items: [...]}`

- **First run:** `since=0` returns the full state (live vaults and their live items).
- **After that:** pass the last `revision` you stored. You get only what changed, including
  tombstones:
  - `vaults[].deleted: true`: drop the vault and its items (vault deleted, you were removed, or the
    owner deleted their account)
  - `items[].deleted: true` with `data: null`: drop the item
- A vault you were just added to arrives with all its items.
- `vaults[].wrapped_key` is the vault key for you. Unwrap it with your X-Wing key; the AAD uses your
  own user id.
- Store the new `revision` only after you have applied the whole response.
