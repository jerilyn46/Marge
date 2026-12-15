// Emulator e2e: the seat-bot's --friend mode against a scripted "phone" (host).
// Run via: cd functions && npm run smoke:seatbot-friend
import { spawn } from "node:child_process";
const P = process.env.PROJECT ?? "demo-marge";
const AUTH = "http://127.0.0.1:9099", FN = `http://127.0.0.1:5001/${P}/us-central1`;
const FS = `http://127.0.0.1:8080/v1/projects/${P}/databases/(default)/documents`;
let fails = 0;
const ok = (c, msg) => { console.log(`${c ? "PASS" : "FAIL"} ${msg}`); if (!c) fails++; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function anonU() {
  const j = await (await fetch(`${AUTH}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=fake`, { method: "POST", body: "{}", headers: { "content-type": "application/json" } })).json();
  return { tok: j.idToken, uid: j.localId };
}
async function call(u, name, data = {}) {
  const j = await (await fetch(`${FN}/${name}`, { method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${u.tok}` }, body: JSON.stringify({ data }) })).json();
  if (j.error) throw new Error(`${name}: ${j.error.status} ${j.error.message}`);
  return j.result;
}
async function list(path) {
  const j = await (await fetch(`${FS}/${path}`, { headers: { authorization: "Bearer owner" } })).json();
  return (j.documents ?? []).map((d) => ({ id: d.name.split("/").pop(), username: d.fields?.username?.stringValue, direction: d.fields?.direction?.stringValue }));
}
async function waitFor(fn, ms = 60_000) { const end = Date.now() + ms; while (Date.now() < end) { const v = await fn(); if (v) return v; await sleep(1000); } return null; }

const phone = await anonU();
await call(phone, "claimUsername", { username: "Jeri_46", displayName: "Jerilyn" });
const bot = spawn("node", ["functions/scripts/seat-bot.mjs", "--emulator", "--friend", "--username", "BoxTester", "--add", "Jeri_46",
  "--name", "Box Tester", "--pace", "200-400", "--linger-sec", "0", "--timeout-min", "4", "--log-dir", "/tmp/seatbot-e2e"], { stdio: ["ignore", "pipe", "pipe"] });
let out = ""; bot.stdout.on("data", (d) => { out += d; }); bot.stderr.on("data", (d) => { out += d; });
const exited = new Promise((r) => bot.on("exit", r));
try {
  const req = await waitFor(async () => (await list(`users/${phone.uid}/requests`)).find((r) => r.direction === "in"));
  ok(req?.username === "BoxTester", `phone got a friend request from ${req?.username}`);
  await call(phone, "respondFriendRequest", { uid: req.id, accept: true });
  const room = await call(phone, "createRoom", { seatCount: 2, botCount: 0, ante: 10, displayName: "Jerilyn", clientGemClaim: 100 });
  await call(phone, "inviteFriend", { friendUid: req.id, roomId: room.roomId });
  const seated = await waitFor(async () => {
    const j = await (await fetch(`${FS}/rooms/${room.roomId}`, { headers: { authorization: "Bearer owner" } })).json();
    return (j.fields?.memberUids?.arrayValue?.values ?? []).some((v) => v.stringValue === req.id);
  });
  ok(!!seated, "seat-bot accepted the invite and sat in the phone's room");
  await call(phone, "startMatch", { roomId: room.roomId });
  await sleep(3000);
  await call(phone, "endMatch", { roomId: room.roomId });
  const code = await Promise.race([exited, sleep(60_000).then(() => "timeout")]);
  ok(code === 0, `seat-bot exited ${code} after the match ended`);
  ok(/accepted friend request|friend request to Jeri_46: pending/.test(out) && /INVITE from Jeri_46/.test(out), "seat-bot log shows request + invite");
  await call(phone, "deleteOnlineData");
} catch (e) { ok(false, e.message); }
if (bot.exitCode === null) bot.kill("SIGTERM");
if (fails) console.log(out.split("\n").slice(-40).join("\n"));
console.log(fails ? `SEATBOT FRIEND E2E FAILED (${fails})` : "SEATBOT FRIEND E2E OK");
process.exit(fails ? 1 : 0);
