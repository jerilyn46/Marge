// Reads `firebase --debug firestore:indexes` output on stdin and reports whether
// EVERY Firestore index the repo declares is built on the live project:
//   - composite indexes: state READY (and every one in firestore.indexes.json exists)
//   - field overrides (incl. collection-group single-field indexes such as
//     blocks.uid): every indexConfig index READY, ttlConfig ACTIVE when TTL is on
// The CLI's normal output drops field-override index state (that's why the old
// "grep CREATING" wait passed while blocks.uid was still building), but its
// --debug log carries the raw Firestore Admin API responses, which have it.
// No credentials are read or printed here; the CLI does the API calls.
//
// Usage: firebase --debug firestore:indexes --project P | node firestore-index-status.mjs [firestore.indexes.json]
// Exit: 0 all ready, 2 something still building/missing (listed), 1 couldn't parse.
import { readFileSync } from "node:fs";

const specPath = process.argv[2] ?? new URL("../../firestore.indexes.json", import.meta.url).pathname;
const spec = JSON.parse(readFileSync(specPath, "utf8"));
const log = readFileSync(0, "utf8");

function body(re) {
  for (const line of log.split("\n")) {
    if (!line.includes("<<< [apiv2][body] GET ") || !re.test(line)) continue;
    const i = line.indexOf(" {");
    if (i < 0) continue;
    try { return JSON.parse(line.slice(i + 1)); } catch { /* keep looking */ }
  }
  return null;
}
const idx = body(/\/collectionGroups\/-\/indexes(\s|\?|$)/);
const fld = body(/\/collectionGroups\/-\/fields\?/);
if (!idx || !fld) { console.error("could not find the Firestore index API responses in the CLI debug log"); process.exit(1); }
if (idx.nextPageToken || fld.nextPageToken) console.error("warning: index list is paginated; only the first page was checked");

const pending = [];
const cg = (name) => name.split("/collectionGroups/")[1]?.split("/")[0];
const key = (fields) => fields.filter((f) => f.fieldPath !== "__name__").map((f) => `${f.fieldPath}:${f.order ?? f.arrayConfig ?? "v"}`).join(",");

// Composite indexes.
const live = idx.indexes ?? [];
for (const i of live) if (i.state !== "READY") pending.push(`composite ${cg(i.name)} (${key(i.fields)}) ${i.state}`);
for (const want of spec.indexes ?? []) {
  const k = `${want.collectionGroup}|${want.queryScope ?? "COLLECTION"}|${key(want.fields)}`;
  if (!live.some((i) => `${cg(i.name)}|${i.queryScope}|${key(i.fields)}` === k)) pending.push(`composite ${want.collectionGroup} (${key(want.fields)}) not listed yet`);
}

// Field overrides (single-field + collection-group indexes, TTL).
const fields = new Map((fld.fields ?? []).map((f) => [`${cg(f.name)}.${f.name.split("/fields/")[1]}`, f]));
for (const f of fields.values()) {
  const n = `${cg(f.name)}.${f.name.split("/fields/")[1]}`;
  for (const i of f.indexConfig?.indexes ?? []) if (i.state !== "READY") pending.push(`field ${n} ${i.queryScope} ${i.fields?.[0]?.order ?? i.fields?.[0]?.arrayConfig ?? ""} ${i.state}`);
  if (f.ttlConfig && f.ttlConfig.state !== "ACTIVE") pending.push(`ttl ${n} ${f.ttlConfig.state}`);
}
for (const want of spec.fieldOverrides ?? []) {
  const n = `${want.collectionGroup}.${want.fieldPath}`;
  const got = fields.get(n);
  if (!got) { pending.push(`field ${n} not listed yet`); continue; }
  for (const wi of want.indexes ?? []) {
    const scope = wi.queryScope ?? "COLLECTION";
    const has = (got.indexConfig?.indexes ?? []).some((i) => i.queryScope === scope && (i.fields?.[0]?.order ?? i.fields?.[0]?.arrayConfig) === (wi.order ?? wi.arrayConfig));
    if (!has) pending.push(`field ${n} ${scope} ${wi.order ?? wi.arrayConfig} not listed yet`);
  }
  if (want.ttl && !got.ttlConfig) pending.push(`ttl ${n} not listed yet`);
}

if (pending.length) { console.log(`NOT READY (${pending.length}):\n  ${pending.join("\n  ")}`); process.exit(2); }
console.log(`ALL READY: ${live.length} composite, ${fields.size} field configs`);
