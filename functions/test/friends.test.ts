import assert from "node:assert/strict";
import { test } from "node:test";
import {
  appCheckMode, bucketOf, clientIpFrom, IP_LIMITS, ipLimitDecision, withRetry, bucketTake, cleanDisplayName, INVITE_TTL_MS, inviteId, inviteLive, RATE_LIMITS, rateTake, searchPrefix, tombstoneBlocks, USERNAME_COOLDOWN_MS, deletedAccountBlocks, DELETED_ACCOUNT_TTL_MS, usernameMessage, validateUsername,
} from "../src/friends";
import { invitePushMessage, invitePushText, sendInvitePush, SendResult } from "../src/push";

test("validateUsername: length, charset, case kept, unique by lowercase", () => {
  assert.deepEqual(validateUsername("  Jeri_46 "), { ok: true, name: "Jeri_46", lower: "jeri_46" });
  assert.deepEqual(validateUsername("ab"), { ok: false, reason: "length" });
  assert.deepEqual(validateUsername("a".repeat(17)), { ok: false, reason: "length" });
  assert.equal(validateUsername("a".repeat(16)).ok, true);
  for (const bad of ["jeri lyn", "jeri-lyn", "jéri", "jeri.lyn", "emoji😀x", "a@b"]) {
    assert.deepEqual(validateUsername(bad), { ok: false, reason: "chars" }, bad);
  }
  assert.deepEqual(validateUsername(42), { ok: false, reason: "length" });
});

test("validateUsername: reserved names and prefixes, any case", () => {
  for (const r of ["Admin", "MARGE", "marge_support", "AdminBob", "moderator7", "official_x", "Support"]) {
    assert.deepEqual(validateUsername(r), { ok: false, reason: "reserved" }, r);
  }
  assert.equal(validateUsername("margeret").ok, true); // only "marge_" is a reserved prefix
});

test("validateUsername: offensive substrings incl. leet and underscores; no Scunthorpe false positives", () => {
  for (const r of ["Fuckface", "sh1t_head", "b_i_t_c_h", "n4zi_fan", "xXh1tl3rXx"]) {
    assert.deepEqual(validateUsername(r), { ok: false, reason: "offensive" }, r);
  }
  assert.equal(validateUsername("scunthorpe").ok, false); // accepted trade-off: "cunt" stays blocked
  for (const okName of ["dickens", "spicy_dice", "cocktail", "Grape_Ape", "assassin"]) {
    assert.equal(validateUsername(okName).ok, true, okName);
  }
});

test("usernameMessage: plain sentences", () => {
  assert.match(usernameMessage("length"), /3-16/);
  assert.match(usernameMessage("chars"), /letters, numbers and _/);
  assert.equal(usernameMessage("reserved"), "Username not allowed");
});

test("searchPrefix: min 3, lowercase, username charset only", () => {
  assert.equal(searchPrefix(" JeR "), "jer");
  assert.equal(searchPrefix("je"), null);
  assert.equal(searchPrefix("jer\uf8ff"), null);
  assert.equal(searchPrefix("a b c"), null);
  assert.equal(searchPrefix(undefined), null);
  assert.equal(searchPrefix("x".repeat(17)), null);
});

test("cleanDisplayName: trims, collapses spaces, 20-char cap", () => {
  assert.equal(cleanDisplayName("  Jerilyn   R  "), "Jerilyn R");
  assert.equal(cleanDisplayName("x".repeat(30)).length, 20);
  assert.equal(cleanDisplayName(null), "");
});

test("rateTake: sliding window per kind", () => {
  const { max, windowMs } = RATE_LIMITS.request;
  const now = 10_000_000;
  let stamps: number[] = [];
  for (let i = 0; i < max; i++) { const n = rateTake(stamps, "request", now + i); assert.ok(n); stamps = n!; }
  assert.equal(rateTake(stamps, "request", now + max), null, "over limit");
  // the oldest falls out of the window → one more allowed
  const later = rateTake(stamps, "request", now + windowMs);
  assert.ok(later);
  assert.equal(later!.length, max);
  assert.deepEqual(rateTake("junk", "invite", now), [now]);
});

test("invites: id per pair, 10-minute life", () => {
  assert.equal(inviteId("a", "b"), "a_b");
  assert.equal(INVITE_TTL_MS, 600_000);
  assert.equal(inviteLive(1000, 999), true);
  assert.equal(inviteLive(1000, 1000), false);
  assert.equal(inviteLive(undefined, 0), false);
});

test("invite push: text, data payload, channel and TTL", () => {
  assert.deepEqual(invitePushText("Jeri", "ABC234"), {
    title: "Jeri invited you to Marge", body: "Tap to join room ABC234. The invite expires in 10 minutes.",
  });
  assert.equal(invitePushText("  ", "").title, "A friend invited you to Marge");
  const m = invitePushMessage({ uid: "u", inviteId: "a_u", roomId: "r1", code: "ABC234", fromName: "Jeri" }, ["t1"]);
  assert.deepEqual(m.data, { type: "invite", inviteId: "a_u", roomId: "r1", code: "ABC234" });
  assert.equal(m.android.notification.channelId, "marge_online_invites");
  assert.equal(m.android.ttl, 600_000);
});

test("sendInvitePush: no tokens → no send; dead tokens pruned; never throws", async () => {
  const sent: unknown[] = [];
  const removed: string[][] = [];
  const deps = {
    getTokens: async (uid: string) => (uid === "none" ? [] : ["good-token", "dead-token"]),
    send: async (msg: unknown) => {
      sent.push(msg);
      return { responses: [{ success: true }, { success: false, error: { code: "messaging/registration-token-not-registered" } }] as SendResult[] };
    },
    removeTokens: async (_: string, dead: string[]) => { removed.push(dead); },
  };
  const p = { uid: "u", inviteId: "a_u", roomId: "r", code: "C", fromName: "J" };
  assert.deepEqual(await sendInvitePush({ ...p, uid: "none" }, deps), { sent: 0, pruned: 0 });
  assert.deepEqual(await sendInvitePush(p, deps), { sent: 1, pruned: 1 });
  assert.deepEqual(removed, [["dead-token"]]);
  assert.deepEqual(await sendInvitePush(p, { ...deps, send: async () => { throw new Error("boom"); } }), { sent: 0, pruned: 0 });
  assert.deepEqual(await sendInvitePush(null, deps), { sent: 0, pruned: 0 });
});

test("review: fixed-window IP/global buckets", () => {
  const w = 10 * 60_000;
  assert.equal(bucketOf(w * 3 + 5, w), 3);
  assert.equal(bucketOf(w * 4, w), 4, "new window → new bucket");
  assert.equal(bucketTake(undefined, 3), 1);
  assert.equal(bucketTake(2, 3), 3);
  assert.equal(bucketTake(3, 3), null);
  assert.equal(bucketTake("x", 3), 1);
});

test("review: released username cooldown — 30 days for others, former owner can reclaim", () => {
  const day = 24 * 60 * 60_000;
  assert.equal(USERNAME_COOLDOWN_MS, 30 * day);
  const t = { uid: "owner", availableAtMs: 1000 + USERNAME_COOLDOWN_MS };
  assert.equal(tombstoneBlocks(undefined, "other", 1000), false, "no tombstone");
  assert.equal(tombstoneBlocks(t, "owner", 1000), false, "former owner reclaims");
  assert.equal(tombstoneBlocks(t, "other", 1000 + 29 * day), true);
  assert.equal(tombstoneBlocks(t, "other", 1000 + 30 * day), false);
});

test("L5: no per-account claim limit (it could never trigger); first claims are limited per IP", () => {
  assert.equal((RATE_LIMITS as Record<string, unknown>).claim, undefined);
  assert.equal(IP_LIMITS.claim.perIp, 30);
  let ip: number | undefined;
  for (let i = 0; i < 30; i++) {
    const d = ipLimitDecision(ip, i, "claim");
    assert.ok(d.ok, `claim ${i + 1} from one IP allowed`);
    ip = d.ok ? d.ipNext : ip;
  }
  assert.deepEqual(ipLimitDecision(ip, 30, "claim"), { ok: false, scope: "ip" }, "31st first claim from one IP in the hour rejected");
});

test("M1b: client IP is the rightmost X-Forwarded-For hop; spoofed leftmost entries are ignored", () => {
  assert.equal(clientIpFrom("203.0.113.7"), "203.0.113.7");
  assert.equal(clientIpFrom("1.1.1.1, 203.0.113.7"), "203.0.113.7", "client-supplied first hop ignored");
  assert.equal(clientIpFrom("9.9.9.9, 8.8.8.8 , 203.0.113.7 "), "203.0.113.7");
  assert.equal(clientIpFrom(["1.1.1.1", "203.0.113.7"]), "203.0.113.7", "repeated headers joined");
  assert.equal(clientIpFrom("1.1.1.1, 203.0.113.7"), clientIpFrom("2.2.2.2, 203.0.113.7"), "changing the spoofed hop keeps the same bucket");
  assert.equal(clientIpFrom(undefined, "198.51.100.2"), "198.51.100.2", "falls back to req.ip");
  assert.equal(clientIpFrom(" , ", undefined, "10.0.0.1"), "10.0.0.1", "then the socket");
  assert.equal(clientIpFrom(undefined), "unknown");
});

test("N1: per-IP checked first; global is soft (log) then hard (reject)", () => {
  const { perIp, globalSoft, globalHard } = IP_LIMITS.search;
  assert.ok(globalHard >= 10 * globalSoft);
  assert.deepEqual(ipLimitDecision(perIp, globalHard, "search"), { ok: false, scope: "ip" }, "IP-rejected call reported per IP, global not charged");
  assert.deepEqual(ipLimitDecision(0, globalSoft - 1, "search"), { ok: true, ipNext: 1, gNext: globalSoft, crossedSoft: false });
  assert.deepEqual(ipLimitDecision(0, globalSoft, "search"), { ok: true, ipNext: 1, gNext: globalSoft + 1, crossedSoft: true }, "soft cap: allowed, flagged once");
  const after = ipLimitDecision(0, globalSoft + 1, "search");
  assert.ok(after.ok && !after.crossedSoft, "only the crossing call is flagged");
  assert.deepEqual(ipLimitDecision(0, globalHard, "search"), { ok: false, scope: "global" }, "hard cap rejects");
});

test("withRetry: one retry with backoff, then gives up with the last error", async () => {
  const sleeps: number[] = [];
  const sleep = async (ms: number) => { sleeps.push(ms); };
  let n = 0;
  assert.equal(await withRetry(async () => { if (++n < 2) throw new Error("flaky"); return "ok"; }, 2, 500, sleep), "ok");
  assert.equal(n, 2);
  assert.deepEqual(sleeps, [500]);
  n = 0;
  await assert.rejects(withRetry(async () => { n++; throw new Error(`fail ${n}`); }, 2, 500, sleep), /fail 2/);
  assert.equal(n, 2, "exactly one retry");
  n = 0;
  assert.equal(await withRetry(async () => ++n, 2, 500, sleep), 1, "no retry on success");
});

test("review: App Check mode defaults to monitor", () => {
  assert.equal(appCheckMode(undefined), "monitor");
  assert.equal(appCheckMode(""), "monitor");
  assert.equal(appCheckMode("garbage"), "monitor");
  assert.equal(appCheckMode(" Enforce "), "enforce");
  assert.equal(appCheckMode("off"), "off");
});

test("L7: deleted account's old token is rejected; no marker → allowed", () => {
  const del = Date.UTC(2026, 11, 10, 17, 0, 30);
  assert.equal(deletedAccountBlocks(undefined, del / 1000 - 60), false, "never deleted");
  assert.equal(deletedAccountBlocks(del, del / 1000 - 600), true, "token from sign-in before deletion");
  assert.equal(deletedAccountBlocks(del, del / 1000), true, "same second as deletion");
  assert.equal(deletedAccountBlocks(del, undefined), true, "no auth_time → reject");
  assert.equal(DELETED_ACCOUNT_TTL_MS, 2 * 60 * 60_000, "marker kept longer than the 1 h token lifetime");
});
