/**
 * Friends by username — pure helpers (no Firebase imports), unit-tested in
 * test/friends.test.ts. Callables live in ./friendsApi.ts.
 * The Dart client mirrors these lists in lib/online/username_rules.dart; a Dart
 * test parses this file so the two can't drift.
 */

export const USERNAME_MIN = 3;
export const USERNAME_MAX = 16;
export const SEARCH_MIN = 3;
export const SEARCH_RESULTS = 10;
/** How many prefix matches to read before dropping self/blocked (then cap to SEARCH_RESULTS). */
export const SEARCH_SCAN = 25;
export const INVITE_TTL_MS = 10 * 60_000;

// BEGIN RESERVED_USERNAMES
export const RESERVED_USERNAMES = [
  "admin", "administrator", "marge", "margeofficial", "marge_official", "margesupport", "marge_support",
  "margeteam", "marge_team", "moderator", "mod", "support", "help", "helpdesk", "staff", "official",
  "system", "root", "null", "undefined", "everyone", "bot", "owner", "developer", "dev", "security",
  "player", "host", "guest", "anonymous", "deleted", "left_player", "you", "me",
];
// END RESERVED_USERNAMES

// BEGIN RESERVED_PREFIXES
export const RESERVED_PREFIXES = ["admin", "moderator", "marge_", "official_", "support_"];
// END RESERVED_PREFIXES

/**
 * Checked as substrings after leet-folding (0→o, 1→i, 3→e, 4→a, 5→s, 7→t, 8→b)
 * and dropping underscores. Kept to unambiguous slurs/profanity so normal
 * names (e.g. "dickens", "cocktail") are not caught ("scunthorpe" still is).
 */
// BEGIN BLOCKED_SUBSTRINGS
export const BLOCKED_SUBSTRINGS = [
  "fuck", "shit", "cunt", "nigger", "nigga", "faggot", "bitch", "whore", "slut", "rapist",
  "hitler", "nazi", "kike", "chink", "retard", "pedo", "molest", "kkk", "porn",
];
// END BLOCKED_SUBSTRINGS

export type UsernameCheck =
  | { ok: true; name: string; lower: string }
  | { ok: false; reason: "length" | "chars" | "reserved" | "offensive" };

const LEET: Record<string, string> = { "0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "8": "b" };

export function foldForFilter(lower: string): string {
  return lower.replace(/_/g, "").replace(/[0-9]/g, (d) => LEET[d] ?? d);
}

/** 3–16 chars, letters/digits/underscore, not reserved/offensive. Case kept for display, unique by lowercase. */
export function validateUsername(raw: unknown): UsernameCheck {
  const name = typeof raw === "string" ? raw.trim() : "";
  if (name.length < USERNAME_MIN || name.length > USERNAME_MAX) return { ok: false, reason: "length" };
  if (!/^[A-Za-z0-9_]+$/.test(name)) return { ok: false, reason: "chars" };
  const lower = name.toLowerCase();
  if (RESERVED_USERNAMES.includes(lower) || RESERVED_PREFIXES.some((p) => lower.startsWith(p))) {
    return { ok: false, reason: "reserved" };
  }
  const folded = foldForFilter(lower);
  if (BLOCKED_SUBSTRINGS.some((w) => folded.includes(w) || lower.includes(w))) return { ok: false, reason: "offensive" };
  return { ok: true, name, lower };
}

export function usernameMessage(reason: string): string {
  switch (reason) {
    case "length": return `Username must be ${USERNAME_MIN}-${USERNAME_MAX} characters`;
    case "chars": return "Username: letters, numbers and _ only";
    default: return "Username not allowed";
  }
}

/** Search text → lowercase prefix, or null when too short / has characters a username can't have. */
export function searchPrefix(raw: unknown): string | null {
  const q = typeof raw === "string" ? raw.trim().toLowerCase() : "";
  if (q.length < SEARCH_MIN || q.length > USERNAME_MAX || !/^[a-z0-9_]+$/.test(q)) return null;
  return q;
}

/** Display name shown next to a username (same 20-char cap as seat labels); empty = none. */
export function cleanDisplayName(raw: unknown): string {
  return typeof raw === "string" ? raw.trim().replace(/\s+/g, " ").slice(0, 20) : "";
}

// No per-account "claim" kind: an account makes exactly one first claim (later
// changes are renames), so a per-account limit could never trigger (Tester L5).
// First claims are limited per IP instead (IP_LIMITS.claim).
export type RateKind = "request" | "invite" | "search" | "rename";
export const RATE_LIMITS: Record<RateKind, { max: number; windowMs: number }> = {
  request: { max: 20, windowMs: 60 * 60_000 },
  invite: { max: 30, windowMs: 60 * 60_000 },
  search: { max: 60, windowMs: 10 * 60_000 },
  rename: { max: 5, windowMs: 24 * 60 * 60_000 },
};

/**
 * Scripted anonymous accounts can mint unlimited uids, so search, friend
 * requests and first-time username claims also have per-IP and global
 * fixed-window buckets (ipRateLimits/*). Per-IP is generous because mobile
 * carriers share IPs (CGNAT).
 *
 * The global bucket is soft/hard (Tester N1): above `globalSoft` calls are
 * still allowed but logged (FRIENDS_GLOBAL_SOFT_CAP) so one script can't lock
 * everyone out of search; only `globalHard` (10x) rejects. The per-IP check
 * runs first, and a call rejected per-IP never counts against the global bucket.
 */
export type IpKind = "search" | "request" | "claim";
export const IP_LIMITS: Record<IpKind, { perIp: number; globalSoft: number; globalHard: number; windowMs: number }> = {
  search: { perIp: 300, globalSoft: 20_000, globalHard: 200_000, windowMs: 10 * 60_000 },
  request: { perIp: 100, globalSoft: 5_000, globalHard: 50_000, windowMs: 60 * 60_000 },
  claim: { perIp: 30, globalSoft: 2_000, globalHard: 20_000, windowMs: 60 * 60_000 },
};

export type IpDecision =
  | { ok: false; scope: "ip" | "global" }
  | { ok: true; ipNext: number; gNext: number; crossedSoft: boolean };
/**
 * Per-IP first: if the IP bucket is full, reject without touching the global
 * count. Otherwise the global bucket rejects only at the hard cap;
 * `crossedSoft` is true exactly once per window (the call that passes the soft cap).
 */
export function ipLimitDecision(ipCount: unknown, gCount: unknown, kind: IpKind): IpDecision {
  const { perIp, globalSoft, globalHard } = IP_LIMITS[kind];
  const ipNext = bucketTake(ipCount, perIp);
  if (ipNext === null) return { ok: false, scope: "ip" };
  const gNext = bucketTake(gCount, globalHard);
  if (gNext === null) return { ok: false, scope: "global" };
  return { ok: true, ipNext, gNext, crossedSoft: gNext === globalSoft + 1 };
}

/**
 * The caller's IP for per-IP limits (Tester M1b). Google's front end in front
 * of Cloud Functions v2 / Cloud Run APPENDS the address it actually received
 * the connection from to any X-Forwarded-For the client sent, so only the
 * RIGHTMOST entry is trustworthy; everything to its left is client-supplied
 * and can be spoofed to get a fresh bucket on every call. Fallbacks:
 * Express's req.ip, then the socket address.
 */
export function clientIpFrom(xff: string | string[] | undefined, ip?: string, sock?: string): string {
  const raw = Array.isArray(xff) ? xff.join(",") : xff ?? "";
  const hops = raw.split(",").map((h) => h.trim()).filter(Boolean);
  return hops[hops.length - 1] || ip || sock || "unknown";
}

/** Run `fn`; on failure wait `backoffMs` and try again, up to `attempts` tries total. */
export async function withRetry<T>(
  fn: () => Promise<T>, attempts = 2, backoffMs = 500,
  sleep: (ms: number) => Promise<void> = (ms) => new Promise((r) => setTimeout(r, ms)),
): Promise<T> {
  let last: unknown;
  for (let i = 0; i < attempts; i++) {
    try { return await fn(); } catch (e) { last = e; if (i < attempts - 1) await sleep(backoffMs * (i + 1)); }
  }
  throw last;
}

export const bucketOf = (now: number, windowMs: number) => Math.floor(now / windowMs);

/** Fixed-window counter: next count, or null when the bucket is full. */
export function bucketTake(count: unknown, max: number): number | null {
  const c = typeof count === "number" && count >= 0 ? count : 0;
  return c >= max ? null : c + 1;
}

/** Released usernames are held for their former owner for 30 days. */
export const USERNAME_COOLDOWN_MS = 30 * 24 * 60 * 60_000;

export type Tombstone = { uid?: unknown; availableAtMs?: unknown };
/** Someone else may take a released name only after the cooldown (or if there is no tombstone). */
export function tombstoneBlocks(t: Tombstone | null | undefined, uid: string, now: number): boolean {
  if (!t || t.uid === uid) return false;
  return typeof t.availableAtMs === "number" && t.availableAtMs > now;
}

export type AppCheckMode = "off" | "monitor" | "enforce";
/** FRIENDS_APP_CHECK=off|monitor|enforce (default monitor: log only, never reject). */
export function appCheckMode(env: string | undefined): AppCheckMode {
  const v = (env ?? "").trim().toLowerCase();
  return v === "off" || v === "enforce" ? v : "monitor";
}

/**
 * Sliding-window limiter over stored millisecond stamps.
 * Returns the stamps to store (old ones dropped, `now` appended) or null when over the limit.
 */
export function rateTake(stamps: unknown, kind: RateKind, now: number): number[] | null {
  const { max, windowMs } = RATE_LIMITS[kind];
  const live = (Array.isArray(stamps) ? stamps : []).filter((t): t is number => typeof t === "number" && t > now - windowMs);
  if (live.length >= max) return null;
  return [...live, now];
}

export const inviteId = (from: string, to: string) => `${from}_${to}`;

export function inviteLive(expiresAtMs: number | null | undefined, now: number): boolean {
  return typeof expiresAtMs === "number" && expiresAtMs > now;
}

export type Relation = "none" | "friend" | "outgoing" | "incoming";

/**
 * L7: a deleted account's already-issued ID token stays cryptographically valid
 * for up to ~1 h (callable auth verifies the signature without checkRevoked).
 * deleteOnlineData records deletedAccounts/{uid}; every signed-in callable
 * rejects tokens for a deleted uid issued at or before the deletion.
 */
export const DELETED_ACCOUNT_TTL_MS = 2 * 60 * 60_000;

export function deletedAccountBlocks(deletedAtMs: unknown, authTimeSec: unknown): boolean {
  if (typeof deletedAtMs !== "number") return false;
  // auth_time is in seconds; a token whose sign-in is after the deletion can't
  // exist for a deleted uid, but be lenient on the boundary (same second).
  if (typeof authTimeSec === "number" && authTimeSec * 1000 > deletedAtMs + 1000) return false;
  return true;
}
