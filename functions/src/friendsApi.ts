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
  cleanDisplayName, INVITE_TTL_MS, inviteId, inviteLive, RateKind, rateTake, Relation, SEARCH_RESULTS, SEARCH_SCAN,
  searchPrefix, usernameMessage, validateUsername,
} from "./friends";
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

function uidOf(req: CallableRequest): string {
  if (!req.auth) throw new HttpsError("unauthenticated", "Sign in first");
  return req.auth.uid;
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
  const uid = uidOf(req);
  const v = validateUsername(req.data?.username);
  if (!v.ok) throw new HttpsError("invalid-argument", usernameMessage(v.reason));
  const displayName = cleanDisplayName(req.data?.displayName);
  const res = await db().runTransaction(async (tx) => {
    const [nameSnap, profSnap] = await Promise.all([tx.get(nameRef(v.lower)), tx.get(profileRef(uid))]);
    const rate = await readRate(tx, uid);
    if (nameSnap.exists && nameSnap.data()!.uid !== uid) throw new HttpsError("already-exists", "Username taken");
    const old = profileOf(profSnap);
    if (old && old.username === v.name && old.displayName === displayName) return { changed: false };
    if (old && old.usernameLower !== v.lower) {
      useRate(tx, uid, rate, "rename");
      tx.delete(nameRef(old.usernameLower));
    }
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
export const searchUsers = onCall(async (req) => {
  const uid = uidOf(req);
  const q = searchPrefix(req.data?.q);
  if (!q) throw new HttpsError("invalid-argument", "Type at least 3 letters of a username");
  await takeRate(uid, "search");
  const snap = await db().collection("publicProfiles").where("usernameLower", ">=", q)
    .where("usernameLower", "<", q + "\uf8ff").orderBy("usernameLower").limit(SEARCH_SCAN).get();
  const cands = snap.docs.filter((d) => d.id !== uid);
  if (!cands.length) return { results: [] };
  const refs = cands.flatMap((d) => [blockRef(uid, d.id), blockRef(d.id, uid), friendRef(uid, d.id), reqRef(uid, d.id)]);
  const got = await db().getAll(...refs);
  const results: Array<{ username: string; displayName: string; relation: Relation }> = [];
  cands.forEach((d, i) => {
    const [iBlocked, theyBlocked, friend, request] = got.slice(i * 4, i * 4 + 4);
    if (iBlocked.exists || theyBlocked.exists || results.length >= SEARCH_RESULTS) return;
    const p = d.data() as Profile;
    const relation: Relation = friend.exists ? "friend"
      : request.exists ? (request.data()!.direction === "in" ? "incoming" : "outgoing") : "none";
    results.push({ username: p.username, displayName: p.displayName ?? "", relation });
  });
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
  const me = uidOf(req);
  const them = otherUid(await resolveUsername(req.data?.username), me);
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
  const me = uidOf(req);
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
  const me = uidOf(req);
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
  const me = uidOf(req);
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
  const me = uidOf(req);
  const them = otherUid(req.data?.uid ?? await resolveUsername(req.data?.username), me);
  await db().runTransaction(async (tx) => {
    const pt = profileOf(await tx.get(profileRef(them)));
    deleteBetween(tx, me, them);
    tx.set(blockRef(me, them), { uid: them, username: pt?.username ?? "", createdAt: FieldValue.serverTimestamp() });
  });
  return { ok: true };
});

export const unblockUser = onCall(async (req) => {
  const me = uidOf(req);
  const them = otherUid(req.data?.uid, me);
  await blockRef(me, them).delete();
  return { ok: true };
});

/**
 * Invite a friend into a lobby room you sit in. One live invite per pair
 * (re-inviting replaces it); expires after 10 min. Sends a push if the friend
 * has a token; the in-app toast listens to invites/{id} where to == uid.
 */
export const inviteFriend = onCall(async (req) => {
  const me = uidOf(req);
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
  const me = uidOf(req);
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
  const [friends, reqs, blockedMe, invFrom, invTo, prof] = await Promise.all([
    me.collection("friends").get(), me.collection("requests").get(),
    // Needs the blocks.uid COLLECTION_GROUP index (firestore.indexes.json). If it
    // isn't built yet, still delete everything else rather than fail the request.
    db().collectionGroup("blocks").where("uid", "==", uid).get().catch((e) => {
      logger.error("deleteFriendData: blocks-on-me query failed (index?)", { error: String(e) });
      return { docs: [] as FirebaseFirestore.QueryDocumentSnapshot[] };
    }),
    db().collection("invites").where("from", "==", uid).get(),
    db().collection("invites").where("to", "==", uid).get(),
    profileRef(uid).get(),
  ]);
  const w = db().bulkWriter();
  for (const d of friends.docs) w.delete(friendRef(d.id, uid));
  for (const d of reqs.docs) w.delete(reqRef(d.id, uid));
  for (const d of blockedMe.docs) w.delete(d.ref);
  for (const d of [...invFrom.docs, ...invTo.docs]) w.delete(d.ref);
  const lower = profileOf(prof)?.usernameLower;
  if (lower) {
    const n = await nameRef(lower).get();
    if (n.data()?.uid === uid) w.delete(nameRef(lower));
  }
  w.delete(profileRef(uid));
  w.delete(rateRef(uid));
  await w.close();
  await db().recursiveDelete(me);
  return { friends: friends.size, requests: reqs.size };
}
