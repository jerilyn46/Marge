/**
 * Marge invite-room multiplayer — Cloud Functions (callable, v2).
 * Server is authoritative for deck/dice, ante, pot and payouts.
 * Rules live in ./engine.ts (port of lib/engine). See docs/multiplayer-invite-mvp.md.
 */
import { initializeApp } from "firebase-admin/app";
import { FieldValue, getFirestore, Timestamp, Transaction } from "firebase-admin/firestore";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { randomInt } from "node:crypto";
import {
  autoPlayTimedOut, bank, BOT_START_BANK, dropSeat, MatchState, newMatch, roll, Rng, RuleError, runBots, SeatState,
  settlePot,
} from "./engine";
import { mergeTokens, sendTurnPush, TurnPush, turnPushRecipient, TurnSnap, turnSnap, validToken } from "./push";
import { pushDeps, pushTokens } from "./pushWiring";
import { deleteFriendDataOrRecord, retryCleanupFailures, sweepExpiredInvites, sweepFriendsExpiry, takeInvite } from "./friendsApi";
export * from "./friendsApi";
import { ABANDONED_RETENTION_MS, cleanRoomCode, FINISHED_RETENTION_MS, scrubRoom, settleFinishedPot, sweepAction } from "./rooms";
import { logger } from "firebase-functions";
import { HttpsError, onCall, CallableRequest } from "firebase-functions/v2/https";
import { markAccountDeleted, uidOfChecked } from "./authGuard";

initializeApp();
const db = getFirestore();
db.settings({ ignoreUndefinedProperties: true });

const STARTING_GEMS = 100;
const MAX_CLIENT_CLAIM = 5000; // MVP cap on first-auth seed (honesty risk)
const CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // no 0/O/1/I



function seatLabel(name: unknown, uid: string): string {
  const n = typeof name === "string" ? name.trim().slice(0, 20) : "";
  return n || `Player ${uid.slice(0, 4).toUpperCase()}`;
}

function newCode(): string {
  let s = "";
  for (let i = 0; i < 6; i++) s += CODE_ALPHABET[Math.floor(Math.random() * CODE_ALPHABET.length)];
  return s;
}

/** Seed users/{uid} once from the client claim (clamped), then server-owned. */
async function ensureUser(tx: Transaction, uid: string, name: unknown, claim: unknown) {
  const ref = db.collection("users").doc(uid);
  const snap = await tx.get(ref);
  if (!snap.exists) {
    const c = typeof claim === "number" && claim >= 0 ? Math.min(Math.floor(claim), MAX_CLIENT_CLAIM) : STARTING_GEMS;
    tx.set(ref, {
      gems: c, seededFromClaim: c, displayName: seatLabel(name, uid),
      createdAt: FieldValue.serverTimestamp(),
    });
    return c;
  }
  tx.update(ref, { displayName: seatLabel(name, uid) });
  return (snap.data()!.gems as number) ?? 0;
}

export const createRoom = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  const { seatCount = 4, botCount = 0, ante = 10, displayName, clientGemClaim } = req.data ?? {};
  if (seatCount < 2 || seatCount > 8 || botCount < 0 || botCount >= seatCount) {
    throw new HttpsError("invalid-argument", "Bad seat/bot counts");
  }
  const roomRef = db.collection("rooms").doc();
  // TODO: retry on code collision against roomCodes/{code}.
  const code = newCode();
  await db.runTransaction(async (tx) => {
    const codeRef = db.collection("roomCodes").doc(code);
    if ((await tx.get(codeRef)).exists) throw new HttpsError("aborted", "Code collision, retry");
    const gems = await ensureUser(tx, uid, displayName, clientGemClaim);
    if (gems < ante) throw new HttpsError("failed-precondition", "Not enough online gems");
    const seats = Array.from({ length: seatCount }, (_, i) => {
      if (i === 0) return { index: 0, kind: "host", uid, displayName: seatLabel(displayName, uid), connected: true };
      // Bots only in leftover seats the host configured (last botCount seats).
      if (i >= seatCount - botCount) return { index: i, kind: "bot", displayName: `Bot ${i}`, connected: true };
      return { index: i, kind: "open" };
    });
    tx.set(codeRef, { roomId: roomRef.id, createdAt: FieldValue.serverTimestamp() });
    tx.set(roomRef, {
      code, hostUid: uid, status: "lobby", ante, pot: 0, seats, memberUids: [uid],
      version: 0, createdAt: FieldValue.serverTimestamp(), lastActivity: FieldValue.serverTimestamp(),
    });
  });
  return { roomId: roomRef.id, code };
});

/** Seat `uid` in a lobby room (shared by joinRoom and acceptInvite). Rejoin is a no-op. */
async function joinTx(tx: Transaction, roomId: string, uid: string, displayName: unknown, claim: unknown) {
  const ref = db.collection("rooms").doc(roomId);
  const room = (await tx.get(ref)).data();
  if (!room || room.status !== "lobby") throw new HttpsError("failed-precondition", "Room not open");
  const gems = await ensureUser(tx, uid, displayName, claim);
  if (gems < room.ante) throw new HttpsError("failed-precondition", "Not enough online gems");
  const seats = room.seats as Array<Record<string, unknown>>;
  if (seats.some((s) => s.uid === uid)) return; // rejoin
  const open = seats.find((s) => s.kind === "open");
  if (!open) throw new HttpsError("resource-exhausted", "Room full");
  Object.assign(open, { kind: "human", uid, displayName: seatLabel(displayName, uid), connected: true });
  tx.update(ref, { seats, memberUids: FieldValue.arrayUnion(uid), version: FieldValue.increment(1),
    lastActivity: FieldValue.serverTimestamp() });
}

export const joinRoom = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  const code = cleanRoomCode(req.data?.code);
  if (!code) throw new HttpsError("not-found", "No room with that code"); // blank/whitespace: not internal
  const codeSnap = await db.collection("roomCodes").doc(code).get();
  if (!codeSnap.exists) throw new HttpsError("not-found", "No room with that code");
  const roomId = codeSnap.data()!.roomId as string;
  await db.runTransaction((tx) => joinTx(tx, roomId, uid, req.data?.displayName, req.data?.clientGemClaim));
  return { roomId };
});

/** Friend invite → seat in the inviter's lobby (same checks as joinRoom); the invite is used up. */
export const acceptInvite = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  const roomId = await db.runTransaction(async (tx) => {
    const inv = await takeInvite(tx, req.data?.inviteId, uid);
    await joinTx(tx, inv.roomId, uid, req.data?.displayName, req.data?.clientGemClaim);
    tx.delete(inv.ref);
    return inv.roomId;
  });
  return { roomId };
});

const TURN_TIMEOUT_MS = 60_000;
const LOBBY_IDLE_MS = 30 * 60_000;
const rng: Rng = () => randomInt(0, 1_000_000) / 1_000_000;

type Seat = Record<string, any>;

function asRuleError(e: unknown): never {
  if (e instanceof RuleError) throw new HttpsError("failed-precondition", e.message);
  throw e;
}

/** Return each human seat's table bank to users/{uid}.gems (escrow release). */
function settle(tx: Transaction, m: MatchState) {
  for (const s of m.seats) {
    if (s.uid && (s.kind === "host" || s.kind === "human")) {
      tx.set(db.collection("users").doc(s.uid), { gems: FieldValue.increment(s.bank), escrowRoom: null }, { merge: true });
      s.bank = 0;
    }
  }
}

/** Who acted and what the turn was before, so commitMatch can pick a "Your turn" push. */
interface TurnCtx { before: TurnSnap | null; actorUid: string | null; played?: boolean }

/**
 * Shared write after any match mutation: bots, pot settle + escrow release on
 * finish, version bump. `extra` = other top-level fields written in the same update.
 * With `turn` given, returns the "Your turn" push to send once the transaction
 * commits (never sent from inside it: transactions can retry).
 */
function commitMatch(tx: Transaction, ref: FirebaseFirestore.DocumentReference, m: MatchState,
  extra: Record<string, unknown> = {}, turn?: TurnCtx, room?: Record<string, any>): TurnPush | null {
  runBots(m, rng);
  const finished = m.status === "finished";
  if (finished) settleFinishedPot(m); // leftover pot back to seats still in; conserves gems
  const display = JSON.parse(JSON.stringify(m)) as MatchState; // banks before settle
  if (finished) settle(tx, m);
  tx.update(ref, {
    ...extra,
    match: display, pot: display.pot, turnSeat: display.turn?.seat ?? null,
    status: finished ? "finished" : "playing", version: FieldValue.increment(1),
    turnDeadline: finished ? null : Date.now() + TURN_TIMEOUT_MS,
    lastActivity: FieldValue.serverTimestamp(),
  });
  return turn ? turnPushRecipient(turn.before, display, turn.actorUid, ref.id, room?.code, turn.played ?? true) : null;
}

const notifyTurn = (p: TurnPush | null) => sendTurnPush(p, pushDeps);

async function withRoom<T>(roomId: string, fn: (tx: Transaction, ref: FirebaseFirestore.DocumentReference, room: Record<string, any>) => Promise<T>) {
  return db.runTransaction(async (tx) => {
    const ref = db.collection("rooms").doc(String(roomId));
    const snap = await tx.get(ref);
    if (!snap.exists) throw new HttpsError("not-found", "Room not found");
    return fn(tx, ref, snap.data()!);
  });
}

function mySeat(room: Record<string, any>, uid: string): number {
  const m = room.match as MatchState | undefined;
  const seats: Seat[] = m?.seats ?? room.seats;
  const i = seats.findIndex((s) => s.uid === uid);
  if (i < 0) throw new HttpsError("permission-denied", "Not seated in this room");
  return i;
}

function checkVersion(room: Record<string, any>, expected: unknown) {
  if (typeof expected === "number" && expected !== room.version) {
    throw new HttpsError("aborted", "Stale state — refresh and retry");
  }
}

export const leaveRoom = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  const push = await withRoom(req.data?.roomId, async (tx, ref, room): Promise<TurnPush | null> => {
    const i = mySeat(room, uid);
    if (room.status === "lobby") {
      if (room.hostUid === uid) {
        tx.update(ref, { status: "abandoned", lastActivity: FieldValue.serverTimestamp() });
        tx.delete(db.collection("roomCodes").doc(room.code));
        return null;
      }
      const seats = room.seats as Seat[];
      seats[i] = { index: i, kind: "open" };
      tx.update(ref, { seats, memberUids: FieldValue.arrayRemove(uid), version: FieldValue.increment(1) });
      return null;
    }
    if (room.status === "playing") {
      const m = room.match as MatchState;
      const before = turnSnap(m);
      const s = m.seats[i];
      if (!s.eliminated) {
        // Leaving keeps your current table bank; you're out of this match.
        const carried = s.bank;
        tx.set(db.collection("users").doc(uid), { gems: FieldValue.increment(carried), escrowRoom: null }, { merge: true });
        s.bank = 0;
        dropSeat(m, i, carried); // result screen shows start → carried · left
      }
      return commitMatch(tx, ref, m, {}, { before, actorUid: uid, played: false }, room);
    }
    return null;
  });
  await notifyTurn(push);
  return { ok: true };
});

/** Host heartbeat while waiting in the lobby: bumps lastActivity so the 30-min idle sweep keeps the code alive. */
export const keepLobby = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  await withRoom(req.data?.roomId, async (tx, ref, room) => {
    if (room.hostUid !== uid) throw new HttpsError("permission-denied", "Host only");
    if (room.status !== "lobby") throw new HttpsError("failed-precondition", "Room not open");
    tx.update(ref, { lastActivity: FieldValue.serverTimestamp() });
  });
  return { ok: true };
});

export const startMatch = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  const push = await withRoom(req.data?.roomId, async (tx, ref, room) => {
    if (room.hostUid !== uid) throw new HttpsError("permission-denied", "Host only");
    if (room.status !== "lobby") throw new HttpsError("failed-precondition", "Already started");
    const lobby = room.seats as Seat[];
    const filled = lobby.filter((s) => s.kind !== "open");
    if (filled.length < 2) throw new HttpsError("failed-precondition", "Need at least 2 players");
    const humans = filled.filter((s) => s.uid);
    const userSnaps = await Promise.all(humans.map((s) => tx.get(db.collection("users").doc(s.uid))));
    const banks = new Map<string, number>();
    userSnaps.forEach((u, k) => {
      const gems = (u.data()?.gems as number) ?? 0;
      if (gems < room.ante) throw new HttpsError("failed-precondition", `${humans[k].displayName} lacks the ante`);
      if (u.data()?.escrowRoom) throw new HttpsError("failed-precondition", `${humans[k].displayName} is in another match`);
      banks.set(humans[k].uid, gems);
    });
    // Escrow: whole online balance moves to the table, returned on settle.
    for (const [u] of banks) tx.update(db.collection("users").doc(u), { gems: 0, escrowRoom: ref.id });
    // Open seats stay empty — never auto-filled with bots.
    const seats: SeatState[] = lobby.map((s, i) => ({
      index: i, kind: s.kind, uid: s.uid ?? null, displayName: s.displayName ?? null, connected: s.connected ?? false,
      bank: s.kind === "bot" ? BOT_START_BANK : s.uid ? banks.get(s.uid)! : 0, eliminated: false,
    }) as SeatState);
    const m = newMatch(seats, room.ante);
    tx.delete(db.collection("roomCodes").doc(room.code));
    // room.code stays on the room doc (only roomCodes/{code} is freed), so pushes can name it.
    return commitMatch(tx, ref, m, {}, { before: null, actorUid: uid }, room);
  });
  await notifyTurn(push);
  return { ok: true };
});

async function act(req: CallableRequest, fn: (m: MatchState, seat: number) => void) {
  const uid = await uidOfChecked(req);
  const push = await withRoom(req.data?.roomId, async (tx, ref, room) => {
    if (room.status !== "playing") throw new HttpsError("failed-precondition", "Match not running");
    checkVersion(room, req.data?.expectedVersion);
    const m = room.match as MatchState;
    const seat = mySeat(room, uid);
    const before = turnSnap(m);
    try { fn(m, seat); } catch (e) { asRuleError(e); }
    return commitMatch(tx, ref, m, {}, { before, actorUid: uid }, room);
  });
  await notifyTurn(push);
  return { ok: true };
}

/** Roll; optional `keep` = indexes held (ignored on first roll of a set). Server rolls. */
export const submitRoll = onCall((req) => act(req, (m, seat) => {
  const keep: number[] = Array.isArray(req.data?.keep) ? req.data.keep : [];
  roll(m, seat, [0, 1, 2].map((i) => keep.includes(i)), rng);
}));

/** Bank the current scoring hand (resolveTurn runs inside the engine). */
export const submitKeep = onCall((req) => act(req, (m, seat) => bank(m, seat)));

/** Host ends the match early: everyone keeps their table bank. */
export const endMatch = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  await withRoom(req.data?.roomId, async (tx, ref, room) => {
    if (room.hostUid !== uid) throw new HttpsError("permission-denied", "Host only");
    if (room.status !== "playing") return;
    const m = room.match as MatchState;
    m.status = "finished";
    m.turn = null;
    // Fresh line: don't carry the last turn's whiff/score into the result.
    m.lastPayout = { message: `${m.seats[mySeat(room, uid)].displayName ?? "The host"} ended the match.`,
      kind: "none", amount: 0, seat: mySeat(room, uid), dice: [] };
    const best = m.seats.filter((s) => s.kind !== "open" && !s.eliminated).sort((a, b) => b.bank - a.bank)[0];
    m.winnerSeat = best?.index ?? null;
    commitMatch(tx, ref, m);
  });
  return { ok: true };
});

/**
 * Every minute: auto-play timed-out turns; abandon idle lobbies (code freed);
 * delete finished rooms after 24 h and abandoned rooms after 1 h (rooms.ts).
 * Each phase is isolated so one failing query (e.g. a missing index) can't
 * block the others. Needs the composite indexes in firestore.indexes.json.
 */
export const sweepRooms = onSchedule("every 1 minutes", async () => {
  const now = Date.now();
  const phase = async (name: string, q: FirebaseFirestore.Query, fn: (d: FirebaseFirestore.QueryDocumentSnapshot) => Promise<unknown>) => {
    try {
      const snap = await q.get();
      for (const d of snap.docs) await fn(d).catch((e) => logger.warn(`sweepRooms ${name} ${d.id}`, e));
    } catch (e) { logger.error(`sweepRooms ${name} query failed`, e); }
  };
  const rooms = db.collection("rooms");
  await phase("autoplay", rooms.where("status", "==", "playing").where("turnDeadline", "<", now).limit(50), async (d) => {
    const push = await withRoom(d.id, async (tx, ref, room) => {
      if (sweepAction(room, now, LOBBY_IDLE_MS) !== "autoplay") return null;
      const m = room.match as MatchState;
      const before = turnSnap(m);
      autoPlayTimedOut(m, rng);
      // actorUid null: the timed-out player did not act, so they can be told too.
      return commitMatch(tx, ref, m, {}, { before, actorUid: null }, room);
    });
    await notifyTurn(push);
  });
  await phase("abandon", rooms.where("status", "==", "lobby")
    .where("lastActivity", "<", Timestamp.fromMillis(now - LOBBY_IDLE_MS)).limit(100), (d) =>
    withRoom(d.id, async (tx, ref, room) => {
      if (sweepAction(room, now, LOBBY_IDLE_MS) !== "abandon") return;
      tx.update(ref, { status: "abandoned", lastActivity: FieldValue.serverTimestamp() });
      tx.delete(db.collection("roomCodes").doc(room.code));
    }));
  try {
    const n = await sweepExpiredInvites(now); // friend invites past expiresAt (TTL policy is the backstop)
    if (n) logger.info("sweepRooms expired invites", { n });
    const f = await sweepFriendsExpiry(now); // username tombstones past cooldown, old IP-limit buckets
    if (f) logger.info("sweepRooms expired friends docs", { n: f });
  } catch (e) { logger.error("sweepRooms invites failed", e); }
  try {
    const c = await retryCleanupFailures(); // queued friends cleanups from deleteOnlineData
    if (c) logger.info("sweepRooms retried friends cleanups", { n: c });
  } catch (e) { logger.error("FRIENDS_CLEANUP_FAILED: sweepRooms cleanupFailures query failed", e); }
  for (const [status, keepMs] of [["finished", FINISHED_RETENTION_MS], ["abandoned", ABANDONED_RETENTION_MS]] as const) {
    await phase(`delete-${status}`, rooms.where("status", "==", status)
      .where("lastActivity", "<", Timestamp.fromMillis(now - keepMs)).limit(200), (d) =>
      withRoom(d.id, async (tx, ref, room) => {
        if (sweepAction(room, now, LOBBY_IDLE_MS) !== "delete") return;
        tx.delete(ref);
      }));
  }
});

/** "Delete my online data" (required before online Play review). */
export const deleteOnlineData = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  const rooms = await db.collection("rooms").where("memberUids", "array-contains", uid).get();
  let roomsDeleted = 0;
  for (const doc of rooms.docs) {
    const push = await withRoom(doc.id, async (tx, ref, room): Promise<TurnPush | null> => {
      const plan = scrubRoom(room, uid);
      if (plan.wasPlaying && plan.match && !plan.deleteRoom) {
        // others keep playing (or it finishes + settles)
        return commitMatch(tx, ref, plan.match, plan.fields, { before: turnSnap(room.match), actorUid: uid, played: false }, room);
      }
      if (plan.freeCode && room.code) tx.delete(db.collection("roomCodes").doc(room.code));
      if (plan.deleteRoom) {
        // No member left. A running match still settles first so no one loses escrow.
        if (plan.wasPlaying && plan.match) {
          plan.match.status = "finished"; plan.match.turn = null;
          settlePot(plan.match); settle(tx, plan.match);
        }
        tx.delete(ref);
        roomsDeleted++;
        return null;
      }
      tx.update(ref, { ...plan.fields, ...(plan.match ? { match: plan.match } : {}),
        version: FieldValue.increment(1), lastActivity: FieldValue.serverTimestamp() });
      return null;
    });
    await notifyTurn(push);
  }
  await pushTokens(uid).delete();
  // A friends-cleanup failure must not stop the account deletion (rooms are
  // already scrubbed above; the Auth user is deleted below): one retry, then
  // cleanupFailures/{uid} + FRIENDS_CLEANUP_FAILED log, retried by sweepRooms.
  const friends = await deleteFriendDataOrRecord(uid);
  await db.collection("users").doc(uid).delete();
  await markAccountDeleted(uid); // deletedAccounts marker + revoke refresh tokens + delete Auth user (L7)
  return { ok: true, roomsScrubbed: rooms.size, roomsDeleted, friendsRemoved: friends.friends };
});

/**
 * Store this device's FCM token for "Your turn" pushes (pushTokens/{uid},
 * server-only). `replaces` = the previous token on refresh. Newest 5 kept.
 */
export const registerPushToken = onCall(async (req) => {
  const uid = await uidOfChecked(req);
  const token = req.data?.token;
  if (!validToken(token)) throw new HttpsError("invalid-argument", "Bad push token");
  const ref = pushTokens(uid);
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    tx.set(ref, { tokens: mergeTokens(snap.data()?.tokens, token, req.data?.replaces), updatedAt: FieldValue.serverTimestamp() });
  });
  return { ok: true };
});

