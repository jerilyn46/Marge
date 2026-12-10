# Friends by username: design (feature/friends)

Status: PR open, **not merged, not deployed**. Behind `--dart-define=MARGE_FRIENDS=true`
(also needs `MARGE_ONLINE_INVITE=true`); off by default, so prod builds are unchanged.

Goal: no more texting room codes. Pick a unique username on your existing online
(anonymous) account, find friends by username, accept requests, and tap **Invite** to
pull a friend into your lobby. Room codes stay as the fallback.

## 1. Data model (Firestore, project marge-online)

All documents are **written only by Cloud Functions** (Admin SDK). Every write that
touches two users runs in one server transaction.

| Path | Fields | Client read |
|---|---|---|
| `usernames/{lowercase}` | `uid, createdAt` (uniqueness claim) | none |
| `publicProfiles/{uid}` | `username` (case kept), `usernameLower`, `displayName`, `updatedAt` | owner only |
| `users/{uid}/friends/{otherUid}` | `uid, username, displayName, since` (denormalized) | owner only |
| `users/{uid}/requests/{otherUid}` | `uid, direction: in\|out, username, displayName, createdAt` | owner only |
| `users/{uid}/blocks/{otherUid}` | `uid, username, createdAt` | owner only |
| `invites/{fromUid}_{toUid}` | `from, to, fromUsername, fromDisplayName, roomId, roomCode, createdAt, expiresAt` | sender or recipient |
| `rateLimits/{uid}` | `request/invite/search/rename: [ms stamps]` | none |

- Friend edges and requests are stored on **both** sides, so each user reads only their
  own subcollections (no cross-user queries, no exposed uids beyond your own lists).
- Writing `users/{uid}/…` subcollections does not create `users/{uid}`, so the existing
  gem seeding (`ensureUser`) is untouched.
- One live invite per pair (deterministic id; re-inviting replaces it). `expiresAt` is
  now + 10 min, enforced on accept; a Firestore **TTL policy** on `invites.expiresAt`
  plus a `sweepRooms` phase delete expired invites.

### Callables (`functions/src/friendsApi.ts`, `acceptInvite` in `index.ts`)

`claimUsername`, `searchUsers`, `sendFriendRequest`, `respondFriendRequest`,
`cancelFriendRequest`, `removeFriend`, `blockUser`, `unblockUser`, `inviteFriend`,
`declineInvite`, `acceptInvite`. `joinRoom`'s transaction was factored into `joinTx`
so `acceptInvite` seats you with exactly the same checks (lobby open, ante, seat free).

## 2. Firestore rules

Deny-by-default stays. Added owner-only reads for `users/{uid}/friends|requests|blocks`
and `publicProfiles/{uid}`; `invites/{id}` readable only when `resource.data.to` or
`.from` is you (the client query filters `to == uid`). `usernames`, `rateLimits`,
`pushTokens`, `roomCodes` stay server-only. No client writes anywhere.

Indexes (`firestore.indexes.json` fieldOverrides): `blocks.uid` COLLECTION_GROUP (used by
delete-my-data to remove blocks others placed on you) and `invites.expiresAt` (TTL +
sweep). Username prefix search uses the automatic single-field index.

## 3. Abuse and privacy basics

- **Never exposes email/auth info** (anonymous anyway). Search returns `username`,
  `displayName` and your relation only, **no uids**. Requests are sent by username.
- **Search**: prefix, min 3 chars, max 10 results, username charset only; hides
  yourself, people you blocked and people who blocked you. 60 searches / 10 min.
- **Usernames**: 3–16 chars, letters/digits/underscore, unique case-insensitively, case
  kept for display. Reserved names/prefixes (admin, marge_, support…) and an offensive
  substring list with leet folding (client mirror is test-locked to the server list).
  Renames free the old name; 5 renames / day.
- **Rate limits** (sliding window, server): 20 friend requests / hour, 30 invites / hour.
- **Blocking**: removes friendship, requests and invites both ways; hides both from
  each other's search; their later requests are **silently dropped** (they see
  "Request sent", you see nothing); invites require friendship so they can't invite.
  The blocked person is never told.
- **Invites** expire after 10 minutes; only the recipient can accept; accepting
  re-checks expiry and blocks.
- **Delete my online data** now also deletes: username claim, public profile, both
  sides of every friend edge and request, blocks you placed **and blocks others placed
  on you**, invites to/from you, and your rate-limit doc (then `users/{uid}`
  recursively).

## 4. UX flow (behind the flag)

- **Where**: Online lobby ("Play online (invite)") gets a **FRIENDS** button →
  *Online friends* screen. Kept separate from Home's existing offline "Friends" (named
  waiting chairs, local only) to avoid mixing the two.
- **Username prompt**: first visit to Online friends shows "Pick a username" prefilled
  from the table name (sanitized), with local validation before the server call. The
  pencil next to your username changes it.
- **Online friends screen**: your @username; search box + results (ADD / ACCEPT /
  Requested / Friends; long-press a result to block); Friend requests (accept ✓,
  decline ✕, cancel outgoing); Friends (INVITE button + ⋮ Remove / Block); Blocked (n)
  with Unblock; footer reminding that room codes still work.
- **Invite to game**: INVITE uses the lobby you're already seated in, else creates a
  4-seat room (no bots, ante 10), sends the invite and opens that lobby. Inside a lobby
  with an open seat, **INVITE A FRIEND** opens a sheet of friends.
- **Invite toast**: an in-app card over every screen: "Ana invited you to a game · Room
  ABC234 · expires in 9 min" with **NOT NOW** / **JOIN**. JOIN opens the lobby and
  seats you (`acceptInvite`); the match screen opens when the host starts.
- **Push**: the repo already has FCM for "Your turn" (`pushTokens/{uid}`, channel
  `marge_online_turns`), so invites reuse it: data `{type: invite, inviteId, roomId,
  code}`, new channel `marge_online_invites` ("Game invites (online)"), 10-min TTL.
  Tapping it opens Marge, where the toast shows the invite.

## 5. Privacy / Data safety impact (needs Legal before release)

Newly collected/stored, linked to the anonymous online account:
- **Username** (user-chosen, public to other players via search) → *Personal info:
  User IDs* / or *App activity: Other user-generated content* depending on Legal's read.
- **Friend list, friend requests, blocks** → *Social: Other user-generated content /
  App activity: Other actions*.
- **Game invites** (who invited whom, room, time; deleted after ~10 min) → *App activity*.
- Stored on Firebase (Google Cloud); not shared with third parties; not used for ads;
  deletable in-app via **Delete my online data** (covers all of the above).

The privacy policy and the Play **Data safety** form must be updated before the flag is
turned on in a Play build.

## 6. Risks and follow-ups

- **Anonymous auth = one account per install.** The uid persists across app restarts
  and updates, but `android:allowBackup="false"` means **uninstall/reinstall, "Clear
  data", or a new phone creates a new uid**: the friends list, requests and online gems
  are lost, and the old **username stays claimed by the dead account**. Follow-up
  (needs Jerilyn's OK; not in this PR): optional account linking (Google Sign-In via
  `linkWithCredential`, which keeps the same uid) and/or releasing usernames of
  accounts inactive for N days.
- A blocked user can delete their online data and come back as a new account
  (inherent to anonymous auth).
- Offensive-name filter is a short substring list (has a known Scunthorpe hit:
  "scunthorpe"). No report/moderation flow yet.
- Display names are still free text (existing behavior); only usernames are filtered.
