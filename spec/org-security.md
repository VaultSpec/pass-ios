# Organisations: who we protect against

**Status:** draft, 2026-12-14. Companion to `protocol.md` §8. Nothing here has had an outside review yet; one is planned
before launch.

## What the server can see

| It sees | It never sees |
|---|---|
| Organisation and team names, members' emails, roles | Vault names, item names or contents, files' names or contents |
| Which vaults exist, who can open them, how many items they have | Vault, team, recovery or item keys |
| When things change, and from which session | Passwords, and the printed recovery kit |
| That a work item was opened, copied, used or exported, by whom and on which device: ids only, as reported by the apps | Anything about personal vaults' use |
| That a link to one item exists, who made it, when it ends, how often it was opened, and any addresses it's limited to | The link's secret, or the item's title or contents |

## Threats

| Who | What they might try | What stops them | What is left |
|---|---|---|---|
| **A dishonest or hacked server** | Add a fake member, or swap someone's public key to be given a vault key | Entries and grants are signed by people's keys; apps check the log | A brand-new device has nothing remembered to compare with. Invites carry the hash of entry 1, but they travel by email. Comparing fingerprints closes this gap. |
| | Hide that someone was removed | Apps refuse a log shorter than the one they last saw | It can withhold *new* entries, so a removal may arrive late |
| | Show two people different histories | Each app notices if its own history changes | Two people don't compare automatically. Later: show the log's current hash in the admin panel. |
| | Serve web code that steals keys | Strict security headers | Anyone using the web app trusts the code it loads. The Mac, iPhone and Android apps don't have this weakness. |
| **A former employee** | Keep reading after leaving | The server stops sending data and apps delete their copy. A changed vault key then makes old keys useless for new saves. | Anything they saw or copied. Those passwords must be changed, and offboarding lists them. |
| **A dishonest member** | Take more access than given | The server enforces vault roles; the log enforces organisation roles | They can copy whatever they can open |
| **A dishonest admin** | Make themselves owner, or replace an owner's keys | The log's rules refuse both, on every app | They can add an accomplice as a member, in their own name and permanently on record |
| **A dishonest owner** | Open any organisation vault with the recovery key | Nothing: this is intended. Members are told, and owners are emailed. | The email depends on an honest server |
| **A stolen admin session** | Change people or teams | Changes need the admin's private keys, which a session token doesn't give | An *unlocked* device can. The server asks for the password again before roles, policies, recovery and offboarding. |
| **Someone who finds the printed kit** | Open the company's vaults | The kit only opens an envelope that the server gives to signed-in owners | An owner's account and the kit together open everything |

| **Someone who gets hold of an item link** | Open what was shared | The link ends when its time is up, after one opening, or when it's stopped. It can also be limited to named people, who confirm a code sent to their email. | Without named people, whoever has the link can open it. A copy that was opened can't be taken back, so the password must be changed. |
| **Someone with a member's email and VaultSpec account** | Start the account again with their own keys and be given the work vaults | An admin must confirm the new keys, and the panel asks them to compare fingerprints first. The member is emailed. | An admin who confirms without comparing |

## Policies: how firmly each holds

- **The server withholds the vaults:** two-step sign-in, second password, app version. Two-step comes from VaultSpec
  Cloud when a device signs in, so turning it off later is noticed at the next sign-in. The other two are reported by the
  app, and a modified app could lie.
- **The server refuses the request:** who makes vaults, who moves items out or shares them with a link, a second owner's
  approval. Moving is not copying: whoever can read an item can copy it.
- **Our apps follow them:** auto-lock, clipboard, export, second password length. They prevent accidents, not intent.
- **The activity log** has the same two kinds of entry: what the server did itself, and what apps report. A modified or
  offline app can leave reports out, so a missing entry proves nothing. The log says so where it's shown.
- **A second owner's approval** covers the recovery requests. It isn't cryptographic, and one owner can still add
  themselves to a team, which the signed log shows.

## Promises to keep

1. **Personal vaults are never wrapped for a team or the recovery key.** Apps must refuse to do it, whatever the server asks.
2. **Private work vaults belong to the organisation.** Colleagues can't open them, but the recovery key can. Apps must
   say so when the vault is first shown.
3. Apps stop at a log entry they don't understand. They never skip it or carry on with half the log.
4. An app never passes on a vault key from a recovery copy that nobody in the signed log vouched for.
5. "Use-only" sharing hides a value on screen. It isn't a barrier, and must never be described as one.

## Questions for the reviewer

- Is trusting the founder's key from the invite good enough, or should owners have to compare fingerprints?
- Should the log's current hash be published somewhere outside our control?
- Using the recovery key needs a second owner by a server rule, not cryptographically. We chose that (2026-12-20)
  because a key split between two owners is lost for good when one of them is. Is the rule, with its 3-day wait and an
  email to every owner, enough?
