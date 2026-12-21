# VaultSpec Pass API, version 1

The exact request and response schemas are in `openapi.json`, generated from the backend with
`BE/scripts/gen-openapi.py`. This page explains the flows and rules. Crypto terms (authKey,
envelope, wrapped key, …) are defined in `protocol.md`.

**Base URL:** production `https://pass-api.vaultspec.in`. Locally, `http://localhost:8000` (nginx in front of the API).

**Errors** are always `{"error": "<code>", "message": "<text for people>"}`. Apps branch on `error`
and may show `message`.

| HTTP | `error` codes |
|---|---|
| 400 | `invalid_signature`; on the payment page `missing_fields`, `bad_signature` |
| 401 | `unauthorized` (sign in again; on `/auth/cloud`, the Cloud token was refused), `invalid_credentials`, `invalid_code`, `code_required`, `code_expired` |
| 402 | `no_seats` (the organisation's plan has no free seat) |
| 403 | `email_not_verified`, `forbidden`, `invalid_signature`; for organisations also `not_available`, `not_in_org`, `last_owner`, `log_forbidden` |
| 502 | `payments_failed` (Razorpay refused the request) |
| 503 | `cloud_unavailable` (couldn't reach VaultSpec Cloud; try again), `attachments_unavailable`, `payments_unavailable` (couldn't reach Razorpay) |
| 404 | `not_found` (also for vaults you can't access), `link_ended` |
| 409 | `version_conflict` (header `X-Current-Version`), `key_changed` (header `X-Key-Epoch`), `exists`, `vault_keys_mismatch`, `too_many`, `upload_missing`; for organisations also `last_owner` (deleting your account), `last_admin`, `log_chain`, `log_rollback`, `keys_changed`, `recovery_changed`, `org_log_mismatch`, `not_confirmed`, `invalid_state`; for billing `details_needed`, `too_few_seats`, `no_plan` |
| 413 | `too_large` (file over 25 MB), `quota_exceeded` (the vault owner's 1 GB of files is used up) |
| 422 | `invalid_request`, `size_mismatch`; for organisations also `log_invalid`, `log_signature`, `log_unsupported`, `recovery_required` |
| 423 | `frozen` (the organisation has no owner), `read_only` (its plan isn't paid for) |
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
- **Start again**, when both the password and the recovery key are lost. The web app does it; others link to it.
  1. `POST /auth/start-again {cloud_token}` → `{personal_vaults, shared_with_me, orgs, last_owner_of}` and an emailed
     code (none if `last_owner_of` isn't empty). **Show what will be lost before going on.** Nothing has happened yet.
  2. Check the account password with Cloud, make new keys (§2–5) and show the new recovery kit.
  3. `POST /auth/start-again/finish` with the fields of `/auth/setup` and `code` → **session**. 409 `last_owner`.
  - Personal vaults they own are erased, also for people they're shared with. Every device is signed out. `key_version`
    goes up by one and `unlock_mode` is `account`.
  - In each organisation they're `waiting` (or stay `suspended`) until someone confirms the new keys: see *Recovery*.
- **Delete account:** `DELETE /auth/account {auth_key}` (from the current unlock password). Deletes
  the Pass account only; the VaultSpec account stays.
  - Erases the account and the items of every vault it owns.
  - Other members see those vaults as deleted on their next sync.
  - Organisation vaults stay with the organisation. The last owner of an organisation with other people in it gets
    409 `last_owner` and must hand over first. An organisation with nobody else in it is deleted too.
  - Deletion by emailed link can't ask for a hand-over, so it freezes the organisation instead.

## Keys and people

- `GET /auth/keys/{user_id}` → `{user_id, email, public_keys, public_keys_signature, key_version}`.
- `POST /users/lookup {email}` → the same, for verified accounts only. Limited to 30 an hour.
- **Always verify `public_keys_signature`** (both parts) before wrapping a vault key for someone, and
  offer the fingerprint for comparison.
- **Rotate keys:** `POST /auth/keys/rotate` with
  `{public_keys, public_keys_signature, rotation_signature, private_keys, vault_keys: {vault_id: wrapped_key},
  vault_epochs, team_keys, recovery_keys, org_log}`.
  - `rotation_signature` is made with the **current** keys over `rotation_message`.
  - `vault_keys` must cover every vault you belong to, or the server returns 409
    `vault_keys_mismatch`. `vault_epochs: {vault_id: epoch}` says which key you wrapped, for vaults above epoch 1.
  - `team_keys: {team_id: {epoch: wrapped}}` must cover every version of every team key you hold, and
    `recovery_keys: {org_id: wrapped}` the recovery key of every organisation you own.
  - `org_log: {org_id: entry}` must hold a signed `member` entry for every organisation whose log names you, with your
    current role, `key_version` + 1 and your new key hash, signed with your **old** keys. Otherwise 409
    `org_log_mismatch`.

## Vaults, members, items

- Vault ids and item ids are UUID v4 strings made by the client; they are part of the encryption AAD.
- **Roles:** `viewer` reads · `editor` also writes items · `admin` also manages members and the name ·
  `owner` (the creator) also deletes the vault.

| Call | Needs | Notes |
|---|---|---|
| `POST /vaults {id, metadata, wrapped_key}` | signed in | `wrapped_key` is the vault key wrapped for yourself; you become owner. With `org_id`, `kind`, `grant_signature` and `recovery_key` it's an organisation vault: see *Organisations* |
| `PATCH /vaults/{id} {metadata}` | admin | |
| `DELETE /vaults/{id}` | owner | Items and files are erased; the vault becomes a tombstone |
| `GET /vaults/{id}/members` | viewer | `{members: [{user_id, email, role, added_by, grant_signature}], invites: […]}`. Only admins see `invites`. |
| `POST /vaults/{id}/members {user_id, role, wrapped_key, grant_signature}` | admin | Wrap with *their* verified X-Wing key. The member is emailed. |
| `PATCH /vaults/{id}/members/{uid} {role, grant_signature}` | admin | The owner can't be changed. 409 `last_admin`: an organisation's vault keeps at least one active admin |
| `DELETE /vaults/{id}/members/{uid}` | admin, or yourself to leave | They lose the vault on their next sync. 409 `last_admin` as above |
| `POST /vaults/{id}/invites {email, role}` | admin | For someone without Pass; see *Sharing* |
| `DELETE /vaults/{id}/invites/{invite_id}` | admin | Cancels an invitation |
| `PUT /vaults/{id}/items/{item_id} {data, expected_version, key_epoch}` | editor | `expected_version` 0 creates; otherwise it must equal the current version |
| `DELETE /vaults/{id}/items/{item_id}?expected_version=N` | editor | Leaves a tombstone; the item's files are deleted |
| `POST /vaults/{id}/items/{item_id}/move {expected_version, to_vault_id, to_item_id, data, to_key_epoch}` | editor in both | See *Moving an item* |

## Sharing

**Sharing with someone who has Pass**
1. `POST /users/lookup {email}`, then verify `public_keys_signature` and offer the fingerprint for comparison.
2. Remember their key hash (`protocol.md` §8.4) the first time. If it changes later, warn clearly before sharing again.
3. Wrap the vault key for them (§6), sign the grant (§8.3: `org_id` null, `kind` `user`, `recipient_epoch` their
   `key_version`) and `POST /vaults/{id}/members`.

**Sharing with someone without Pass:** lookup returns 404, so `POST /vaults/{id}/invites`. They're emailed. Once they
set up Pass, `/sync` shows `invites_ready` above 0 on that vault for its admins, and `GET /vaults/{id}/members` lists
the invitation with their `user_id`. The admin's app then does steps 1 to 3, which closes the invitation. Invitations
last 14 days. Inviting someone who already has Pass returns 409 `exists`.

**Checking a vault you were given.** `/sync` gives each vault's `added_by`, `grant_signature` and `key_epoch`. Verify
the signature with `added_by`'s keys and the key you unwrapped. A missing signature (older apps, or a role change
without one) shows as "not verified", never as an error. Ask before trusting a vault whose signature fails.

**Removing someone** stops the server sending them anything; their apps drop the vault on the next sync. They may have
copied what they could see, so remind the admin to change those passwords. The vault then gets a new key.

**Vault key epochs.** Each vault has a `key_epoch`, 1 until its key is first changed. Writes send the epoch they used
(`key_epoch`, or `to_key_epoch` when moving). Version 1 items are accepted only at epoch 1, and version 2 items
(§8.2) only when their `e` matches. Otherwise the answer is 409 `key_changed`: sync, then seal the item again.
Leaving the field out means epoch 1. Sharing, role changes and `PATCH /vaults/{id}` send `key_epoch` too. Apps write
version 2 items in organisation vaults, and in personal ones once `/sync` says `personal_key_changes` or the key has
changed.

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

## Links to one item

The sharer's calls need a session. The last three don't: whoever has the link makes them, from `/s/<id>` in the web app.

| Call | Does |
|---|---|
| `GET /shared` | `{links, vaults}`: your links, with those that ended in the last 30 days, and the vaults you can open that others can too (`people`, `invites`) |
| `POST /item-links {id, vault_id, item_id, access_hash, data, owner, once, expires_at, emails}` | Makes a link. Needs editor access to the item, and in a work vault the right to move items out (403 `policy`). At most 200 active (409 `too_many`). |
| `PATCH /item-links/{id} {expires_at, once}` | A new end, at most 90 days away. 409 `link_ended` once it has ended, `already_viewed` for view once after it was opened. |
| `DELETE /item-links/{id}` | Revokes it, or clears an ended one from the list |
| `POST /item-links/{id}/look {access}` | `{sharer, needs_email, once, expires_at}`. Doesn't count as opening. |
| `POST /item-links/{id}/code {access, email}` | Emails a code if the link names that address. Always 204, so the list can't be guessed. |
| `POST /item-links/{id}/open {access, email?, code?}` | `{data, once, expires_at}`, and counts it. 401 `code_required` or `invalid_code` for links with named people. |

- The last three answer 404 `link_ended` for a wrong id, a wrong `access` and an ended link alike.
- The page asks before it calls `open`, so link previews can't use up a link that opens once.
- A link stops opening when its sharer can no longer edit the vault, leaves the organisation, or its policy starts keeping
  items in. In work vaults, making, opening and revoking a link are in the activity log (`item.link_created`,
  `item.link_opened`, `item.link_revoked`).

## Changing a vault's key

When someone loses a vault (they were removed, left, or their team lost it), `/sync` shows `needs_new_key` to
the people who can change its key: an organisation vault's admins, or a personal vault's owner. Personal vaults change
keys only while the server's `PERSONAL_KEY_CHANGES` setting is on: turn it on once everyone's apps read version 2 items.

`POST /vaults/{id}/rotate-key {from_epoch, metadata, members, teams, recovery_key, items}` → `{key_epoch, revision}`
- `members: {user_id: {wrapped_key, key_version, grant_signature}}`: every member, wrapped with §8.1 at the new epoch.
  A personal vault's owner signs `admin` for themselves.
- `teams: {team_id: {wrapped_key, team_epoch, grant_signature}}`: every team that has the vault.
- `recovery_key: {wrapped, epoch, grant_signature}`: organisation vaults.
- `items: {item_id: {version, k}}` for version 2 items (only the item key is wrapped again), or `{version, data}` for
  version 1 items, sealed again as version 2. Every live item, at its current version.

It's all or nothing, so an app that closes halfway changes nothing and starts again after its next sync. On 409, sync
and start again: `key_changed` (someone else was first), `vault_changed` (an item, member or team isn't the one you
had), `recovery_changed`, or `team_key_first` (a team that has the vault needs its own new key before this).

**Before sealing anything with a key above epoch 1**, or with any organisation vault's key, check its grant (§8.3) and
refuse an epoch below one you already accepted. Otherwise the server could hand out a key it knows.

The old items, still sealed with the old key, are kept for 30 days in case something went wrong, then erased.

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

## Organisations

An organisation has people with one role each, its own vaults, a recovery key its owners hold, and a signed log
(`protocol.md` §8.4) that says who belongs and with which keys. The server replays every entry before storing it, but
**apps must check the log themselves** and stop at anything that doesn't verify.

Creating organisations is off until Business launches: 403 `not_available`.

**Roles:** `owner` manages everyone · `admin` manages `billing`, `auditor` and `member`, and makes shared vaults ·
`auditor` reads people, invitations and events · `billing` and `member` see the active people.

**Status:** `waiting` (accepted, not confirmed: not in the log) · `active` · `suspended` · `removed`.

| Call | Needs | Notes |
|---|---|---|
| `POST /orgs {id, name, logo, log, recovery_public, recovery_wrapped, recovery_kit}` | signed in | `log` is entry 1 (`create`) and entry 2 (`recovery`) |
| `GET /orgs/{id}` | anyone in it | The same object as in `/sync` |
| `PATCH /orgs/{id} {name, logo, remove_logo, domains}` | admin | `domains`: work sites, for suggesting a work vault |
| `GET /orgs/{id}/log?after=N` | anyone in it | `{entries, keys}`: entries after N, and every public key the log has named, by key hash |
| `GET /orgs/{id}/people` | active | Owners, admins and auditors also see waiting and suspended people |
| `GET /orgs/{id}/dashboard` | auditor | Counts |
| `GET /orgs/{id}/events`, `POST /orgs/{id}/events` | auditor to read | See Activity |
| `/orgs/{id}/billing…` | owner, billing | See Billing |
| `GET /orgs/{id}/invites` | auditor | Open invitations |
| `POST /orgs/{id}/invites {invites: [{email, role}]}` | admin | Up to 100. `{invited, skipped: [{email, reason}]}`. Inviting again renews the invitation |
| `POST /orgs/{id}/invites/{iid}/resend` | admin | Emails it again, for another 14 days |
| `DELETE /orgs/{id}/invites/{iid}` | admin | |
| `GET /org-invites` | signed in | Invitations to your email address |
| `POST /org-invites/{iid}/accept`, `…/decline` | the invited person | Accepting makes you `waiting` |
| `POST /orgs/{id}/members/{uid}/confirm {entry, recovery_wrapped}` | admin | A `member` entry with their current keys |
| `POST /orgs/{id}/members/{uid}/role {entry, recovery_wrapped}` | admin | A `member` entry with the same keys and the new role |
| `POST /orgs/{id}/members/{uid}/remove {entry}` | admin, or yourself to leave | A `remove` entry; null for someone still waiting. Also clears a deleted account from the log |
| `POST /orgs/{id}/members/{uid}/suspend`, `…/unsuspend` | admin | Not in the log: only the server enforces it |
| `POST /orgs/{id}/members/{uid}/sign-out` | admin | Ends all their Pass sessions |

"admin" means an owner or admin, and always only over roles they manage.

**Creating one.** Make the recovery key (an X-Wing seed) and a 32-byte kit key. Show the kit key as text and have the
owner save it **before** sending anything: it can't be shown again. `recovery_wrapped` is the seed wrapped for the owner
(§8.1, `org-recovery-key`); `recovery_kit` is the seed sealed with the kit key. Suggest adding a second owner.

**Joining.**
1. The invitation email links to `/join?invite=<id>&log=<hash>`. `log` is the hash of log entry 1. `GET /org-invites`
   gives the same hash as `log_hash`; refuse if the two differ. Keep it, and check that the log starts with it.
2. Accept. Show the person their own fingerprint, for whoever confirms them.
3. An owner or admin fetches their keys, shows the fingerprint and signs a `member` entry. On 409 `log_chain` someone
   else changed the log first: fetch it, check it and sign again.
4. On the next `/sync` the person is `active`. If they have no `private` vault in the organisation, their app makes
   one. 409 `exists` means another of their devices just did.

**Owners.** `recovery_wrapped` is required when someone becomes an owner: the seed, wrapped for them.

**Checking the log.** Keep the last state you checked, sealed with the account key. `/sync` gives `log_seq` and
`log_head`: if `log_seq` is higher, fetch `?after=` and apply the entries; if it's lower, or equal with another head,
stop and warn. Check that the log names your own current keys.

**Organisation vaults.**
- The vault key is wrapped with §8.1, never §6, and also for the recovery key: `recovery_key: {wrapped, epoch,
  grant_signature}`. First check `recovery_public` against the log. The creator's role is `admin`; there is no `owner`.
- `kind` is `shared` (made by owners and admins) or `private` (one for each person). Private vaults can't be shared,
  left or deleted.
- Share only with active people whose key hash is the one in the log. Grants name the `org_id` (§8.3). Invitations to a
  single vault are refused.
- Show them apart from personal vaults, and say who can open them: the organisation's owners can, with the recovery key.

## Activity

`GET /orgs/{id}/events?before=&limit=&person=&vault=&since=&until=` is an organisation's log, newest first, for owners,
admins and auditors. `person` matches who did it and who it was done to; `since` and `until` need a time zone; for the
next page, `before` is the last `id`. Entries are kept for 365 days (`ACTIVITY_DAYS`).

There are two kinds of entry:

- **Recorded by the server**, which did it: sign-ins, people, roles, teams, sharing, keys, policies, recovery, billing,
  items deleted or moved out, files downloaded.
- **Reported by the apps** (`detail.reported`). Vaults sync whole, so the server can't know when an item is opened.

| Report | When |
|---|---|
| `item.viewed` | Someone showed a concealed value |
| `item.copied` | Someone copied a concealed value or a one-time code, or saved a private key |
| `item.filled` | It was filled into a site or app, used as a passkey or SSH key, or handed to a program or agent |
| `vault.exported` | The vault was in an export. The only one without an `item_id` |

Apps send `POST /orgs/{id}/events {events: [{type, vault_id, item_id}]}`, up to 200 at once. Rules for apps:

- **Never report a personal vault.** The server also ignores vaults that aren't the organisation's.
- The same type for the same item within five minutes counts once.
- Never hold up what the person is doing. Keep what couldn't be sent and add it to the next report; drop it on a 4xx
  other than 429. What's still waiting when the app closes is lost.

A changed app, or one that stays offline, can leave reports out. Say so wherever the log is shown. Entries hold ids, not
names: show the names the reader can open. Tell people what is recorded before they join.

## Billing

A plan is a number of seats at one price per person per month, tax included. Everyone `active` or `waiting` needs a
seat; suspended people don't. Servers without Razorpay keys answer `enabled: false`, and nothing becomes read-only.

| Call | Needs | Notes |
|---|---|---|
| `GET /orgs/{id}/billing` | owner, billing, admin | Admins only look: `can_change` is false and there's no `pay_url` |
| `PUT /orgs/{id}/billing/details {name, address, country, state, tax_id}` | owner, billing | For the next invoices. In India, `state` is the GST state code, or comes from the GSTIN |
| `POST /orgs/{id}/billing/subscribe {seats}` | owner, billing | Answers with a `pay_url` to approve it. 409 `details_needed`, `exists`, `too_few_seats` |
| `PUT /orgs/{id}/billing/seats {seats}` | owner, billing | More seats work at once, fewer from the next payment (`next_seats`). A plan paid by UPI or bank mandate can't be changed, so a new one needs approval: again a `pay_url` |
| `POST /orgs/{id}/billing/cancel` | owner, billing | Nothing more is charged. What's paid for still counts |
| `POST /orgs/{id}/billing/refresh` | owner, billing | Asks Razorpay now. Call it when someone comes back from paying |

`state`: `trial` · `paying` · `failed` (Razorpay couldn't charge, and tries again) · `ending` (cancelled, still paid
for) · `ended`. Amounts are in paise or cents.

**Read-only.** An organisation is paid for until its trial (14 days) or the last month paid ends, whichever is later. If
no live subscription carries it on, its vaults become read-only 14 days after that, at `read_only_at` in `/sync`. From
then on the server answers 423 `read_only` to changing items, files and vaults, sharing, roles in vaults, teams,
inviting and confirming. These still work: opening, copying, filling, exporting, downloading files, changing keys,
recovery, organisation roles, and taking people or their access away. Nothing is deleted. Apps turn editing off from
`read_only_at` and say why. Personal vaults aren't affected.

**Seats.** With a plan, inviting more people than there are free seats skips them (`no free seat`), and accepting an
invitation or lifting a suspension answers 402 `no_seats`. A trial has no limit.

**The payment page.** `pay_url` opens `/pay/{subscription}/{token}` on the API's own address, with Razorpay's window.
Apps open it in a browser and never load Razorpay's script themselves: next to an unlocked vault, it could read it. The
page posts Razorpay's answer to `…/verify`, which checks the signature and then reads the subscription from Razorpay.
To fix a failed payment, `pay_url` is Razorpay's own page. Card, UPI and bank details never reach VaultSpec.

**Only on the web.** The iPhone, iPad and Android apps don't sell seats, show prices or link to the payment page.

## Policies

`GET /orgs/{id}` and `/sync` give each organisation's `policies`. `PUT /orgs/{id}/policies` (admin, with all the fields)
sets them; only owners change `two_owners`. An admin can't turn on a rule their own device doesn't meet.

| Policy | Values | Who holds to it |
|---|---|---|
| `two_step` | true, false | Server. From Cloud, when the device signed in; `POST /auth/two-step {cloud_token}` checks again → `{two_step}` |
| `second_password` | true, false | Server, from `unlock_mode`, which the app reports |
| `min_app` | 0, 4 | Server, from the `app` level in `/sync`, which the app reports |
| `create_vaults` | `admins`, `everyone` | Server. Who makes `shared` vaults |
| `move_out` | `admins`, `everyone` | Server. Who moves items out of the organisation's vaults. It stops a move, not a copy |
| `two_owners` | true, false | Server: see *Recovery* |
| `second_password_length` | 8–64 | Apps, when a second password is set and `second_password` is on |
| `auto_lock` | minutes, or null | Apps. At most this long without use; people can choose less, and "never" isn't offered |
| `clear_clipboard` | 10–600 seconds, or null | Apps |
| `export` | true, false | Apps leave the organisation's vaults out of exports when false |

In several organisations, the strictest of each applies to the app. Say in the admin panel which are enforced by the
server and which are followed by apps.

**Held back.** A device that doesn't meet `two_step`, `second_password` or `min_app` gets none of the organisation's
vaults: `/sync` sends them as deleted and lists why in `orgs[].withheld` (`two_step`, `second_password`, `app`). Vault
routes give 403 `policy`. Once the device meets them, the vaults arrive in full. Tell people what to do, and when
`two_step` is listed call `/auth/two-step` once per unlock.

**The password again.** Changing a role, confirming someone as an owner or admin, policies, recovery and offboarding
answer 403 `confirm_password` until `POST /auth/confirm {auth_key}`, which counts for 10 minutes in that session.

## Recovery

**Someone started again.** `GET /orgs/{id}/people` marks them `new_keys`. Compare fingerprints before confirming: whoever
controls their email and VaultSpec account could do the same. Then give back what they had:

| Call | Needs | Notes |
|---|---|---|
| `GET /orgs/{id}/lost-access` | active | `[{user_id, target_id, kind: "vault" or "team", role, private}]`: yours to give, or all of it for owners, admins and auditors |
| `POST /orgs/{id}/members/{uid}/restore {vaults, teams}` | vault admin, team manager, owner | `vaults: {id: {wrapped_key, key_version, key_epoch, grant_signature}}` with the role they had; `teams: {id: {epoch: wrapped}}` |

Vaults nobody else can open, like their private work vault, need the recovery key. The vaults they could open also get new
keys, because their old signature can't be checked any more.

**Using the recovery key** (owners only):

| Call | Notes |
|---|---|
| `GET /orgs/{id}/vaults` | admin. `[{vault_id, kind, items, people, admins, stale, holder_id, holder_email, holder_status}]`. `admins: 0` means nobody can manage it |
| `POST /orgs/{id}/recoveries {purpose, for_user, vaults}` | `reopen`: make `for_user` an admin of these vaults. `restore`: give back what `for_user` lost. `new_key`: replace the recovery key |
| `GET /orgs/{id}/recoveries` | Open requests. `ready` when it can be used |
| `POST …/recoveries/{rid}/approve`, `DELETE …/recoveries/{rid}` | Another owner approves; any owner stops it |
| `POST …/recoveries/{rid}/open` | The owner who asked. Gives each vault's `metadata` and `recovery_key {wrapped, epoch, grant_signature}` |
| `POST …/recoveries/{rid}/finish {vaults}` | The vault keys, wrapped for `for_user` |
| `POST …/recoveries/{rid}/new-key {entry, public, kit, owners, vaults, teams}` | A `recovery` entry at the next epoch, with the new seed for every owner, and every vault's and team's key wrapped for it |

- With `two_owners`, a request waits for another owner, or 3 days, so an owner who can't be reached doesn't lock everyone
  out. It can then be used for 1 day. Turning `two_owners` off goes through the same wait (`purpose: one_owner`). The
  server enforces this; the key itself would work for any one owner.
- Every request and use is in the events and emailed to every owner.
- **Check `grant_signature` before passing a vault's key on.** Someone the log has named must have signed it, perhaps
  someone who has left. Otherwise the server could hand over a key it made up. Leave out vaults that fail.
- The private vault of someone active or waiting can't be reopened: 409 `in_use`. Handed over, it becomes `shared`: give
  it a name that says whose it was.
- `new-key` needs suspended owners removed first: 409 `suspended_owner`.

## Offboarding

| Call | Needs | Notes |
|---|---|---|
| `POST /orgs/{id}/members/{uid}/offboard` | admin | Suspends them, ends their sessions and keeps a list of every item they could open |
| `GET /orgs/{id}/departures` | auditor | `[{id, user_id, email, started_at, removed_at, items, done}]` |
| `GET /orgs/{id}/departures/{did}/items` | auditor | `[{item_id, vault_id, done, changed}]`. `changed`: edited since they left |
| `POST /orgs/{id}/departures/{did}/items {items, done}` | admin | Ticks items off |

The app then hands over the vaults only they could manage (`reopen`), removes them with a signed entry, and changes the
keys of everything they could open. Titles come from the app's own copy: say how many items it can't name.

## Teams

A team has its own key pair. A vault's key is wrapped once for the team, and the team's key (an X-Wing seed) once for
each member and for the recovery key, so adding one person opens all the team's vaults. The log (`protocol.md` §8.4)
says which key is a team's and who is in it. Check both; the server's lists are only a convenience.

**Who can do what:** owners and admins create, rename and delete teams and choose managers. Managers add and remove plain
members of their own team. Adding someone needs the team's key: managers have it, and owners reach it with the recovery
key. Anyone can leave.

| Call | Needs | Notes |
|---|---|---|
| `GET /orgs/{id}/teams` | active | `[{id, name, is_default, epoch, public: {epoch: key}, stale, members, vaults, recovery}]`. `recovery` is for owners only |
| `POST /orgs/{id}/teams {id, name, is_default, public, recovery, log, wrapped}` | admin | `log`: a `team` entry at epoch 1, then yourself as `manager`. `recovery` is `{wrapped, epoch}`; `wrapped` is the seed for you |
| `PATCH /orgs/{id}/teams/{tid} {name, is_default}` | admin | `is_default`: the app that confirms a new person also adds them to this team |
| `POST /orgs/{id}/teams/{tid}/remove {entry}` | admin | A `team-remove` entry |
| `POST /orgs/{id}/teams/{tid}/members/{uid} {entry, keys}` | manager, or yourself to leave | A `team-member` entry: `member`, `manager` or `none`. Only when adding, `keys: {epoch: wrapped}` holds every version in `public`; otherwise 409 `team_keys_mismatch` |
| `POST /orgs/{id}/teams/{tid}/rotate-key {entry, public, recovery, members}` | manager | A `team` entry at the next epoch; `members: {user_id: {wrapped, key_version}}`, all of them. 409 `team_key_changed`, `team_changed` |
| `PUT /vaults/{id}/teams/{tid} {role, wrapped_key, team_epoch, grant_signature, key_epoch}` | vault admin | Shares a `shared` vault, or changes the team's role. 409 `team_key_changed` |
| `DELETE /vaults/{id}/teams/{tid}` | vault admin | 409 `last_admin` as for members |
| `GET /orgs/{id}/people/{uid}/access` | auditor, or yourself | `[{vault_id, kind, role, routes: [{role, team_id, team_name}]}]`: every vault they can open, and how |

**When someone leaves a team**, the team is `stale` until it gets a new key, and its vaults need one too. After each sync
an app changes what it can: team keys first, then vault keys. Old versions of a team's key stay until no vault uses them.

**Opening a vault through a team.** `/sync` gives the vault `teams: [{team_id, team_epoch, role, wrapped_key, added_by,
grant_signature}]`, and `orgs[].teams: [{id, name, role, epoch, keys: {epoch: wrapped}}]`. Unwrap the seed, then the
vault key. `role` and `wrapped_key` on the vault are your own membership: `wrapped_key` is null when you have none, and
the highest of all the roles counts. Apps from before teams skip those vaults, and `needs_update` in the people list
shows who has one.

## Sync

`GET /sync?since=<revision>&app=4&page=1000` →
`{revision, full, vaults: [...], items: [...], orgs: [...], personal_key_changes, next}`

- **Pages:** with `page`, at most that many items come at once. While `next` is set, ask again with the same `since`
  and `cursor=<next>`. Later pages hold only items. Apply everything together, after the last page.
- **`app`:** what the app can do. `3` means it opens vaults through teams; `4`, that it also
  follows *Policies*.

- **First run:** `since=0` returns the full state (live vaults and their live items).
- **After that:** pass the last `revision` you stored. You get only what changed, including
  tombstones:
  - `vaults[].deleted: true`: drop the vault and its items (vault deleted, you were removed, or the
    owner deleted their account)
  - `items[].deleted: true` with `data: null`: drop the item
- A vault you were just added to arrives with all its items.
- `orgs` always lists every organisation you're in, with your `role` and `status`. Organisation vaults carry `org_id` and
  `kind`. While you're suspended, or your device
  doesn't meet a policy, they arrive as deleted; when that's over they arrive in full.
- `vaults[].wrapped_key` is the vault key for you. Unwrap it with your X-Wing key; the AAD uses your
  own user id.
- Store the new `revision` only after you have applied the whole response.
