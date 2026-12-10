// Friends-by-username smoke + rules checks against local emulators only (project demo-marge).
// Run via: cd functions && npm run smoke:friends   (needs JAVA_HOME for the Firestore emulator)
const P = process.env.PROJECT ?? "demo-marge";
const AUTH = "http://127.0.0.1:9099", FN = `http://127.0.0.1:5001/${P}/us-central1`;
const ROOT = `projects/${P}/databases/(default)/documents`;
const FS = `http://127.0.0.1:8080/v1/${ROOT}`;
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
  const r = await fetch(`http://127.0.0.1:8080/v1/${parent ? `${ROOT}/${parent}` : ROOT}:runQuery`, {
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
  await call(D, "claimUsername", { username: "ANA_1" });
  ok((await adminDoc("usernames/ana_1"))?.uid === D.uid, "freed name can be claimed by someone else");
  ok((await adminDoc(`publicProfiles/${A.uid}`))?.username === "Ana_2", "publicProfiles holds username");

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
  await call(D, "blockUser", { uid: C.uid });
  ok(await clientGet(C, `users/${A.uid}/blocks/${C.uid}`) === 403 && (await clientQuery(A, `users/${A.uid}`, "blocks")).docs.length === 1, "blocks readable by owner only");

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
  await call(B, "deleteOnlineData"); await call(D, "deleteOnlineData");
  ok((await adminList("invites")).length === 0 && (await adminList("publicProfiles")).length === 0 && (await adminList("usernames")).length === 0,
    "all friend data gone after everyone deletes");
} catch (e) { ok(false, e.message); }
console.log(fails ? `FRIENDS SMOKE FAILED (${fails})` : "FRIENDS SMOKE OK");
process.exit(fails ? 1 : 0);
