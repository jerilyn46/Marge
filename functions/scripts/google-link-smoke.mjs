// Google account linking checks against local emulators only (project demo-marge).
// Uses the Auth emulator's unsigned fake Google ID tokens; no real Google, no real project.
// Run via: cd functions && npm run smoke:google   (needs JAVA_HOME for the Firestore emulator)
const P = process.env.PROJECT ?? "demo-marge";
const AUTH = "http://127.0.0.1:9099", FN = `http://127.0.0.1:5001/${P}/us-central1`;
const ROOT = `projects/${P}/databases/(default)/documents`;
const FS = `http://127.0.0.1:8080/v1/${ROOT}`;
let fails = 0;
const ok = (c, msg) => { console.log(`${c ? "PASS" : "FAIL"} ${msg}`); if (!c) fails++; };
const post = async (url, body) => {
  const r = await fetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  return { status: r.status, json: await r.json() };
};
const idt = (p) => `${AUTH}/identitytoolkit.googleapis.com/v1/${p}?key=fake`;
async function anonU() {
  const { json } = await post(idt("accounts:signUp"), {});
  return { tok: json.idToken, uid: json.localId };
}
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
/** The Auth emulator accepts an unsigned JWT as a Google id_token. */
const googleToken = (sub, email) => `${b64({ alg: "none", typ: "JWT" })}.${b64({ sub, email, email_verified: true })}.`;
/** signInWithIdp: with `anon` it LINKS that user (like linkWithCredential); without it, signs in as the Google user. */
async function idp(gtok, anon) {
  const { status, json } = await post(idt("accounts:signInWithIdp"), {
    postBody: `id_token=${gtok}&providerId=google.com`, requestUri: "http://localhost",
    returnIdpCredential: true, returnSecureToken: true, ...(anon ? { idToken: anon.tok } : {}),
  });
  return { status, err: json.error?.message ?? json.errorMessage, user: json.idToken ? { tok: json.idToken, uid: json.localId, email: json.email } : null };
}
async function lookup(u) {
  const { json } = await post(idt("accounts:lookup"), { idToken: u.tok });
  return json.users?.[0] ?? null;
}
async function allAuthUids() {
  const r = await fetch(`${AUTH}/emulator/v1/projects/${P}/accounts`, { headers: { authorization: "Bearer owner" } });
  return (await r.json()).users?.map((x) => x.localId) ?? [];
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
const val = (x) => x == null ? x : "stringValue" in x ? x.stringValue : "integerValue" in x ? +x.integerValue : "doubleValue" in x ? x.doubleValue : x;
const plain = (f) => Object.fromEntries(Object.entries(f ?? {}).map(([k, y]) => [k, val(y)]));
async function adminDoc(path) {
  const r = await fetch(`${FS}/${path}`, { headers: { authorization: "Bearer owner" } });
  return r.status === 404 ? null : plain((await r.json()).fields);
}
async function adminRaw(path) {
  const r = await fetch(`${FS}/${path}`, { headers: { authorization: "Bearer owner" } });
  return r.status === 404 ? null : JSON.stringify((await r.json()).fields);
}

const EMAIL = "jerilyn46@example.test";
const G = googleToken("google-sub-1", EMAIL);
try {
  // ---- link keeps the uid and the docs ----
  const A = await anonU();
  await call(A, "claimUsername", { username: "Link_A", displayName: "Linky" });
  const { roomId } = await call(A, "createRoom", { seatCount: 4, botCount: 1, ante: 10, displayName: "Linky", clientGemClaim: 500 });
  const before = { users: await adminRaw(`users/${A.uid}`), profile: await adminRaw(`publicProfiles/${A.uid}`), name: await adminRaw("usernames/link_a") };
  ok(before.users && before.profile && before.name, "anonymous A has users/, publicProfiles/ and usernames/ docs");
  ok((await lookup(A)).providerUserInfo === undefined, "A starts with no provider (anonymous)");

  const linked = await idp(G, A);
  ok(linked.status === 200 && linked.user.uid === A.uid, "link keeps the same uid");
  const info = await lookup(linked.user);
  ok(info.providerUserInfo?.some((p) => p.providerId === "google.com") && info.email === EMAIL, "Auth user now has the Google provider (email lives in Auth)");
  ok(before.users === await adminRaw(`users/${A.uid}`) && before.profile === await adminRaw(`publicProfiles/${A.uid}`) && before.name === await adminRaw("usernames/link_a"),
    "users/, publicProfiles/ and usernames/ docs are byte-identical after linking");
  const dump = [before.users, await adminRaw(`publicProfiles/${A.uid}`), await adminRaw("usernames/link_a"), await adminRaw(`rooms/${roomId}`)].join("");
  ok(!dump.includes("example.test") && !dump.includes("google-sub-1"), "no email / Google id in any Firestore doc");
  const hits = (await call(await anonU(), "searchUsers", { q: "link" })).results;
  ok(hits.length === 1 && hits[0].username === "Link_A" && !JSON.stringify(hits).includes("example.test"), "search still finds Link_A; no email in results");
  await call(linked.user, "claimUsername", { username: "Link_A", displayName: "Linky" });
  ok(true, "linked account can still call functions");

  // ---- sign out then sign back in (new phone / reinstall): same uid and docs ----
  const back = await idp(G);
  ok(back.user.uid === A.uid, "signing in with Google later returns the same uid");

  // ---- credential-already-in-use ----
  const B = await anonU();
  await call(B, "claimUsername", { username: "Old_B", displayName: "Oldie" });
  const clash = await idp(G, B);
  ok(!clash.user && /FEDERATED_USER_ID_ALREADY_LINKED|CREDENTIAL_ALREADY_IN_USE/.test(clash.err ?? ""), `linking a Google id owned by another uid is refused (${clash.err})`);
  ok((await lookup(B)) !== null, "refusal leaves the anonymous account as it was");
  // "Switch to that account": clean up the abandoned anonymous account, then sign in as the saved one
  await call(B, "deleteOnlineData");
  ok(!(await adminRaw("usernames/old_b")) && !(await allAuthUids()).includes(B.uid), "abandoned anonymous account: data + Auth user deleted, username freed");
  ok(typeof (await adminDoc(`deletedAccounts/${B.uid}`))?.deletedAtMs === "number", "abandoned guest: deleteOnlineData wrote deletedAccounts/{guest uid} (L7)");
  ok(await fails_(B, "claimUsername", { username: "Old_B2" }, /UNAUTHENTICATED.*deleted/), "abandoned guest's old ID token is rejected (uidOfChecked)");
  const sw = await idp(G);
  ok(sw.user.uid === A.uid, "switch signs in as the saved account (old uid active)");
  ok(JSON.parse(await adminRaw(`publicProfiles/${A.uid}`)).username.stringValue === "Link_A" && !!(await adminRaw(`users/${A.uid}`)), "saved account's data still there after the switch");
  ok((await adminDoc(`deletedAccounts/${A.uid}`)) === null, "saved (Google-linked) uid has no deletedAccounts marker");
  const back2 = await idp(G); // fresh Google sign-in to the linked account (e.g. on a new phone)
  ok(back2.user?.uid === A.uid, "fresh Google sign-in to the linked account keeps the uid");
  await call(back2.user, "getServerTime");
  await call(back2.user, "searchUsers", { q: "link" });
  ok(true, "linked uid (after Google sign-in) passes uidOfChecked on room-agnostic and friends callables");

  // ---- delete my online data removes the linked Auth user too ----
  await call(sw.user, "deleteOnlineData");
  ok(!(await adminRaw(`users/${A.uid}`)) && !(await adminRaw(`publicProfiles/${A.uid}`)) && !(await adminRaw("usernames/link_a")), "delete removes users/, publicProfiles/ and username");
  ok(!(await allAuthUids()).includes(A.uid), "delete removes the Firebase Auth user itself");
  ok(typeof (await adminDoc(`deletedAccounts/${A.uid}`))?.deletedAtMs === "number", "deleting a Google-linked account writes deletedAccounts/{uid}");
  ok(await fails_(sw.user, "getServerTime", {}, /UNAUTHENTICATED.*deleted/), "deleted linked account's old ID token is rejected");
  const again = await idp(G);
  ok(again.user && again.user.uid !== A.uid, "the Google link is gone: signing in again starts a brand-new account");
  ok(!(await adminRaw(`users/${again.user.uid}`)), "...with none of the old data");
  await call(again.user, "getServerTime");
  ok((await adminDoc(`deletedAccounts/${again.user.uid}`)) === null, "new account from the same Google sign-in is not blocked by the old deletedAccounts marker");
  await call(again.user, "deleteOnlineData");
  ok((await allAuthUids()).length === 0, "no auth users left over");
} catch (e) { ok(false, e.message); }
console.log(fails ? `GOOGLE LINK SMOKE FAILED (${fails})` : "GOOGLE LINK SMOKE OK");
process.exit(fails ? 1 : 0);
