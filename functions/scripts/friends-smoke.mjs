// Friends-by-username smoke + rules checks against local emulators only (project demo-marge).
// Run via: cd functions && npm run smoke:friends   (needs JAVA_HOME for the Firestore emulator)
const P = process.env.PROJECT ?? "demo-marge";
const AUTH_PORT = process.env.AUTH_PORT ?? 9099, FN_PORT = process.env.FN_PORT ?? 5001, FS_PORT = process.env.FS_PORT ?? 8080;
const AUTH = `http://127.0.0.1:${AUTH_PORT}`, FN = `http://127.0.0.1:${FN_PORT}/${P}/us-central1`;
const ROOT = `projects/${P}/databases/(default)/documents`;
const FS = `http://127.0.0.1:${FS_PORT}/v1/${ROOT}`;
let fails = 0;
const ok = (c, msg) => { console.log(`${c ? "PASS" : "FAIL"} ${msg}`); if (!c) fails++; };
async function anonU() {
  const r = await fetch(`${AUTH}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=fake`, { method: "POST", body: "{}", headers: { "content-type": "application/json" } });
  const j = await r.json();
  return { tok: j.idToken, uid: j.localId };
}
async function call(u, name, data = {}) {
  const r = await fetch(`${FN}/${name}`, { method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${u.tok}` }, body: JSON.stringify({ data }) });
  const j = await r.json();
  if (j.error) throw new Error(`${name}: ${j.error.status} ${j.error.message}`);
  return j.result;
}
/** Callable with an explicit X-Forwarded-For header (per-IP limit checks). */
async function callXff(u, name, data, xff) {
  const r = await fetch(`${FN}/${name}`, { method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${u.tok}`, "x-forwarded-for": xff }, body: JSON.stringify({ data }) });
  const j = await r.json();
  if (j.error) throw new Error(`${name}: ${j.error.status} ${j.error.message}`);
  return j.result;
}
/** Admin write of string/integer fields (bypasses rules). */
async function adminSet(path, obj) {
  const fields = Object.fromEntries(Object.entries(obj).map(([k, v]) => [k, typeof v === "number" ? { integerValue: String(v) } : { stringValue: String(v) }]));
  await fetch(`${FS}/${path}`, { method: "PATCH", headers: { "content-type": "application/json", authorization: "Bearer owner" }, body: JSON.stringify({ fields }) });
}
async function fails_(u, name, data, re) {
  try { await call(u, name, data); return false; } catch (e) { return re.test(e.message) ? true : (console.log("   got:", e.message), false); }
}
const val = (x) => x == null ? x : "stringValue" in x ? x.stringValue : "integerValue" in x ? +x.integerValue : "doubleValue" in x ? x.doubleValue : "booleanValue" in x ? x.booleanValue : "nullValue" in x ? null : "timestampValue" in x ? x.timestampValue : "arrayValue" in x ? (x.arrayValue.values ?? []).map(val) : "mapValue" in x ? Object.fromEntries(Object.entries(x.mapValue.fields ?? {}).map(([k, y]) => [k, val(y)])) : x;
const plain = (f) => Object.fromEntries(Object.entries(f ?? {}).map(([k, y]) => [k, val(y)]));
/** Admin read (bypasses rules). */
async function adminDoc(path) {
  const r = await fetch(`${FS}/${path}`, { headers: { authorization: "Bearer owner" } });
  return r.status === 404 ? null : plain((await r.json()).fields);
}
async function adminList(path) {
  const r = await fetch(`${FS}/${path}?pageSize=300`, { headers: { authorization: "Bearer owner" } });
  return ((await r.json()).documents ?? []).map((d) => ({ id: d.name.split("/").pop(), ...plain(d.fields) }));
}
/** Client read as `u` (rules enforced): HTTP status. */
async function clientGet(u, path) {
  return (await fetch(`${FS}/${path}`, { headers: { authorization: `Bearer ${u.tok}` } })).status;
}
/** Client query as `u`: { status, docs }. */
async function clientQuery(u, parent, collectionId, where) {
  const sq = { from: [{ collectionId }] };
  if (where) sq.where = { fieldFilter: { field: { fieldPath: where[0] }, op: "EQUAL", value: { stringValue: where[1] } } };
  const r = await fetch(`http://127.0.0.1:${FS_PORT}/v1/${parent ? `${ROOT}/${parent}` : ROOT}:runQuery`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${u.tok}` }, body: JSON.stringify({ structuredQuery: sq }),
  });
  const j = await r.json();
  return { status: r.status, docs: Array.isArray(j) ? j.filter((x) => x.document).map((x) => plain(x.document.fields)) : [] };
}
async function clientWrite(u, path) {
  return (await fetch(`${FS}/${path}`, { method: "PATCH", headers: { "content-type": "application/json", authorization: `Bearer ${u.tok}` }, body: JSON.stringify({ fields: { x: { stringValue: "y" } } }) })).status;
}

try {
  const [A, B, C, D] = [await anonU(), await anonU(), await anonU(), await anonU()];

  // ---- usernames ----
  ok((await call(A, "claimUsername", { username: "Ana_1", displayName: "Ana" })).username === "Ana_1", "A claims Ana_1");
  ok(await fails_(B, "claimUsername", { username: "ana_1" }, /ALREADY_EXISTS/), "username unique case-insensitively (B can't take ana_1)");
  ok(await fails_(B, "claimUsername", { username: "ab" }, /INVALID_ARGUMENT/), "too-short username rejected");
  ok(await fails_(B, "claimUsername", { username: "Admin" }, /INVALID_ARGUMENT/), "reserved username rejected");
  ok(await fails_(B, "claimUsername", { username: "has space" }, /INVALID_ARGUMENT/), "bad characters rejected");
  await call(B, "claimUsername", { username: "Ben_1", displayName: "Ben" });
  await call(C, "claimUsername", { username: "Cat_1" });
  await call(A, "claimUsername", { username: "Ana_2", displayName: "Ana" });
  ok((await adminDoc("usernames/ana_1")) === null && (await adminDoc("usernames/ana_2"))?.uid === A.uid, "rename frees the old name");
  const tomb = await adminDoc("usernameTombstones/ana_1");
  ok(tomb?.uid === A.uid && Math.abs(tomb.availableAtMs - (Date.now() + 30 * 86400e3)) < 10 * 60e3, "rename writes a 30-day tombstone for the old name");
  ok(await fails_(D, "claimUsername", { username: "ANA_1" }, /ALREADY_EXISTS.*recently released/), "cooldown: someone else can't take a released name");
  await call(A, "claimUsername", { username: "Ana_1", displayName: "Ana" });
  ok((await adminDoc("usernames/ana_1"))?.uid === A.uid && (await adminDoc("usernameTombstones/ana_1")) === null, "former owner can reclaim during the cooldown (tombstone cleared)");
  await call(A, "claimUsername", { username: "Ana_2", displayName: "Ana" });
  await fetch(`${FS}/usernameTombstones/ana_1?updateMask.fieldPaths=availableAtMs&updateMask.fieldPaths=availableAt`, { method: "PATCH",
    headers: { "content-type": "application/json", authorization: "Bearer owner" },
    body: JSON.stringify({ fields: { availableAtMs: { integerValue: String(Date.now() - 1000) }, availableAt: { timestampValue: new Date(Date.now() - 1000).toISOString() } } }) });
  await call(D, "claimUsername", { username: "ANA_1" });
  ok((await adminDoc("usernames/ana_1"))?.uid === D.uid && (await adminDoc("usernameTombstones/ana_1")) === null, "after the cooldown anyone can claim the released name");
  ok((await adminDoc(`publicProfiles/${A.uid}`))?.username === "Ana_2", "publicProfiles holds username");

  // ---- first-time claims: no per-account 'claim' limit (L5: it could never trigger; per-IP below) ----
  const F = await anonU();
  await call(F, "claimUsername", { username: "Fay_1" });
  ok(!((await adminDoc(`rateLimits/${F.uid}`))?.claim), "first-time claim no longer stamps a per-account 'claim' limit");
  await call(F, "deleteOnlineData");

  // ---- search ----
  const s1 = (await call(B, "searchUsers", { q: "ANA" })).results;
  ok(s1.map((r) => r.username).sort().join() === "ANA_1,Ana_2", `prefix search case-insensitive: ${s1.map((r) => r.username)}`);
  ok(!JSON.stringify(s1).includes(A.uid) && !JSON.stringify(s1).includes(D.uid) && s1.every((r) => Object.keys(r).sort().join() === "displayName,relation,username"),
    "search returns public fields only (no uid)");
  ok(await fails_(B, "searchUsers", { q: "an" }, /INVALID_ARGUMENT/), "search needs 3+ characters");
  ok(!(await call(A, "searchUsers", { q: "ana" })).results.some((r) => r.username === "Ana_2"), "search hides yourself");

  // ---- rules: deny-by-default ----
  ok(await clientGet(C, `publicProfiles/${B.uid}`) === 403 && await clientGet(B, `publicProfiles/${B.uid}`) === 200, "publicProfiles: own only");
  ok(await clientGet(B, "usernames/ben_1") === 403, "usernames/* not client-readable");
  ok(await clientGet(A, `rateLimits/${A.uid}`) === 403, "rateLimits/* not client-readable");
  ok(await clientWrite(B, `users/${B.uid}/friends/${C.uid}`) === 403 && await clientWrite(B, `publicProfiles/${B.uid}`) === 403 && await clientWrite(B, "usernames/zzz") === 403,
    "clients can't write friends/profiles/usernames");

  // ---- requests ----
  ok((await call(A, "sendFriendRequest", { username: "ben_1" })).status === "pending", "A → B request pending");
  const bReq = await clientQuery(B, `users/${B.uid}`, "requests");
  ok(bReq.status === 200 && bReq.docs.length === 1 && bReq.docs[0].direction === "in" && bReq.docs[0].username === "Ana_2", "B reads own incoming request");
  ok(await clientGet(C, `users/${B.uid}/requests/${A.uid}`) === 403 && (await clientQuery(C, `users/${B.uid}`, "requests")).status === 403,
    "C cannot read B's requests");
  ok(await clientGet(C, `users/${A.uid}/friends/${B.uid}`) === 403, "C cannot read A's friends");
  ok(await fails_(A, "respondFriendRequest", { uid: B.uid, accept: true }, /NOT_FOUND/), "sender can't accept own request");
  await call(B, "respondFriendRequest", { uid: A.uid, accept: true });
  ok((await adminDoc(`users/${A.uid}/friends/${B.uid}`))?.username === "Ben_1" && (await adminDoc(`users/${B.uid}/friends/${A.uid}`))?.username === "Ana_2"
    && (await adminList(`users/${B.uid}/requests`)).length === 0, "accept → friends both sides, requests cleared");
  ok((await call(B, "searchUsers", { q: "ana_2" })).results[0]?.relation === "friend", "search shows relation");
  // cancel + decline
  await call(C, "sendFriendRequest", { username: "Ben_1" });
  await call(C, "cancelFriendRequest", { uid: B.uid });
  ok((await adminList(`users/${B.uid}/requests`)).length === 0 && (await adminList(`users/${C.uid}/requests`)).length === 0, "cancel clears both sides");
  await call(C, "sendFriendRequest", { username: "Ben_1" });
  await call(B, "respondFriendRequest", { uid: C.uid, accept: false });
  ok((await adminList(`users/${B.uid}/requests`)).length === 0 && !(await adminDoc(`users/${B.uid}/friends/${C.uid}`)), "decline clears both sides, no edge");
  // mutual request auto-accepts
  await call(D, "sendFriendRequest", { username: "Cat_1" });
  ok((await call(C, "sendFriendRequest", { username: "ANA_1" })).status === "friends", "crossing requests become friends");

  // ---- invites ----
  const room = await call(A, "createRoom", { seatCount: 4, botCount: 0, ante: 10, displayName: "Ana", clientGemClaim: 100 });
  ok(await fails_(C, "inviteFriend", { friendUid: A.uid, roomId: room.roomId }, /PERMISSION_DENIED/), "non-friend can't invite");
  const inv = await call(A, "inviteFriend", { friendUid: B.uid, roomId: room.roomId });
  ok(inv.inviteId === `${A.uid}_${B.uid}` && inv.roomCode === room.code, "A invites B into her lobby (push attempted; no FCM in emulator)");
  const bInv = await clientQuery(B, null, "invites", ["to", B.uid]);
  ok(bInv.status === 200 && bInv.docs.length === 1 && bInv.docs[0].roomCode === room.code && bInv.docs[0].fromUsername === "Ana_2", "B's invite query (to == uid) allowed");
  ok(await clientGet(C, `invites/${inv.inviteId}`) === 403 && (await clientQuery(C, null, "invites")).status === 403, "C cannot read others' invites");
  ok(await fails_(C, "acceptInvite", { inviteId: inv.inviteId }, /NOT_FOUND/), "C can't use B's invite");
  ok((await call(B, "acceptInvite", { inviteId: inv.inviteId, displayName: "Ben", clientGemClaim: 100 })).roomId === room.roomId, "B accepts → joins room");
  const rm = await adminDoc(`rooms/${room.roomId}`);
  ok(rm.memberUids.includes(B.uid) && rm.seats.some((s) => s.uid === B.uid && s.kind === "human") && !(await adminDoc(`invites/${inv.inviteId}`)), "B seated; invite used up");
  ok(await fails_(A, "inviteFriend", { friendUid: B.uid, roomId: room.roomId }, /ALREADY_EXISTS/), "can't invite a friend already seated");
  // expiry
  await call(A, "removeFriend", { uid: B.uid });
  ok(!(await adminDoc(`users/${A.uid}/friends/${B.uid}`)) && !(await adminDoc(`users/${B.uid}/friends/${A.uid}`)), "removeFriend clears both sides");
  await call(D, "sendFriendRequest", { username: "Ana_2" }); await call(A, "respondFriendRequest", { uid: D.uid, accept: true });
  const inv2 = await call(A, "inviteFriend", { friendUid: D.uid, roomId: room.roomId });
  await fetch(`${FS}/invites/${inv2.inviteId}?updateMask.fieldPaths=expiresAt`, { method: "PATCH", headers: { "content-type": "application/json", authorization: "Bearer owner" },
    body: JSON.stringify({ fields: { expiresAt: { timestampValue: new Date(Date.now() - 1000).toISOString() } } }) });
  ok(await fails_(D, "acceptInvite", { inviteId: inv2.inviteId }, /NOT_FOUND.*expired/i), "expired invite refused");
  const inv3 = await call(A, "inviteFriend", { friendUid: D.uid, roomId: room.roomId });
  await call(D, "declineInvite", { inviteId: inv3.inviteId });
  ok(!(await adminDoc(`invites/${inv3.inviteId}`)), "recipient can dismiss an invite");

  // ---- blocking ----
  await call(C, "sendFriendRequest", { username: "Ana_2" });
  ok((await adminList(`users/${A.uid}/requests`)).some((r) => r.id === C.uid), "C's request reached A");
  await call(A, "blockUser", { uid: C.uid });
  ok((await adminList(`users/${A.uid}/requests`)).length === 0 && (await adminDoc(`users/${A.uid}/blocks/${C.uid}`))?.username === "Cat_1", "block clears requests, records block");
  ok((await call(C, "sendFriendRequest", { username: "Ana_2" })).status === "pending", "blocked user's request looks sent to them…");
  ok(!(await adminList(`users/${A.uid}/requests`)).some((r) => r.id === C.uid), "…but is silently dropped for the blocker");
  ok(!(await call(C, "searchUsers", { q: "ana" })).results.some((r) => r.username === "Ana_2"), "blocker hidden from blocked user's search");
  ok(!(await call(A, "searchUsers", { q: "cat" })).results.some((r) => r.username === "Cat_1"), "blocked user hidden from blocker's search");
  ok(await fails_(A, "sendFriendRequest", { username: "Cat_1" }, /FAILED_PRECONDITION/), "blocker must unblock before requesting");
  await call(D, "blockUser", { username: "Cat_1" });
  ok(!(await adminDoc(`users/${D.uid}/friends/${C.uid}`)) && !(await adminDoc(`users/${C.uid}/friends/${D.uid}`)), "block by username unfriends both sides");
  await call(D, "unblockUser", { uid: C.uid });
  ok(!(await adminDoc(`users/${D.uid}/blocks/${C.uid}`)), "unblock removes the block");

  // ---- review: block/unblock stuck "sent"; reverse blockedBy; no-index delete ----
  ok((await adminDoc(`users/${C.uid}/blockedBy/${A.uid}`))?.uid === A.uid, "blockUser writes the reverse index users/{blocked}/blockedBy/{blocker}");
  ok((await adminDoc(`users/${C.uid}/blockedBy/${D.uid}`)) === null, "unblock removes the reverse index entry");
  await call(C, "sendFriendRequest", { username: "Ana_2" }); // silently dropped
  await call(A, "unblockUser", { uid: C.uid });
  ok(!(await adminDoc(`users/${C.uid}/blockedBy/${A.uid}`)) && !(await adminDoc(`users/${C.uid}/requests/${A.uid}`)) && !(await adminDoc(`users/${A.uid}/requests/${C.uid}`)),
    "unblock clears the reverse entry and both shadow request edges (no stuck 'sent')");
  ok((await call(C, "sendFriendRequest", { username: "Ana_2" })).status === "pending" && (await adminList(`users/${A.uid}/requests`)).some((r) => r.id === C.uid),
    "after unblock, C's new request really reaches A");
  await call(C, "cancelFriendRequest", { uid: A.uid });
  await call(A, "blockUser", { uid: C.uid });
  // Legacy block (placed before the reverse index existed): remove its reverse entry.
  await fetch(`${FS}/users/${C.uid}/blockedBy/${D.uid}`, { method: "DELETE", headers: { authorization: "Bearer owner" } });

  // ---- review: server clock (3b) ----
  const st = await call(B, "getServerTime");
  ok(typeof st.nowMs === "number" && Math.abs(st.nowMs - Date.now()) < 60_000, "getServerTime returns the server clock");

  // ---- review: per-IP + global limits (abuse) ----
  const { createHash } = await import("node:crypto");
  const h = createHash("sha256").update("127.0.0.1").digest("hex").slice(0, 24);
  const ipBucket = Math.floor(Date.now() / (10 * 60e3));
  await call(B, "searchUsers", { q: "ben" }); // discover the per-IP bucket the emulator actually uses
  const ipKeys = (await adminList("ipRateLimits")).map((d) => d.id).filter((d) => d.startsWith("search-ip-"));
  for (const k of new Set([...ipKeys, `search-ip-${h}-${ipBucket}`])) {
    await fetch(`${FS}/ipRateLimits/${k}`, { method: "PATCH", headers: { "content-type": "application/json", authorization: "Bearer owner" },
      body: JSON.stringify({ fields: { count: { integerValue: "300" } } }) });
  }
  const err = (pr) => pr.then(() => "ok", (e) => e.message);
  const e1 = await err(call(B, "searchUsers", { q: "ben" }));
  ok(/RESOURCE_EXHAUSTED/.test(e1), `per-IP search bucket full (300) → search rejected: ${e1.slice(0, 80)}`);
  const gBucket = Math.floor(Date.now() / (10 * 60e3));
  await fetch(`${FS}/ipRateLimits/search-global-${gBucket}`, { method: "PATCH", headers: { "content-type": "application/json", authorization: "Bearer owner" },
    body: JSON.stringify({ fields: { count: { integerValue: "200000" } } }) });
  const E = await anonU();
  const e2 = await err(call(E, "searchUsers", { q: "ben" }));
  ok(/RESOURCE_EXHAUSTED/.test(e2), `global search bucket at hard cap (200,000) → any account's search rejected: ${e2.slice(0, 80)}`);
  const rBucket = Math.floor(Date.now() / 3600e3);
  await fetch(`${FS}/ipRateLimits/request-global-${rBucket}`, { method: "PATCH", headers: { "content-type": "application/json", authorization: "Bearer owner" },
    body: JSON.stringify({ fields: { count: { integerValue: "50000" } } }) });
  const e3 = await err(call(E, "sendFriendRequest", { username: "Ben_1" }));
  ok(/RESOURCE_EXHAUSTED/.test(e3), `global friend-request bucket at hard cap (50,000) → request rejected: ${e3.slice(0, 80)}`);
  const ipDocs = (await adminList("ipRateLimits")).map((d) => d.id);
  ok(ipDocs.some((d) => d.startsWith("search-ip-")) && !ipDocs.some((d) => /unknown/.test(d)), `IP buckets keyed by hashed client IP: ${ipDocs.join(",")}`);
  for (const d of ipDocs) await fetch(`${FS}/ipRateLimits/${d}`, { method: "DELETE", headers: { authorization: "Bearer owner" } });
  ok((await err(call(B, "searchUsers", { q: "ben" }))) === "ok", "search works again once the buckets are cleared");

  await call(D, "blockUser", { uid: C.uid });
  ok(await clientGet(C, `users/${A.uid}/blocks/${C.uid}`) === 403 && (await clientQuery(A, `users/${A.uid}`, "blocks")).docs.length === 1, "blocks readable by owner only");

  // ---- review: search paging past filtered rows (3f) ----
  const pad = (n) => String(n).padStart(2, "0");
  for (let i = 1; i <= 32; i++) {
    await fetch(`${FS}/publicProfiles/pg_filtered_${pad(i)}`, { method: "PATCH", headers: { "content-type": "application/json", authorization: "Bearer owner" },
      body: JSON.stringify({ fields: { username: { stringValue: `Pgx_${pad(i)}` }, usernameLower: { stringValue: `pgx_${pad(i)}` }, displayName: { stringValue: "" } } }) });
    await fetch(`${FS}/users/${B.uid}/blocks/pg_filtered_${pad(i)}`, { method: "PATCH", headers: { "content-type": "application/json", authorization: "Bearer owner" },
      body: JSON.stringify({ fields: { uid: { stringValue: `pg_filtered_${pad(i)}` } } }) });
  }
  for (let i = 1; i <= 5; i++) {
    await fetch(`${FS}/publicProfiles/pg_visible_${pad(i)}`, { method: "PATCH", headers: { "content-type": "application/json", authorization: "Bearer owner" },
      body: JSON.stringify({ fields: { username: { stringValue: `Pgx_9${i}` }, usernameLower: { stringValue: `pgx_9${i}` }, displayName: { stringValue: "" } } }) });
  }
  const pg = (await call(B, "searchUsers", { q: "pgx" })).results;
  ok(pg.length === 5 && pg.every((r) => r.username.startsWith("Pgx_9")), `search pages past 32 filtered rows to find the 5 visible ones (${pg.length})`);
  for (let i = 1; i <= 12; i++) {
    await fetch(`${FS}/publicProfiles/pg_visible2_${pad(i)}`, { method: "PATCH", headers: { "content-type": "application/json", authorization: "Bearer owner" },
      body: JSON.stringify({ fields: { username: { stringValue: `Pgx_8${pad(i)}` }, usernameLower: { stringValue: `pgx_8${pad(i)}` }, displayName: { stringValue: "" } } }) });
  }
  ok((await call(B, "searchUsers", { q: "pgx" })).results.length === 10, "search returns 10 when enough visible rows exist");

  // ---- deleteOnlineData ----
  await call(C, "deleteOnlineData");
  ok(!(await adminDoc(`users/${A.uid}/blocks/${C.uid}`)) && !(await adminDoc(`users/${D.uid}/blocks/${C.uid}`)), "delete removes blocks others placed on you");
  ok(!(await adminDoc("usernames/cat_1")) && !(await adminDoc(`publicProfiles/${C.uid}`)), "delete frees username + profile");
  ok((await adminList(`users/${A.uid}/requests`)).length === 0 && (await adminList(`users/${C.uid}/requests`)).length === 0, "delete clears shadow request");
  const inv4 = await call(A, "inviteFriend", { friendUid: D.uid, roomId: room.roomId });
  await call(B, "sendFriendRequest", { username: "Ana_2" });
  await call(A, "deleteOnlineData");
  ok(!(await adminDoc("usernames/ana_2")) && !(await adminDoc(`publicProfiles/${A.uid}`)) && !(await adminDoc(`rateLimits/${A.uid}`)), "A's username, profile, rate doc gone");
  ok(!(await adminDoc(`users/${D.uid}/friends/${A.uid}`)) && (await adminList(`users/${A.uid}/friends`)).length === 0, "friend edges gone both sides");
  ok((await adminList(`users/${B.uid}/requests`)).length === 0 && (await adminList(`users/${A.uid}/requests`)).length === 0, "pending requests gone both sides");
  ok(!(await adminDoc(`invites/${inv4.inviteId}`)), "invites from A gone");
  ok((await adminList(`users/${A.uid}/blocks`)).length === 0 && !(await adminDoc(`users/${A.uid}`)), "A's blocks + users doc gone");
  ok(!(await call(B, "searchUsers", { q: "ana" })).results.some((r) => r.username === "Ana_2"), "deleted user no longer searchable");
  // ---- L7: a deleted account's old ID token is rejected by the callables ----
  const H = await anonU();
  await call(H, "claimUsername", { username: "Hal_1" });
  await call(H, "deleteOnlineData");
  const marker = await adminDoc(`deletedAccounts/${H.uid}`);
  ok(typeof marker?.deletedAtMs === "number", "deleteOnlineData records deletedAccounts/{uid}");
  ok(await fails_(H, "searchUsers", { q: "ana" }, /UNAUTHENTICATED.*deleted/), "old token rejected by searchUsers");
  ok(await fails_(H, "claimUsername", { username: "Hal_2" }, /UNAUTHENTICATED.*deleted/), "old token can't re-claim a username");
  ok(await fails_(H, "createRoom", { seatCount: 4, botCount: 0, ante: 10 }, /UNAUTHENTICATED.*deleted/), "old token rejected by room callables (createRoom)");
  ok(await fails_(H, "deleteOnlineData", {}, /UNAUTHENTICATED.*deleted/), "old token can't re-run delete");
  ok((await adminDoc("usernames/hal_2")) === null, "nothing recreated by the old token");
  ok((await err(call(B, "getServerTime"))) === "ok", "live accounts unaffected");
  // ---- M1b: per-IP bucket keyed on the RIGHTMOST X-Forwarded-For hop ----
  const ipKey = (ip) => createHash("sha256").update(ip).digest("hex").slice(0, 24);
  const sBucket = Math.floor(Date.now() / (10 * 60_000));
  await callXff(B, "searchUsers", { q: "ben" }, "1.1.1.1, 203.0.113.9");
  await callXff(B, "searchUsers", { q: "ben" }, "2.2.2.2, 203.0.113.9");
  const realDoc = await adminDoc(`ipRateLimits/search-ip-${ipKey("203.0.113.9")}-${sBucket}`);
  ok(realDoc?.count === 2, `spoofed first hops share the real (rightmost) IP's bucket (count ${realDoc?.count})`);
  ok(!(await adminDoc(`ipRateLimits/search-ip-${ipKey("1.1.1.1")}-${sBucket}`)) && !(await adminDoc(`ipRateLimits/search-ip-${ipKey("2.2.2.2")}-${sBucket}`)), "no bucket created for spoofed first hops");
  // ---- N1: a call rejected per IP doesn't charge the global bucket ----
  await adminSet(`ipRateLimits/search-ip-${ipKey("203.0.113.9")}-${sBucket}`, { count: 300 });
  const gBefore = (await adminDoc(`ipRateLimits/search-global-${sBucket}`))?.count ?? 0;
  ok(/RESOURCE_EXHAUSTED/.test(await err(callXff(B, "searchUsers", { q: "ben" }, "203.0.113.9"))), "per-IP full → rejected");
  ok(((await adminDoc(`ipRateLimits/search-global-${sBucket}`))?.count ?? 0) === gBefore, "IP-rejected search not counted globally");
  await adminSet(`ipRateLimits/search-global-${sBucket}`, { count: 20_000 });
  ok((await err(callXff(B, "searchUsers", { q: "ben" }, "203.0.113.10"))) === "ok", "global soft cap (20,000) reached → still allowed (logged)");
  await adminSet(`ipRateLimits/search-global-${sBucket}`, { count: 200_000 });
  ok(/RESOURCE_EXHAUSTED/.test(await err(callXff(B, "searchUsers", { q: "ben" }, "203.0.113.11"))), "global hard cap (200,000) → rejected");
  // ---- L5: first-time claims limited per IP; renames unaffected ----
  const cBucket = Math.floor(Date.now() / (60 * 60_000));
  const J = await anonU(), K = await anonU();
  await callXff(J, "claimUsername", { username: "Jo_1" }, "6.6.6.6, 203.0.113.20");
  ok((await adminDoc(`ipRateLimits/claim-ip-${ipKey("203.0.113.20")}-${cBucket}`))?.count === 1, "first claim charges the per-IP claim bucket");
  await adminSet(`ipRateLimits/claim-ip-${ipKey("203.0.113.20")}-${cBucket}`, { count: 30 });
  ok(/RESOURCE_EXHAUSTED/.test(await err(callXff(K, "claimUsername", { username: "Kay_1" }, "7.7.7.7, 203.0.113.20"))), "31st first claim from one IP in the hour → rejected");
  ok((await err(callXff(J, "claimUsername", { username: "Jo_2" }, "203.0.113.20"))) === "ok", "rename from the same IP still allowed (per-account rename limit)");
  ok((await err(callXff(K, "claimUsername", { username: "Kay_1" }, "203.0.113.21"))) === "ok", "first claim from another IP allowed");
  await call(J, "deleteOnlineData"); await call(K, "deleteOnlineData");
  for (const d of (await adminList("ipRateLimits")).map((x) => x.id)) await fetch(`${FS}/ipRateLimits/${d}`, { method: "DELETE", headers: { authorization: "Bearer owner" } });
  // ---- cleanupFailures: server-only; sweepRooms' retryCleanupFailures finishes a failed friends cleanup ----
  const Z = "zz_cleanup_uid";
  await adminSet(`cleanupFailures/${Z}`, { uid: Z, kind: "friends", error: "seeded", attempts: 2 });
  ok((await clientGet(B, `cleanupFailures/${Z}`)) === 403 && (await clientWrite(B, `cleanupFailures/${B.uid}`)) === 403, "clients can't read or write cleanupFailures");
  await adminSet(`users/${Z}/friends/${B.uid}`, { uid: B.uid, username: "Ben_1" });
  await adminSet(`users/${B.uid}/friends/${Z}`, { uid: Z, username: "Zed_1" });
  await adminSet(`publicProfiles/${Z}`, { username: "Zed_1", usernameLower: "zed_1", displayName: "" });
  await adminSet("usernames/zed_1", { uid: Z });
  {
    const { initializeApp, getApps } = await import("firebase-admin/app");
    if (!getApps().length) initializeApp({ projectId: P });
    const { createRequire } = await import("node:module");
    const fa = createRequire(import.meta.url)("../lib/friendsApi.js");
    const fixed = await fa.retryCleanupFailures();
    ok(fixed >= 1, `retryCleanupFailures fixed ${fixed}`);
  }
  ok(!(await adminDoc(`cleanupFailures/${Z}`)), "cleanupFailures doc deleted after a successful retry");
  ok(!(await adminDoc(`users/${B.uid}/friends/${Z}`)) && !(await adminDoc(`publicProfiles/${Z}`)) && !(await adminDoc("usernames/zed_1")) && (await adminList(`users/${Z}/friends`)).length === 0,
    "retried cleanup removed the leftover friend edge, profile and username");
  ok((await adminDoc("usernameTombstones/zed_1"))?.uid === Z, "retried cleanup tombstoned the username (30 days)");
  await call(B, "deleteOnlineData"); await call(D, "deleteOnlineData");
  for (const c of ["publicProfiles"]) for (const d of await adminList(c)) if (d.id.startsWith("pg_")) await fetch(`${FS}/${c}/${d.id}`, { method: "DELETE", headers: { authorization: "Bearer owner" } });
  ok((await adminList("invites")).length === 0 && (await adminList("publicProfiles")).length === 0 && (await adminList("usernames")).length === 0,
    "all friend data gone after everyone deletes");
} catch (e) { ok(false, e.message); }
console.log(fails ? `FRIENDS SMOKE FAILED (${fails})` : "FRIENDS SMOKE OK");
process.exit(fails ? 1 : 0);
