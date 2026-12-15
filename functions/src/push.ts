/**
 * "Your turn" push notifications (FCM). Pure helpers (no Firebase imports),
 * unit-tested in test/push.test.ts; index.ts wires them to Admin SDK.
 *
 * Tokens live in pushTokens/{uid} (server-only: the catch-all rule denies
 * client reads/writes). Push goes out after the room transaction commits.
 */
import type { MatchState } from "./engine";

export const TURN_CHANNEL_ID = "marge_online_turns";
export const MAX_TOKENS_PER_USER = 5;
/** A turn lasts 60 s; a push that arrives much later is stale, so FCM drops it. */
export const TURN_PUSH_TTL_MS = 90_000;

export interface TurnSnap { seat: number; setNumber: number; rollNumber: number }

export interface TurnPush { uid: string; seat: number; roomId: string; code: string }

export function turnSnap(m: MatchState | null | undefined): TurnSnap | null {
  const t = m?.status === "playing" ? m.turn : null;
  return t ? { seat: t.seat, setNumber: t.setNumber, rollNumber: t.rollNumber } : null;
}

/**
 * Who (if anyone) should get "Your turn" after a match mutation.
 * - `before`: the turn before the action (null at match start).
 * - `after`: the committed match (bots already run).
 * - `actorUid`: the player who called the function; null for the
 *   sweepRooms timeout autoplay.
 * - `played`: the mutation was a roll/bank/autoplay (not a leave or delete).
 * The turn "passed" when the seat changed, or a play brought it all the way
 * back to the same seat as a fresh set (e.g. everyone else is a bot). A
 * scoring bank that keeps the seat (set 2+) is not a pass, and neither is a
 * leave that leaves the current turn untouched. Never bots, never the actor,
 * never an eliminated seat or a seat without a uid.
 */
export function turnPushRecipient(before: TurnSnap | null, after: MatchState,
  actorUid: string | null, roomId: string, code: unknown, played = true): TurnPush | null {
  const now = turnSnap(after);
  if (!now) return null;
  const freshSet = now.setNumber === 1 && now.rollNumber === 0;
  const beforeFresh = !!before && before.setNumber === 1 && before.rollNumber === 0;
  const passed = !before || before.seat !== now.seat || (freshSet && (played || !beforeFresh));
  if (!passed) return null;
  const s = after.seats[now.seat];
  if (!s || s.eliminated || !s.uid || (s.kind !== "host" && s.kind !== "human")) return null;
  if (actorUid && s.uid === actorUid) return null;
  return { uid: s.uid, seat: now.seat, roomId, code: typeof code === "string" ? code : "" };
}

export function turnPushText(code: string): { title: string; body: string } {
  return {
    title: code ? `Your turn in Marge (room ${code})` : "Your turn in Marge",
    body: "Tap to jump back to the table. You have 60 seconds to roll.",
  };
}

/** FCM multicast message for one recipient's tokens. */
export function turnPushMessage(p: TurnPush, tokens: string[]) {
  const { title, body } = turnPushText(p.code);
  return {
    tokens,
    notification: { title, body },
    data: { type: "turn", roomId: p.roomId, code: p.code },
    android: {
      priority: "high" as const,
      ttl: TURN_PUSH_TTL_MS,
      collapseKey: `turn-${p.roomId}`,
      notification: { channelId: TURN_CHANNEL_ID, tag: `turn-${p.roomId}` },
    },
  };
}

/** Token is gone for good: remove it from pushTokens/{uid}. */
const DEAD_TOKEN_CODES = new Set([
  "messaging/registration-token-not-registered",
  "messaging/invalid-registration-token",
]);

export interface SendResult { success: boolean; error?: { code?: string; message?: string } }

export function deadTokens(tokens: string[], responses: SendResult[]): string[] {
  return tokens.filter((_, i) => {
    const r = responses[i];
    if (!r || r.success || !r.error?.code) return false;
    if (DEAD_TOKEN_CODES.has(r.error.code)) return true;
    // FCM v1 reports a malformed token as invalid-argument; only prune when it blames the token.
    return r.error.code === "messaging/invalid-argument" && /registration token/i.test(r.error.message ?? "");
  });
}

/** New token list: newest first, deduped, `replaces` dropped, capped. */
export function mergeTokens(existing: unknown, token: string, replaces?: unknown): string[] {
  const old = Array.isArray(existing) ? existing.filter((t): t is string => typeof t === "string") : [];
  return [token, ...old.filter((t) => t !== token && t !== replaces)].slice(0, MAX_TOKENS_PER_USER);
}

export function validToken(t: unknown): t is string {
  return typeof t === "string" && t.length >= 20 && t.length <= 4096 && !/\s/.test(t);
}

/** FCM message shape shared by turn and invite pushes. */
export type PushMessage = ReturnType<typeof turnPushMessage> | ReturnType<typeof invitePushMessage>;

export interface PushDeps {
  getTokens(uid: string): Promise<string[]>;
  send(msg: PushMessage): Promise<{ responses: SendResult[] }>;
  removeTokens(uid: string, dead: string[]): Promise<void>;
  log?(msg: string, extra?: Record<string, unknown>): void;
}

/** Send one push to every token of `uid`; prune dead tokens. Never throws (a push must not fail a move). */
async function sendToUser(uid: string, build: (tokens: string[]) => PushMessage, deps: PushDeps,
  label: string, ctx: Record<string, unknown>): Promise<{ sent: number; pruned: number }> {
  try {
    const tokens = await deps.getTokens(uid);
    if (!tokens.length) return { sent: 0, pruned: 0 };
    const res = await deps.send(build(tokens));
    const dead = deadTokens(tokens, res.responses);
    if (dead.length) await deps.removeTokens(uid, dead);
    const sent = res.responses.filter((r) => r.success).length;
    const failed = res.responses.filter((r) => !r.success);
    const errors = [...new Set(failed.map((r) => r.error?.code ?? "unknown"))];
    // FCM error text (never the token itself) tells a bad token from a bad payload.
    const details = [...new Set(failed.map((r) => String(r.error?.message ?? "").replace(/[A-Za-z0-9_:-]{40,}/g, "<redacted>").slice(0, 160)))];
    deps.log?.(label, { ...ctx, tokens: tokens.length, sent, pruned: dead.length, errors, details });
    return { sent, pruned: dead.length };
  } catch (e) {
    deps.log?.(`${label} failed`, { ...ctx, error: String((e as Error)?.message ?? e) });
    return { sent: 0, pruned: 0 };
  }
}

/** Send one turn push; prune dead tokens. Never throws (a push must not fail a move). */
export async function sendTurnPush(p: TurnPush | null, deps: PushDeps): Promise<{ sent: number; pruned: number }> {
  if (!p) return { sent: 0, pruned: 0 };
  return sendToUser(p.uid, (tokens) => turnPushMessage(p, tokens), deps, "turn push", { roomId: p.roomId, seat: p.seat });
}

// ---------- friend invites ----------

export const INVITE_CHANNEL_ID = "marge_online_invites";
/** Invites expire after 10 min; FCM drops a push older than that. */
export const INVITE_PUSH_TTL_MS = 10 * 60_000;

export interface InvitePush { uid: string; inviteId: string; roomId: string; code: string; fromName: string }

export function invitePushText(fromName: string, code: string): { title: string; body: string } {
  const who = fromName.trim() || "A friend";
  return {
    title: `${who} invited you to Marge`,
    body: code ? `Tap to join room ${code}. The invite expires in 10 minutes.` : "Tap to join. The invite expires in 10 minutes.",
  };
}

export function invitePushMessage(p: InvitePush, tokens: string[]) {
  const { title, body } = invitePushText(p.fromName, p.code);
  return {
    tokens,
    notification: { title, body },
    data: { type: "invite", inviteId: p.inviteId, roomId: p.roomId, code: p.code },
    android: {
      priority: "high" as const,
      ttl: INVITE_PUSH_TTL_MS,
      collapseKey: `invite-${p.inviteId}`,
      notification: { channelId: INVITE_CHANNEL_ID, tag: `invite-${p.inviteId}` },
    },
  };
}

export async function sendInvitePush(p: InvitePush | null, deps: PushDeps): Promise<{ sent: number; pruned: number }> {
  if (!p) return { sent: 0, pruned: 0 };
  return sendToUser(p.uid, (tokens) => invitePushMessage(p, tokens), deps, "invite push", { inviteId: p.inviteId, roomId: p.roomId });
}
