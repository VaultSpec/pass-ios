# VaultSpec Pass API, version 1

The exact request and response schemas are in `openapi.json`, generated from the backend with
`BE/scripts/gen-openapi.py`. This page explains the flows and rules. Crypto terms (authKey,
envelope, wrapped key, …) are defined in `protocol.md`.

**Base URL:** production TBD. Locally, `http://localhost:8000` (nginx in front of the API).

**Errors** are always `{"error": "<code>", "message": "<text for people>"}`. Apps branch on `error`
and may show `message`.

| HTTP | `error` codes |
|---|---|
| 400 | `invalid_signature` |
| 401 | `unauthorized` (sign in again), `invalid_credentials`, `invalid_code`, `code_expired` |
| 403 | `email_not_verified`, `forbidden`, `invalid_signature` |
| 404 | `not_found` (also for vaults you can't access) |
| 409 | `version_conflict` (header `X-Current-Version`), `exists`, `vault_keys_mismatch` |
| 422 | `invalid_request` |
| 429 | `rate_limited` (header `Retry-After`) |

**Auth header:** `Authorization: Bearer <access_token>`.
- Access tokens last 15 minutes.
- On a 401 `unauthorized`, call `/auth/refresh` once and retry. If that also fails, sign out locally.

## Sign up

1. Make keys on the device with `create_account` (`protocol.md` §2–5).
2. `POST /auth/register` with
   `{email, kdf, salt, auth_key, recovery_auth_key, public_keys, public_keys_signature, account_key_password, account_key_recovery, private_keys}`.
   - Always returns 202 `{"status": "verification_sent"}`, even if the email is taken.
3. The user types the 6-digit emailed code: `POST /auth/verify-email {email, code, device_name}`.
   This returns a **session**.
4. `POST /auth/resend-code {email}` sends another code (always 202).

Show the recovery kit (`recovery_key_to_text`) before step 2 and make the user confirm they saved it.

## Sign in

1. `POST /auth/prelogin {email}` → `{kdf, salt}`. Unknown emails get a stable fake salt, so continue
   normally.
2. On the device: masterKey → authKey.
3. `POST /auth/login {email, auth_key, device_name}` → **session**.
   - 401 `invalid_credentials`: wrong email or password; the two look identical.
   - 403 `email_not_verified`: a new code was sent; go to the code screen.
4. Unlock: encKey opens `account.account_key_password` → accountKey, which opens
   `account.private_keys`.

A **session** is `{access_token, refresh_token, expires_in, account: {user_id, email, kdf, salt, public_keys, account_key_password, private_keys, key_version}}`.

**Storage:**
- Keep the refresh token and accountKey in the Keychain / Keystore. They can sit behind biometrics
  for quick unlock.
- Never store the password, masterKey or encKey.

## Session management

| Call | Does |
|---|---|
| `POST /auth/refresh {refresh_token}` | New `{access_token, refresh_token}`. The old refresh token stops working; presenting it again revokes the session (theft detection). |
| `POST /auth/logout` | Ends this session; its access token stops working immediately. |
| `GET /auth/sessions` | Signed-in devices, with `current: true` for this one. |
| `DELETE /auth/sessions/{id}` | Signs a device out. |

## Password, recovery, deletion

- **Change password:** `POST /auth/password {current_auth_key, new: {kdf, salt, auth_key, account_key_password}}`.
  - `new.account_key_password` is the **same** accountKey sealed with the new encKey.
  - Other devices are signed out. Vault data is untouched.
- **Recover with the recovery key:**
  1. `POST /auth/recover/start {email, recovery_auth_key}` → `{account_key_recovery}` and an emailed
     code.
  2. Open it with the recovery key to get accountKey.
  3. `POST /auth/recover/finish {email, recovery_auth_key, code, new: {…}, device_name}` →
     **session**. Every other device is signed out.
- **Delete account:** `DELETE /auth/account {auth_key}`.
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
| `DELETE /vaults/{id}` | owner | Items are erased; the vault becomes a tombstone |
| `GET /vaults/{id}/members` | viewer | `[{user_id, email, role, added_by}]` |
| `POST /vaults/{id}/members {user_id, role, wrapped_key}` | admin | Wrap with *their* verified X-Wing key |
| `PATCH /vaults/{id}/members/{uid} {role}` | admin | The owner can't be changed |
| `DELETE /vaults/{id}/members/{uid}` | admin, or yourself to leave | Then rotate the vault key (re-wrap for the rest) |
| `PUT /vaults/{id}/items/{item_id} {data, expected_version}` | editor | `expected_version` 0 creates; otherwise it must equal the current version |
| `DELETE /vaults/{id}/items/{item_id}?expected_version=N` | editor | Leaves a tombstone |

**409 `version_conflict`:** another device changed the item.
1. Sync.
2. Decrypt the newer version.
3. Re-apply the user's edit (or ask the user).
4. Retry with the new version.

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
