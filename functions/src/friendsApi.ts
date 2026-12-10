/**
 * Friends by username — callables (v2). Every write that touches two users
 * runs here (Admin SDK, one transaction) so firestore.rules stay deny-by-default:
 * clients may only READ their own friends/requests/blocks, their own
 * publicProfiles doc and invites addressed to/from them. See docs/friends-design.md.
 *
 * Data (all server-written):
 *   usernames/{lower}               { uid, createdAt }                     server-only
 *   publicProfiles/{uid}            { username, usernameLower, displayName, updatedAt }
 *   users/{uid}/friends/{otherUid}  { uid, username, displayName, since }
 *   users/{uid}/requests/{otherUid} { uid, direction: "in"|"out", username, displayName, createdAt }
 *   users/{uid}/blocks/{otherUid}   { uid, username, createdAt }
 *   invites/{from}_{to}             { from, to, fromUsername, fromDisplayName, roomId, roomCode, createdAt, expiresAt }
 *   rateLimits/{uid}                { request: [ms], invite: [ms], search: [ms], rename: [ms] } server-only
 */
import { DocumentReference, FieldValue, getFirestore, Timestamp, Transaction } from "firebase-admin/firestore";
import { CallableRequest, HttpsError, onCall } from "firebase-functions/v2/https";
import { logger } from "firebase-functions";
import {
  appCheckMode, bucketOf, bucketTake, cleanDisplayName, INVITE_TTL_MS, inviteId, inviteLive, IpKind, IP_LIMITS,
  RateKind, rateTake, Relation, clientIpFrom, ipLimitDecision, withRetry, SEARCH_RESULTS, SEARCH_SCAN, searchPrefix, tombstoneBlocks, USERNAME_COOLDOWN_MS,
  usernameMessage, validateUsername,
} from "./friends";
import { createHash } from "node:crypto";
import { uidOfChecked } from "./authGuard";
import { InvitePush, sendInvitePush } from "./push";
import { pushDeps } from "./pushWiring";

const db = () => getFirestore();
const userRef = (uid: string) => db().collection("users").doc(uid);
const friendRef = (a: string, b: string) => userRef(a).collection("friends").doc(b);
const reqRef = (a: string, b: string) => userRef(a).collection("requests").doc(b);
const blockRef = (a: string, b: string) => userRef(a).collection("blocks").doc(b);
const profileRef = (uid: string) => db().collection("publicProfiles").doc(uid);
const nameRef = (lower: string) => db().collection("usernames").doc(lower);
const inviteRef = (id: string) => db().collection("invites").doc(id);
const rateRef = (uid: string) => db().collection("rateLimits").doc(uid);
const blockedByRef = (blocked: string, blocker: string) => userRef(blocked).collection("blockedBy").doc(blocker);
const tombRef = (lower: string) => db().collection("usernameTombstones").doc(lower);
const ipRateRef = (id: string) => db().collection("ipRateLimits").doc(id);
const cleanupRef = (uid: string) => db().collection("cleanupFailures").doc(uid);

/**
 * App Check for the friends callables that scripted anonymous accounts could
 * abuse (search, friend requests, username claims). Mode from the
 * FRIENDS_APP_CHECK env var: monitor (default) logs and allows; enforce rejects
 * calls without a valid App Check token; off skips. Stay in monitor until the
 * App Check console setup (Play Integrity, SHA-256, debug tokens) is done.
 */
function checkAppCheck(req: CallableRequest, where: string) {
  const mode = appCheckMode(process.env.FRIENDS_APP_CHECK);
  if (mode === "off") return;
  const ok = !!req.app;
  if (!ok) logger.warn("friends app check: missing or invalid token", { where, mode });
  if (!ok && mode === "enforce") throw new HttpsError("failed-precondition", "App verification failed");
}

/**
 * Client IP for per-IP limits: the rightmost X-Forwarded-For hop (the one
 * Google's front end appends), never the client-supplied leftmost entries.
 * See clientIpFrom in friends.ts (Tester M1b). Hashed before storing.
 */
function clientIp(req: CallableRequest): string {
  const sock = (req.rawRequest as { socket?: { remoteAddress?: string } } | undefined)?.socket?.remoteAddress;
  return clientIpFrom(req.rawRequest?.headers?.["x-forwarded-for"], req.rawRequest?.ip, sock);
}
const ipHash = (ip: string) => createHash("sha256").update(ip).digest("hex").slice(0, 24);

/** Per-IP (checked first) + soft/hard global fixed-window limits. */
async function takeIpLimits(req: CallableRequest, kind: IpKind) {
  const { windowMs, globalSoft } = IP_LIMITS[kind];
  const now = Date.now();
  const bucket = bucketOf(now, windowMs);
  const expiresAt = Timestamp.fromMillis((bucket + 2) * windowMs); // TTL: keep one extra window
  const ipRef = ipRateRef(`${kind}-ip-${ipHash(clientIp(req))}-${bucket}`);
  const gRef = ipRateRef(`${kind}-global-${bucket}`);
  const crossed = await db().runTransaction(async (tx) => {
    const ipSnap = await tx.get(ipRef);
    // Per-IP first: a call over its IP limit never reads or charges the global bucket.
    const pre = ipLimitDecision(ipSnap.data()?.count, 0, kind);
    if (!pre.ok) throw new HttpsError("resource-exhausted", `Too many ${kind}s, slow down`);
    const gSnap = await tx.get(gRef);
    const d = ipLimitDecision(ipSnap.data()?.count, gSnap.data()?.count, kind);
    if (!d.ok) throw new HttpsError("resource-exhausted", `Too many ${kind}s, slow down`);
    tx.set(ipRef, { kind, scope: "ip", count: d.ipNext, expiresAt }, { merge: true });
    tx.set(gRef, { kind, scope: "global", count: d.gNext, expiresAt }, { merge: true });
    return d.crossedSoft;
  });
  if (crossed) logger.error("FRIENDS_GLOBAL_SOFT_CAP: global limit passed its soft cap (still allowing)", { kind, globalSoft, bucket });
}

/** Record a released username for its former owner (30-day cooldown for everyone else). */
function writeTombstone(tx: Transaction, lower: string, uid: string, now = Date.now()) {
  const availableAtMs = now + USERNAME_COOLDOWN_MS;
  tx.set(tombRef(lower), { uid, releasedAt: Timestamp.fromMillis(now), availableAt: Timestamp.fromMillis(availableAtMs), availableAtMs });
}



function otherUid(raw: unknown, me: string): string {
  const u = typeof raw === "string" ? raw.trim() : "";
  if (!u || u.length > 128 || u.includes("/")) throw new HttpsError("invalid-argument", "Bad player id");
  if (u === me) throw new HttpsError("invalid-argument", "That's you");
  return u;
}

type Profile = { username: string; usernameLower: string; displayName: string };
const profileOf = (d: FirebaseFirestore.DocumentSnapshot): Profile | null =>
  d.exists ? (d.data() as Profile) : null;

/** Read the limiter doc (inside a tx, before any write). */
async function readRate(tx: Transaction, uid: string) {
  return (await tx.get(rateRef(uid))).data() ?? {};
}

/** Consume one unit of `kind` or throw resource-exhausted. Writes (call after all reads). */
function useRate(tx: Transaction, uid: string, rate: Record<string, unknown>, kind: RateKind, now = Date.now()) {
  const next = rateTake(rate[kind], kind, now);
  if (!next) throw new HttpsError("resource-exhausted", `Too many ${kind}s, slow down`);
  tx.set(rateRef(uid), { [kind]: next }, { merge: true });
}

/** Rate-limit outside a bigger transaction (search). */
async function takeRate(uid: string, kind: RateKind) {
  await db().runTransaction(async (tx) => useRate(tx, uid, await readRate(tx, uid), kind));
}

function edge(p: Profile | null, uid: string) {
  return { uid, username: p?.username ?? "", displayName: p?.displayName ?? "" };
}

function deleteBetween(tx: Transaction, a: string, b: string) {
  tx.delete(friendRef(a, b)); tx.delete(friendRef(b, a));
  tx.delete(reqRef(a, b)); tx.delete(reqRef(b, a));
  tx.delete(inviteRef(inviteId(a, b))); tx.delete(inviteRef(inviteId(b, a)));
}

function makeFriends(tx: Transaction, a: string, pa: Profile | null, b: string, pb: Profile | null) {
  const since = FieldValue.serverTimestamp();
  tx.set(friendRef(a, b), { ...edge(pb, b), since });
  tx.set(friendRef(b, a), { ...edge(pa, a), since });
  tx.delete(reqRef(a, b)); tx.delete(reqRef(b, a));
}

/** Pick or change your unique username (case kept for display, unique case-insensitively). */
export const claimUsername = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  checkAppCheck(req, "claimUsername");
  const v = validateUsername(req.data?.username);
  if (!v.ok) throw new HttpsError("invalid-argument", usernameMessage(v.reason));
  const displayName = cleanDisplayName(req.data?.displayName);
  // First-time claims are limited per IP (a per-account limit can't trigger:
  // each account claims once). Charged before the claim so failed attempts count too.
  if (!(await profileRef(uid).get()).exists) await takeIpLimits(req, "claim");
  const res = await db().runTransaction(async (tx) => {
    const [nameSnap, profSnap, tombSnap] = await Promise.all([
      tx.get(nameRef(v.lower)), tx.get(profileRef(uid)), tx.get(tombRef(v.lower)),
    ]);
    const rate = await readRate(tx, uid);
    if (nameSnap.exists && nameSnap.data()!.uid !== uid) throw new HttpsError("already-exists", "Username taken");
    if (!nameSnap.exists && tombstoneBlocks(tombSnap.data(), uid, Date.now())) {
      throw new HttpsError("already-exists", "Username recently released");
    }
    const old = profileOf(profSnap);
    if (old && old.username === v.name && old.displayName === displayName) return { changed: false };
    if (old && old.usernameLower !== v.lower) {
      useRate(tx, uid, rate, "rename");
      tx.delete(nameRef(old.usernameLower));
      writeTombstone(tx, old.usernameLower, uid);
    }
    if (tombSnap.exists) tx.delete(tombRef(v.lower)); // reclaiming own name, or cooldown over
    tx.set(nameRef(v.lower), { uid, createdAt: FieldValue.serverTimestamp() });
    tx.set(profileRef(uid), { username: v.name, usernameLower: v.lower, displayName, updatedAt: FieldValue.serverTimestamp() });
    return { changed: true };
  });
  if (res.changed) await refreshCopies(uid, { username: v.name, usernameLower: v.lower, displayName });
  return { username: v.name, displayName };
});

/** Best effort: update the denormalized name on friends' lists and pending requests after a rename. */
async function refreshCopies(uid: string, p: Profile) {
  try {
    const [friends, reqs] = await Promise.all([userRef(uid).collection("friends").get(), userRef(uid).collection("requests").get()]);
    const w = db().bulkWriter();
    for (const d of friends.docs) w.set(friendRef(d.id, uid), { username: p.username, displayName: p.displayName }, { merge: true });
    for (const d of reqs.docs) if (d.data().direction === "out") w.set(reqRef(d.id, uid), { username: p.username, displayName: p.displayName }, { merge: true });
    await w.close();
  } catch (e) { logger.warn("refreshCopies failed", { error: String(e) }); }
}

/**
 * Prefix search on usernames (min 3 chars, max 10 results), public fields only.
 * Hidden: yourself, anyone you blocked, anyone who blocked you. Never returns uids.
 */
const SEARCH_MAX_PAGES = 8;

export const searchUsers = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  checkAppCheck(req, "searchUsers");
  const q = searchPrefix(req.data?.q);
  if (!q) throw new HttpsError("invalid-argument", "Type at least 3 letters of a username");
  await takeRate(uid, "search");
  await takeIpLimits(req, "search");
  // Over-fetch and page past rows filtered out (self, blocked either way) until
  // SEARCH_RESULTS are found or the prefix runs out (at most SEARCH_MAX_PAGES pages).
  const results: Array<{ username: string; displayName: string; relation: Relation }> = [];
  let cursor: FirebaseFirestore.QueryDocumentSnapshot | null = null;
  for (let page = 0; page < SEARCH_MAX_PAGES && results.length < SEARCH_RESULTS; page++) {
    let query = db().collection("publicProfiles").where("usernameLower", ">=", q)
      .where("usernameLower", "<", q + "\uf8ff").orderBy("usernameLower").limit(SEARCH_SCAN);
    if (cursor) query = query.startAfter(cursor);
    const snap = await query.get();
    if (snap.empty) break;
    cursor = snap.docs[snap.docs.length - 1];
    const cands = snap.docs.filter((d) => d.id !== uid);
    if (cands.length) {
      const refs = cands.flatMap((d) => [blockRef(uid, d.id), blockRef(d.id, uid), friendRef(uid, d.id), reqRef(uid, d.id)]);
      const got = await db().getAll(...refs);
      cands.forEach((d, i) => {
        const [iBlocked, theyBlocked, friend, request] = got.slice(i * 4, i * 4 + 4);
        if (iBlocked.exists || theyBlocked.exists || results.length >= SEARCH_RESULTS) return;
        const p = d.data() as Profile;
        const relation: Relation = friend.exists ? "friend"
          : request.exists ? (request.data()!.direction === "in" ? "incoming" : "outgoing") : "none";
        results.push({ username: p.username, displayName: p.displayName ?? "", relation });
      });
    }
    if (snap.size < SEARCH_SCAN) break; // source exhausted
  }
  return { results };
});


async function resolveUsername(raw: unknown): Promise<string> {
  const v = searchPrefix(raw);
  const snap = v ? await nameRef(v).get() : null;
  if (!snap?.exists) throw new HttpsError("not-found", "No player with that username");
  return snap.data()!.uid as string;
}

/**
 * Send a friend request by username. If they already asked you, you become friends.
 * If they blocked you, it is silently dropped (you see "pending", they see nothing).
 */
export const sendFriendRequest = onCall(async (req) => {
  const me = await uidOfChecked(req);
  checkAppCheck(req, "sendFriendRequest");
  const them = otherUid(await resolveUsername(req.data?.username), me);
  await takeIpLimits(req, "request");
  const status = await db().runTransaction(async (tx) => {
    const [myProf, theirProf, iBlocked, theyBlocked, friend, mine] = await Promise.all([
      tx.get(profileRef(me)), tx.get(profileRef(them)), tx.get(blockRef(me, them)), tx.get(blockRef(them, me)),
      tx.get(friendRef(me, them)), tx.get(reqRef(me, them)),
    ]);
    const rate = await readRate(tx, me);
    const pm = profileOf(myProf), pt = profileOf(theirProf);
    if (!pm) throw new HttpsError("failed-precondition", "Pick a username first");
    if (iBlocked.exists) throw new HttpsError("failed-precondition", "Unblock them first");
    if (friend.exists) return "friends";
    if (mine.exists && mine.data()!.direction === "in") { makeFriends(tx, me, pm, them, pt); return "friends"; }
    if (mine.exists) return "pending";
    useRate(tx, me, rate, "request");
    const at = FieldValue.serverTimestamp();
    tx.set(reqRef(me, them), { ...edge(pt, them), direction: "out", createdAt: at });
    if (!theyBlocked.exists) tx.set(reqRef(them, me), { ...edge(pm, me), direction: "in", createdAt: at });
    return "pending";
  });
  return { status };
});

/** Accept or decline an incoming request (`uid` = requester). */
export const respondFriendRequest = onCall(async (req) => {
  const me = await uidOfChecked(req);
  const them = otherUid(req.data?.uid, me);
  const accept = req.data?.accept === true;
  await db().runTransaction(async (tx) => {
    const [mine, pm, pt] = await Promise.all([tx.get(reqRef(me, them)), tx.get(profileRef(me)), tx.get(profileRef(them))]);
    if (!mine.exists || mine.data()!.direction !== "in") throw new HttpsError("not-found", "Request not found");
    if (accept) makeFriends(tx, me, profileOf(pm), them, profileOf(pt));
    else { tx.delete(reqRef(me, them)); tx.delete(reqRef(them, me)); }
  });
  return { ok: true };
});

/** Withdraw a request you sent. */
export const cancelFriendRequest = onCall(async (req) => {
  const me = await uidOfChecked(req);
  const them = otherUid(req.data?.uid, me);
  await db().runTransaction(async (tx) => {
    const mine = await tx.get(reqRef(me, them));
    if (!mine.exists || mine.data()!.direction !== "out") throw new HttpsError("not-found", "Request not found");
    tx.delete(reqRef(me, them)); tx.delete(reqRef(them, me));
  });
  return { ok: true };
});

/** Unfriend (both lists) and drop pending invites between you. */
export const removeFriend = onCall(async (req) => {
  const me = await uidOfChecked(req);
  const them = otherUid(req.data?.uid, me);
  await db().runTransaction(async (tx) => { deleteBetween(tx, me, them); });
  return { ok: true };
});

/**
 * Block by uid (from your lists) or username (from search). Unfriends, deletes
 * requests and invites both ways; afterwards you are hidden from each other's
 * search and their requests/invites are silently dropped.
 */
export const blockUser = onCall(async (req) => {
  const me = await uidOfChecked(req);
  const them = otherUid(req.data?.uid ?? await resolveUsername(req.data?.username), me);
  await db().runTransaction(async (tx) => {
    const pt = profileOf(await tx.get(profileRef(them)));
    deleteBetween(tx, me, them); // removes friend edges, request edges both ways and invites
    tx.set(blockRef(me, them), { uid: them, username: pt?.username ?? "", createdAt: FieldValue.serverTimestamp() });
    // Reverse entry so "Delete my online data" can find blocks placed on this user
    // without the blocks.uid collection-group index.
    tx.set(blockedByRef(them, me), { uid: me, createdAt: FieldValue.serverTimestamp() });
  });
  return { ok: true };
});

export const unblockUser = onCall(async (req) => {
  const me = await uidOfChecked(req);
  const them = otherUid(req.data?.uid, me);
  // Also drop any "shadow" outgoing request the blocked user sent while blocked,
  // so it doesn't sit as "Request sent" forever after the unblock.
  const b = db().batch();
  b.delete(blockRef(me, them));
  b.delete(blockedByRef(them, me));
  b.delete(reqRef(me, them));
  b.delete(reqRef(them, me));
  await b.commit();
  return { ok: true };
});

/**
 * Invite a friend into a lobby room you sit in. One live invite per pair
 * (re-inviting replaces it); expires after 10 min. Sends a push if the friend
 * has a token; the in-app toast listens to invites/{id} where to == uid.
 */
export const inviteFriend = onCall(async (req) => {
  const me = await uidOfChecked(req);
  const them = otherUid(req.data?.friendUid, me);
  const roomId = typeof req.data?.roomId === "string" ? req.data.roomId : "";
  if (!roomId || roomId.includes("/")) throw new HttpsError("invalid-argument", "Bad room");
  const id = inviteId(me, them);
  const push = await db().runTransaction(async (tx): Promise<InvitePush> => {
    const [friend, roomSnap, pm] = await Promise.all([
      tx.get(friendRef(me, them)), tx.get(db().collection("rooms").doc(roomId)), tx.get(profileRef(me)),
    ]);
    const rate = await readRate(tx, me);
    if (!friend.exists) throw new HttpsError("permission-denied", "Not your friend");
    const room = roomSnap.data();
    if (!room || room.status !== "lobby") throw new HttpsError("failed-precondition", "Room not open");
    const seats = (room.seats ?? []) as Array<Record<string, unknown>>;
    if (!seats.some((s) => s.uid === me)) throw new HttpsError("permission-denied", "Not seated in this room");
    if (seats.some((s) => s.uid === them)) throw new HttpsError("already-exists", "Friend already at this table");
    if (!seats.some((s) => s.kind === "open")) throw new HttpsError("resource-exhausted", "Room full");
    useRate(tx, me, rate, "invite");
    const p = profileOf(pm);
    const fromName = p?.displayName || p?.username || "";
    tx.set(inviteRef(id), {
      from: me, to: them, fromUsername: p?.username ?? "", fromDisplayName: p?.displayName ?? "",
      roomId, roomCode: room.code ?? "", createdAt: FieldValue.serverTimestamp(),
      expiresAt: Timestamp.fromMillis(Date.now() + INVITE_TTL_MS),
    });
    return { uid: them, inviteId: id, roomId, code: room.code ?? "", fromName };
  });
  await sendInvitePush(push, pushDeps);
  return { inviteId: id, roomCode: push.code };
});

/** Dismiss (recipient) or withdraw (sender) an invite. */
export const declineInvite = onCall(async (req) => {
  const me = await uidOfChecked(req);
  const id = String(req.data?.inviteId ?? "");
  if (!id || id.includes("/")) throw new HttpsError("invalid-argument", "Bad invite");
  await db().runTransaction(async (tx) => {
    const inv = (await tx.get(inviteRef(id))).data();
    if (!inv) return;
    if (inv.to !== me && inv.from !== me) throw new HttpsError("not-found", "Invite not found");
    tx.delete(inviteRef(id));
  });
  return { ok: true };
});

/**
 * For acceptInvite (index.ts): read + validate an invite addressed to `uid`
 * inside the join transaction. Returns the room id and the invite ref to delete.
 */
export async function takeInvite(tx: Transaction, id: unknown, uid: string): Promise<{ roomId: string; ref: DocumentReference }> {
  const sid = typeof id === "string" ? id : "";
  if (!sid || sid.includes("/")) throw new HttpsError("invalid-argument", "Bad invite");
  const ref = inviteRef(sid);
  const inv = (await tx.get(ref)).data();
  if (!inv || inv.to !== uid || !inviteLive((inv.expiresAt as Timestamp | undefined)?.toMillis(), Date.now())) {
    throw new HttpsError("not-found", "Invite expired");
  }
  const blocked = await tx.get(blockRef(uid, inv.from));
  if (blocked.exists) throw new HttpsError("not-found", "Invite expired");
  return { roomId: inv.roomId as string, ref };
}

/** sweepRooms phase: invites past expiresAt (TTL policy also deletes them, within ~24 h). */
export async function sweepExpiredInvites(now: number) {
  const snap = await db().collection("invites").where("expiresAt", "<", Timestamp.fromMillis(now)).limit(200).get();
  if (snap.empty) return 0;
  const b = db().batch();
  snap.docs.forEach((d) => b.delete(d.ref));
  await b.commit();
  return snap.size;
}

/**
 * deleteOnlineData: username, public profile, both sides of every friend edge
 * and request, blocks you placed and blocks others placed on you, invites to
 * or from you, and your rate-limit doc. users/{uid} (+ subcollections) is
 * deleted recursively.
 */
export async function deleteFriendData(uid: string) {
  const me = userRef(uid);
  const [friends, reqs, blockedBy, myBlocks, blockedMeCG, invFrom, invTo, prof] = await Promise.all([
    me.collection("friends").get(), me.collection("requests").get(),
    // Blocks others placed on me, via the reverse index written by blockUser (no collection-group index needed).
    me.collection("blockedBy").get(),
    // Blocks I placed: remove their reverse entries.
    me.collection("blocks").get(),
    // Legacy blocks from before the reverse index existed: collection-group query
    // (needs the blocks.uid index; skipped with a log if it isn't built).
    db().collectionGroup("blocks").where("uid", "==", uid).get().catch((e) => {
      logger.error("deleteFriendData: blocks-on-me collection-group query failed (index?)", { error: String(e) });
      return { docs: [] as FirebaseFirestore.QueryDocumentSnapshot[] };
    }),
    db().collection("invites").where("from", "==", uid).get(),
    db().collection("invites").where("to", "==", uid).get(),
    profileRef(uid).get(),
  ]);
  const w = db().bulkWriter();
  for (const d of friends.docs) w.delete(friendRef(d.id, uid));
  for (const d of reqs.docs) w.delete(reqRef(d.id, uid));
  for (const d of blockedBy.docs) w.delete(blockRef(d.id, uid)); // d.id = the blocker
  for (const d of blockedMeCG.docs) w.delete(d.ref);
  for (const d of myBlocks.docs) w.delete(blockedByRef(d.id, uid)); // d.id = the blocked user
  for (const d of [...invFrom.docs, ...invTo.docs]) w.delete(d.ref);
  const lower = profileOf(prof)?.usernameLower;
  if (lower) {
    const n = await nameRef(lower).get();
    if (n.data()?.uid === uid) {
      w.delete(nameRef(lower));
      // Cooldown: nobody else can take this name for 30 days (the owner's account is gone anyway).
      const now = Date.now();
      const availableAtMs = now + USERNAME_COOLDOWN_MS;
      w.set(tombRef(lower), { uid, releasedAt: Timestamp.fromMillis(now), availableAt: Timestamp.fromMillis(availableAtMs), availableAtMs });
    }
  }
  w.delete(profileRef(uid));
  w.delete(rateRef(uid));
  await w.close();
  await db().recursiveDelete(me); // users/{uid} and its friends/requests/blocks/blockedBy
  return { friends: friends.size, requests: reqs.size };
}

/**
 * deleteOnlineData's friends step: one retry with a short backoff. If it still
 * fails, record cleanupFailures/{uid} (server-only) and log FRIENDS_CLEANUP_FAILED
 * (alert on it); sweepRooms retries the record via retryCleanupFailures.
 * Never throws, so the account deletion itself always completes.
 */
export async function deleteFriendDataOrRecord(uid: string, backoffMs = 500) {
  try {
    return await withRetry(() => deleteFriendData(uid), 2, backoffMs);
  } catch (e) {
    const error = String((e as Error)?.message ?? e).slice(0, 500);
    logger.error("FRIENDS_CLEANUP_FAILED: deleteOnlineData friends cleanup failed after retry; queued for sweepRooms", { uid, error });
    try {
      await cleanupRef(uid).set({ uid, kind: "friends", error, attempts: 2, failedAt: FieldValue.serverTimestamp(), lastTriedAt: FieldValue.serverTimestamp() });
    } catch (e2) {
      logger.error("FRIENDS_CLEANUP_FAILED: could not record cleanupFailures doc", { uid, error: String(e2) });
    }
    return { friends: 0, requests: 0 };
  }
}

/** sweepRooms phase: retry queued friends cleanups; delete the record on success. */
export async function retryCleanupFailures(limit = 20) {
  const snap = await db().collection("cleanupFailures").limit(limit).get();
  let fixed = 0;
  for (const d of snap.docs) {
    try {
      await deleteFriendData(d.id);
      await d.ref.delete();
      fixed++;
    } catch (e) {
      const error = String((e as Error)?.message ?? e).slice(0, 500);
      logger.error("FRIENDS_CLEANUP_FAILED: sweep retry failed", { uid: d.id, error });
      await d.ref.update({ error, attempts: FieldValue.increment(1), lastTriedAt: FieldValue.serverTimestamp() }).catch(() => undefined);
    }
  }
  return fixed;
}

/** Server clock for clients (invite card expiry uses server time, not the device clock). */
export const getServerTime = onCall(async (req) => {
  await uidOfChecked(req);
  return { nowMs: Date.now() };
});

/** sweepRooms phase: expired username tombstones and old IP-limit buckets (TTL policies are the backstop). */
export async function sweepFriendsExpiry(now: number) {
  let n = 0;
  for (const [coll, field] of [["usernameTombstones", "availableAt"], ["ipRateLimits", "expiresAt"], ["deletedAccounts", "expiresAt"]] as const) {
    const snap = await db().collection(coll).where(field, "<", Timestamp.fromMillis(now)).limit(200).get();
    if (snap.empty) continue;
    const b = db().batch();
    snap.docs.forEach((d) => b.delete(d.ref));
    await b.commit();
    n += snap.size;
  }
  return n;
}
