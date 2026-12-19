// End-to-end tests against a local `wrangler dev` (real workerd + SQLite Durable Objects).
// Run with: npm test
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { spawn, spawnSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const PORT = Number(process.env.RELAY_TEST_PORT) || 8790 + Math.floor(Math.random() * 100);
const BASE = `http://127.0.0.1:${PORT}`;
const ADMIN = "test-admin-key-123";
const RELAY_KEY = "test-relay-key";
const S = "play.horizonxi.com";
const CODE_RE = /^[0-9A-HJKMNP-TV-Z]{6}$/;
let proc;
let persistDir;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Every simulated player gets their own IP (wrangler dev passes cf-connecting-ip through;
// on Cloudflare the edge sets it).
async function post(path, body, { admin = false, raw, relayKey = RELAY_KEY, ip = "10.0.0.250", v = "2.0.0" } = {}) {
  const headers = { "content-type": "application/json", "cf-connecting-ip": ip };
  if (admin) headers.authorization = `Bearer ${ADMIN}`;
  let payload = raw;
  if (payload === undefined) {
    const b = { ...body };
    if (relayKey !== null) b.relay_key = relayKey;
    if (v !== null && b.v === undefined) b.v = v;
    payload = JSON.stringify(b);
  }
  const res = await fetch(BASE + path, { method: "POST", headers, body: payload });
  return { status: res.status, body: await res.json() };
}

const find = (list, name) => list.find((f) => f.name === name);

function player(name, ip) {
  return { name, ip, token: null, last: 0 };
}

async function register(p, name = p.name) {
  const r = await post("/v2/register", { server: S, name }, { ip: p.ip });
  assert.equal(r.status, 200, JSON.stringify(r.body));
  p.token = r.body.token;
  return r;
}

const auth = (p) => ({ server: S, name: p.name, token: p.token });

// Syncs, waiting out the test relay's 500ms-per-install limit first.
async function sync(p, body = {}) {
  const wait = p.last + 530 - Date.now();
  if (wait > 0) await sleep(wait);
  const r = await post("/v2/sync", { ...auth(p), ...body }, { ip: p.ip });
  p.last = Date.now();
  return r;
}

async function code(p, target) {
  return post("/v2/code", { ...auth(p), target }, { ip: p.ip });
}

async function confirm(p, codeValue, sender) {
  return post("/v2/confirm", { ...auth(p), code: codeValue, sender }, { ip: p.ip });
}

// Links two installs the way the addon does: `from` asks for a code, `to` reports it.
async function link(from, to) {
  const c = await code(from, to.name);
  assert.equal(c.status, 200, JSON.stringify(c.body));
  const r = await confirm(to, c.body.code, from.name);
  assert.equal(r.status, 200, JSON.stringify(r.body));
  assert.equal(r.body.linked, true);
}

before(async () => {
  persistDir = mkdtempSync(join(tmpdir(), "relay-test-"));
  proc = spawn(
    process.execPath,
    [
      fileURLToPath(new URL("../node_modules/wrangler/bin/wrangler.js", import.meta.url)),
      "dev", "--ip", "127.0.0.1", "--port", String(PORT), "--persist-to", persistDir, "--log-level", "warn",
      "--var", `ADMIN_KEY:${ADMIN}`, "--var", `RELAY_KEY:${RELAY_KEY}`,
      "--var", "ONLINE_TTL_S:3", "--var", "MIN_SYNC_MS:500", "--var", "CODE_TTL_S:4",
      "--var", "REG_PER_IP_HOUR:3", "--var", "REQ_PER_IP_MIN:60", "--var", "CODES_PER_DAY:6",
      "--var", "BAD_CODES_PER_IP_HOUR:5", "--var", "ADDS_PER_DAY:20",
      "--var", "INACTIVE_S:3", "--var", "UNLINKED_S:3",
      "--var", "LATEST_ADDON_VERSION:2.0.1", "--var", "UPDATE_URL:https://example.com/friends",
    ],
    {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      windowsHide: true,
      env: { ...process.env, WRANGLER_SEND_METRICS: "false", CI: "1", CLOUDFLARE_CF_FETCH_ENABLED: "false" },
      stdio: ["ignore", "pipe", "pipe"],
      detached: process.platform !== "win32", // own process group, so we can stop wrangler and workerd together
    }
  );
  let log = "";
  proc.stdout.on("data", (d) => (log += d));
  proc.stderr.on("data", (d) => (log += d));
  for (let i = 0; i < 120; i++) {
    try {
      if ((await fetch(`${BASE}/v2/health`)).ok) return;
    } catch {}
    await sleep(500);
  }
  throw new Error("wrangler dev did not start:\n" + log);
});

after(() => {
  if (proc) {
    try {
      if (process.platform === "win32") {
        if (proc.exitCode === null) spawnSync("taskkill.exe", ["/PID", String(proc.pid), "/T", "/F"], { windowsHide: true });
      } else {
        process.kill(-proc.pid, "SIGTERM");
      }
    } catch {}
    proc.stdout.destroy();
    proc.stderr.destroy();
    proc.unref();
  }
  rmSync(persistDir, { recursive: true, force: true, maxRetries: 5 });
});

const anemone = player("Anemone", "10.0.0.1");
const selene = player("Selene", "10.0.0.2");
const bob = player("Bob", "10.0.0.3");
const fake = player("Selene", "10.0.0.66"); // someone else signing up as "Selene"
const laptop = player("Anemone", "10.0.0.11"); // Anemone's second PC
const where = { zone: 245, job: 3, lvl: 75, sjob: 5, slvl: 37 };
const seleneWhere = { zone: 230, job: 6, lvl: 70, sjob: 13, slvl: 35 };

test("health, versions and the relay key", async () => {
  const health = await (await fetch(`${BASE}/v2/health`)).json();
  assert.equal(health.ok, true);
  assert.equal(health.version, "2.2.0");
  assert.equal(health.relay_key_required, true);
  assert.equal(health.min_addon, "2.0.0");
  assert.equal(health.latest_addon, "2.0.1");
  assert.equal(health.update_url, "https://example.com/friends");

  // Addon 1.x endpoints and old or missing versions are told to update.
  let r = await post("/v1/sync", {});
  assert.equal(r.status, 426);
  assert.equal(r.body.error, "update_required");
  assert.equal(r.body.latest_addon, "2.0.1");
  assert.equal((await post("/v2/register", { server: S, name: "Anemone" }, { v: "1.9.9" })).body.error, "update_required");
  assert.equal((await post("/v2/register", { server: S, name: "Anemone" }, { v: null })).body.error, "update_required");
  assert.equal((await post("/v2/register", { server: S, name: "Anemone" }, { v: "two" })).body.error, "update_required");

  // Relay key is required when configured.
  assert.equal((await post("/v2/register", { server: S, name: "Anemone" }, { relayKey: "wrong" })).body.error, "bad_relay_key");
  assert.equal((await post("/v2/register", { server: S, name: "Anemone" }, { relayKey: null })).status, 403);
});

test("registration: names are normalized and not exclusive", async () => {
  const r = await post("/v2/register", { server: "Play.HorizonXI.com", name: "aNEMONE" }, { ip: anemone.ip });
  assert.equal(r.status, 200, JSON.stringify(r.body));
  assert.equal(r.body.name, "Anemone");
  assert.match(r.body.token, /^[0-9A-Z]{32}$/);
  anemone.token = r.body.token;
  await register(selene);
  await register(bob);
  await register(fake); // same name as Selene: allowed, but it can't link with anyone
  assert.notEqual(fake.token, selene.token);
  assert.equal((await post("/v2/register", { server: S, name: "Er1e" })).status, 400);
  assert.equal((await post("/v2/register", { name: "Zed" })).body.error, "bad_server");
});

test("before linking, the relay reveals nothing about anyone", async () => {
  let r = await sync(anemone, { friends: ["Selene", "bob", "Carl", "Anemone"], presence: where });
  assert.equal(r.status, 200, JSON.stringify(r.body));
  assert.equal(find(r.body.friends, "Anemone"), undefined, "you can't friend yourself");
  // Selene and Bob use the addon, Carl doesn't: all three look exactly the same.
  assert.deepEqual(find(r.body.friends, "Selene"), { name: "Selene", linked: false });
  assert.deepEqual(find(r.body.friends, "Bob"), { name: "Bob", linked: false });
  assert.deepEqual(find(r.body.friends, "Carl"), { name: "Carl", linked: false });
  assert.equal(r.body.requests, undefined);
  assert.equal(r.body.interval, 300, "nobody to share with yet: sync rarely");
  assert.equal(r.body.latest, "2.0.1");
  assert.equal(r.body.update_url, "https://example.com/friends");

  // Selene and the fake Selene both add Anemone. Mutual adds alone share nothing.
  r = await sync(selene, { friends: ["Anemone"], presence: seleneWhere });
  assert.deepEqual(find(r.body.friends, "Anemone"), { name: "Anemone", linked: false });
  r = await sync(fake, { friends: ["Anemone"], presence: { zone: 1, job: 1, lvl: 1 } });
  assert.deepEqual(find(r.body.friends, "Anemone"), { name: "Anemone", linked: false });

  // Too-fast sync is rejected.
  r = await post("/v2/sync", { ...auth(anemone), friends: ["Selene"] }, { ip: anemone.ip });
  assert.equal(r.status, 429);
});

test("linking with a code sent by tell", async () => {
  // Anemone asks for a code for Selene.
  const c = await code(anemone, "selene");
  assert.equal(c.status, 200, JSON.stringify(c.body));
  assert.match(c.body.code, CODE_RE);
  assert.equal(c.body.target, "Selene");
  assert.equal(c.body.expires_in, 4);
  assert.equal((await code(anemone, "Anemone")).body.error, "bad_target");

  // A guessed code, the wrong recipient, or the wrong sender doesn't link anything...
  assert.equal((await confirm(fake, "ABCDEF", "Anemone")).body.error, "bad_code");
  assert.equal((await confirm(bob, c.body.code, "Anemone")).body.error, "bad_code", "code was for Selene");
  assert.equal((await confirm(selene, c.body.code, "Bob")).body.error, "bad_code", "tell came from someone else");
  // ...and doesn't burn the real code.
  const ok = await confirm(selene, c.body.code.toLowerCase(), "anemone");
  assert.equal(ok.status, 200, JSON.stringify(ok.body));
  assert.deepEqual(ok.body, { linked: true, name: "Anemone" });
  // One use only: the fake Selene can't reuse it.
  assert.equal((await confirm(fake, c.body.code, "Anemone")).body.error, "bad_code");

  // A newer code replaces the older one for the same friend.
  const c1 = await code(anemone, "Bob");
  const c2 = await code(anemone, "Bob");
  assert.notEqual(c1.body.code, c2.body.code);
  assert.equal((await confirm(bob, c1.body.code, "Anemone")).body.error, "bad_code");

  // Codes expire.
  await sleep(4200);
  assert.equal((await confirm(bob, c2.body.code, "Anemone")).body.error, "code_expired");
});

test("linked + mutual: live status, and only between the real installs", async () => {
  await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  let r = await sync(selene, { friends: ["Anemone"], presence: seleneWhere });
  const a = find(r.body.friends, "Anemone");
  assert.equal(a.linked, true);
  assert.equal(a.sharing, true);
  assert.equal(a.online, true);
  assert.deepEqual([a.zone, a.job, a.lvl, a.sjob, a.slvl], [245, 3, 75, 5, 37]);
  assert.equal(r.body.interval, 60, "a shared friend is online");

  r = await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  const s = find(r.body.friends, "Selene");
  assert.equal(s.sharing, true);
  assert.equal(s.online, true);
  assert.equal(s.zone, 230, "data comes from the real Selene, not the fake one");

  // The fake Selene added Anemone too, but never linked: still nothing.
  r = await sync(fake, { friends: ["Anemone"], presence: { zone: 1 } });
  assert.deepEqual(find(r.body.friends, "Anemone"), { name: "Anemone", linked: false });
});

test("linked but not added back: no status shared", async () => {
  // Bob links with Anemone (Bob sends the tell), but hasn't added Anemone.
  await link(bob, anemone);
  let r = await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  assert.deepEqual(find(r.body.friends, "Bob"), { name: "Bob", linked: true, sharing: false });
  r = await sync(bob, { friends: [], presence: { zone: 100, job: 1, lvl: 50 } });
  assert.deepEqual(r.body.friends, []);

  // Bob adds Anemone: now both see each other.
  r = await sync(bob, { friends: ["Anemone"], presence: { zone: 100, job: 1, lvl: 50 } });
  assert.equal(find(r.body.friends, "Anemone").sharing, true);
  r = await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  assert.equal(find(r.body.friends, "Bob").online, true);
  assert.equal(find(r.body.friends, "Bob").zone, 100);
});

test("appear offline, timeouts, logout, and sync intervals", async () => {
  // Selene hides: Anemone sees her offline.
  await sync(selene, { friends: ["Anemone"], hidden: true });
  let r = await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  assert.equal(find(r.body.friends, "Selene").online, false);

  // Bob logs out: no shared friend is online, so Anemone syncs less often.
  assert.equal((await post("/v2/offline", auth(bob), { ip: bob.ip })).status, 200);
  r = await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  assert.equal(find(r.body.friends, "Bob").online, false);
  assert.equal(r.body.interval, 120);

  // Anemone stops syncing: drops offline for Selene once the timeout passes, keeping zone and last seen.
  const ttlMs = (3 * r.body.interval * 1000) / 60;
  await sleep(ttlMs + 500);
  r = await sync(selene, { friends: ["Anemone"], hidden: true });
  const stale = find(r.body.friends, "Anemone");
  assert.equal(stale.online, false);
  assert.equal(stale.zone, 245);
  assert.ok(stale.last_seen > 0);

  // Explicit offline after logging back in.
  await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  assert.equal((await post("/v2/offline", auth(anemone), { ip: anemone.ip })).status, 200);
  r = await sync(selene, { friends: ["Anemone"], presence: seleneWhere });
  assert.equal(find(r.body.friends, "Anemone").online, false);
});

test("removing a friend stops sharing both ways", async () => {
  let r = await sync(anemone, { friends: ["Bob", "Carl"], presence: where });
  assert.equal(find(r.body.friends, "Selene"), undefined);
  r = await sync(selene, { friends: ["Anemone"], presence: seleneWhere });
  assert.deepEqual(find(r.body.friends, "Anemone"), { name: "Anemone", linked: true, sharing: false });
  r = await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  assert.equal(find(r.body.friends, "Selene").sharing, true, "adding back restores it, no new tell needed");
});

test("a second PC is a separate install that links on its own", async () => {
  await register(laptop);
  let r = await sync(laptop, { friends: ["Selene"], presence: { zone: 50, job: 3, lvl: 75 } });
  assert.deepEqual(find(r.body.friends, "Selene"), { name: "Selene", linked: false });

  await link(laptop, selene);
  r = await sync(laptop, { friends: ["Selene"], presence: { zone: 50, job: 3, lvl: 75 } });
  assert.equal(find(r.body.friends, "Selene").sharing, true);

  // Selene sees one "Anemone": the freshest of the two linked installs.
  await sync(anemone, { friends: ["Selene", "Bob", "Carl"], hidden: true }); // the desktop goes quiet
  r = await sync(selene, { friends: ["Anemone"], presence: seleneWhere });
  const a = find(r.body.friends, "Anemone");
  assert.equal(a.online, true);
  assert.equal(a.zone, 50);
});

test("status messages, online time, and hiding your times", async () => {
  const kai = player("Kai", "10.0.1.1");
  const lia = player("Lia", "10.0.1.2");
  await register(kai);
  await register(lia);
  await sync(kai, { friends: ["Lia"], presence: { zone: 1 } });
  await sync(lia, { friends: ["Kai"], presence: { zone: 2 } });
  await link(kai, lia);

  // A status message is cleaned up (one line) and shown to linked friends with the session start.
  await sync(kai, { friends: ["Lia"], presence: { zone: 1, msg: "  LFG\n   Kuftal  " } });
  let r = await sync(lia, { friends: ["Kai"], presence: { zone: 2 } });
  let k = find(r.body.friends, "Kai");
  assert.equal(k.msg, "LFG Kuftal");
  assert.ok(k.since > 0 && k.since <= r.body.now, JSON.stringify(k));
  const since = k.since;

  // Still online: same session start. Long messages are cut to 40 characters.
  await sleep(1100);
  await sync(kai, { friends: ["Lia"], presence: { zone: 1, msg: "x".repeat(60) } });
  r = await sync(lia, { friends: ["Kai"], presence: { zone: 2 } });
  k = find(r.body.friends, "Kai");
  assert.equal(k.since, since);
  assert.equal(k.msg, "x".repeat(40));

  // No message sent: none shown.
  await sync(kai, { friends: ["Lia"], presence: { zone: 1, msg: 42 } });
  r = await sync(lia, { friends: ["Kai"], presence: { zone: 2 } });
  assert.equal(find(r.body.friends, "Kai").msg, undefined);

  // Hiding your times: friends see online, but not since when.
  await sync(kai, { friends: ["Lia"], presence: { zone: 1, msg: "AFK" }, hide_seen: true });
  r = await sync(lia, { friends: ["Kai"], presence: { zone: 2 } });
  k = find(r.body.friends, "Kai");
  assert.equal(k.online, true);
  assert.equal(k.msg, "AFK");
  assert.equal(k.since, undefined);
  assert.equal(k.last_seen, undefined);

  // ...and when offline, not when they were last on. No message while offline either.
  assert.equal((await post("/v2/offline", auth(kai), { ip: kai.ip })).status, 200);
  r = await sync(lia, { friends: ["Kai"], presence: { zone: 2 } });
  k = find(r.body.friends, "Kai");
  assert.equal(k.online, false);
  assert.equal(k.last_seen, undefined);
  assert.equal(k.msg, undefined);

  // Back on, sharing times again: a new session starts.
  await sleep(1100);
  await sync(kai, { friends: ["Lia"], presence: { zone: 1 } });
  r = await sync(lia, { friends: ["Kai"], presence: { zone: 2 } });
  k = find(r.body.friends, "Kai");
  assert.ok(k.since > since, JSON.stringify(k));
  assert.ok(k.last_seen > 0);

  // Appearing offline ends the session too.
  await sync(kai, { friends: ["Lia"], hidden: true });
  r = await sync(lia, { friends: ["Kai"], presence: { zone: 2 } });
  k = find(r.body.friends, "Kai");
  assert.equal(k.online, false);
  assert.equal(k.since, undefined);
});

test("appearing offline: details you stop sharing are cleared right away", async () => {
  const mia = player("Mia", "10.0.2.1");
  const noa = player("Noa", "10.0.2.2");
  await register(mia);
  await register(noa);
  await sync(mia, { friends: ["Noa"], presence: { zone: 5, job: 3, lvl: 75, sjob: 5, slvl: 37 } });
  await sync(noa, { friends: ["Mia"], presence: { zone: 6 } });
  await link(mia, noa);
  await sync(mia, { friends: ["Noa"], presence: { zone: 5, job: 3, lvl: 75, sjob: 5, slvl: 37 } });

  // Invisible: offline, and the last zone and job stay as "last seen" details (like logging out).
  await sync(mia, { friends: ["Noa"], hidden: true });
  let r = await sync(noa, { friends: ["Mia"], presence: { zone: 6 } });
  let m = find(r.body.friends, "Mia");
  assert.equal(m.online, false);
  assert.deepEqual([m.zone, m.job, m.lvl], [5, 3, 75]);

  // Turning zone sharing off while invisible clears the zone now, not when she's next visible.
  await sync(mia, { friends: ["Noa"], hidden: true, withhold: ["zone"] });
  r = await sync(noa, { friends: ["Mia"], presence: { zone: 6 } });
  m = find(r.body.friends, "Mia");
  assert.equal(m.online, false);
  assert.equal(m.zone, null);
  assert.equal(m.job, 3);

  // ...and job sharing clears job, level and support job.
  await sync(mia, { friends: ["Noa"], hidden: true, withhold: ["zone", "job", "junk", 7] });
  r = await sync(noa, { friends: ["Mia"], presence: { zone: 6 } });
  m = find(r.body.friends, "Mia");
  assert.deepEqual([m.zone, m.job, m.lvl, m.sjob, m.slvl], [null, null, null, null, null]);
  assert.equal(m.online, false);
});

test("unlinking after a block: adding back takes a new tell", async () => {
  const oli = player("Oli", "10.0.3.1");
  const pax = player("Pax", "10.0.3.2");
  await register(oli);
  await register(pax);
  await sync(oli, { friends: ["Pax"], presence: { zone: 1 } });
  await sync(pax, { friends: ["Oli"], presence: { zone: 2 } });
  await link(oli, pax);
  let r = await sync(oli, { friends: ["Pax"], presence: { zone: 1 } });
  assert.equal(find(r.body.friends, "Pax").sharing, true);

  // A code Oli was about to send Pax dies with the link.
  const pending = await code(oli, "Pax");
  assert.equal(pending.status, 200);

  // Oli blocks Pax: the link goes for both of them.
  const u = await post("/v2/unlink", { ...auth(oli), target: "pax" }, { ip: oli.ip });
  assert.equal(u.status, 200, JSON.stringify(u.body));
  assert.deepEqual(u.body, { ok: true });
  r = await sync(pax, { friends: ["Oli"], presence: { zone: 2 } });
  assert.deepEqual(find(r.body.friends, "Oli"), { name: "Oli", linked: false });
  r = await sync(oli, { friends: ["Pax"], presence: { zone: 1 } });
  assert.deepEqual(find(r.body.friends, "Pax"), { name: "Pax", linked: false }, "still listed, but no new tell yet");
  assert.equal((await confirm(pax, pending.body.code, "Oli")).body.error, "bad_code");

  // Linking again works the normal way.
  await link(pax, oli);
  r = await sync(oli, { friends: ["Pax"], presence: { zone: 1 } });
  assert.equal(find(r.body.friends, "Pax").sharing, true);

  // Yourself, bad names, unknown names and bad tokens.
  assert.equal((await post("/v2/unlink", { ...auth(oli), target: "Oli" }, { ip: oli.ip })).body.error, "bad_target");
  assert.equal((await post("/v2/unlink", { ...auth(oli), target: "No Name" }, { ip: oli.ip })).body.error, "bad_target");
  assert.equal((await post("/v2/unlink", { ...auth(oli), target: "Nobody" }, { ip: oli.ip })).status, 200);
  assert.equal((await post("/v2/unlink", { ...auth(oli), token: "0".repeat(32), target: "Pax" }, { ip: oli.ip })).body.error, "not_registered");
});

test("validation", async () => {
  let r = await sync(anemone, { friends: ["Not A Name"] });
  assert.equal(r.body.error, "bad_friend_name");
  const tooMany = Array.from({ length: 201 }, (_, i) => "Abc" + String.fromCharCode(97 + (i % 26)) + String.fromCharCode(97 + Math.floor(i / 26)));
  r = await sync(anemone, { friends: tooMany });
  assert.equal(r.body.error, "too_many_friends");
  r = await sync(anemone, { presence: { zone: 99999 } });
  assert.equal(r.body.error, "bad_field");
  assert.equal((await post("/v2/sync", { ...auth(anemone), token: "nope" })).body.error, "bad_token");
  assert.equal((await post("/v2/sync", { ...auth(anemone), name: "Bob" })).body.error, "bad_token", "token belongs to another character");
  assert.equal((await post("/v2/sync", { ...auth(anemone), token: "0".repeat(32) })).body.error, "not_registered");
  assert.equal((await post("/v2/sync", null, { raw: "{nope" })).status, 400);
  assert.equal((await post("/v2/sync", null, { raw: JSON.stringify({ pad: "x".repeat(9000) }) })).status, 413);
});

test("limits: sign-ups, requests, codes, guesses and adds", async () => {
  // Sign-ups are limited per IP address (3 an hour in this test), not for the whole server.
  const ip = "10.0.0.77";
  for (const name of ["Dana", "Dane", "Dano"]) {
    assert.equal((await post("/v2/register", { server: S, name }, { ip })).status, 200);
  }
  const blocked = await post("/v2/register", { server: S, name: "Dany" }, { ip });
  assert.equal(blocked.status, 429);
  assert.ok(blocked.body.retry_after > 0);
  assert.equal((await post("/v2/register", { server: S, name: "Dany" }, { ip: "10.0.0.78" })).status, 200);

  // Link codes: 6 a day per install in this test.
  const dana = player("Dana", "10.0.0.80");
  await register(dana);
  for (let i = 0; i < 6; i++) assert.equal((await code(dana, "Selene")).status, 200);
  const tooMany = await code(dana, "Selene");
  assert.equal(tooMany.status, 429);
  assert.equal(tooMany.body.error, "too_many_codes");

  // Guessing codes: 5 wrong guesses per IP per hour in this test.
  const eve = player("Eve", "10.0.0.81");
  await register(eve);
  for (let i = 0; i < 5; i++) assert.equal((await confirm(eve, "ABCDE" + i, "Anemone")).body.error, "bad_code");
  assert.equal((await confirm(eve, "ABCDEF", "Anemone")).status, 429);

  // Names added per day: 20 in this test.
  const many = Array.from({ length: 21 }, (_, i) => "Pal" + String.fromCharCode(97 + (i % 26)) + String.fromCharCode(97 + Math.floor(i / 26)));
  let r = await sync(dana, { friends: many.slice(0, 20) });
  assert.equal(r.status, 200, JSON.stringify(r.body));
  r = await sync(dana, { friends: many });
  assert.equal(r.status, 429);
  assert.equal(r.body.error, "too_many_adds");

  // Requests per IP: 60 a minute in this test.
  const flood = "10.0.0.99";
  let last;
  for (let i = 0; i < 61; i++) last = await post("/v2/sync", { ...auth(eve), token: "0".repeat(32) }, { ip: flood });
  assert.equal(last.status, 429);
});

test("deleting your data, admin tools, and cleanup", async () => {
  // Bob deletes his install: his link with Anemone goes with it.
  assert.equal((await post("/v2/unregister", auth(bob), { ip: bob.ip })).body.ok, true);
  let r = await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  assert.deepEqual(find(r.body.friends, "Bob"), { name: "Bob", linked: false });

  // Admin key required.
  assert.equal((await post("/v2/admin", { server: S, action: "info" })).status, 401);
  const info = await post("/v2/admin", { server: S, action: "info" }, { admin: true });
  assert.equal(info.status, 200, JSON.stringify(info.body));
  assert.ok(info.body.installs >= 5 && info.body.characters >= 4 && info.body.links >= 2, JSON.stringify(info.body));

  // Purge removes every install of a name (here: the real and the fake Selene).
  const purged = await post("/v2/admin", { server: S, action: "purge", name: "selene" }, { admin: true });
  assert.equal(purged.body.purged, 2);
  r = await sync(anemone, { friends: ["Selene", "Bob", "Carl"], presence: where });
  assert.deepEqual(find(r.body.friends, "Selene"), { name: "Selene", linked: false });
  assert.equal((await sync(selene, { friends: [] })).body.error, "not_registered");

  // Cleanup deletes installs that stopped syncing (3 seconds in this test, 90 days for real).
  // The relay counts whole seconds, so wait well past 3 to be sure the gap rounds to more than 3.
  await sleep(4500);
  const fresh = player("Fred", "10.0.0.90");
  await register(fresh);
  const cleaned = await post("/v2/admin", { server: S, action: "cleanup" }, { admin: true });
  assert.ok(cleaned.body.removed >= 3, JSON.stringify(cleaned.body));
  assert.equal((await sync(anemone, { friends: [] })).body.error, "not_registered");
  assert.equal((await sync(fresh, { friends: [] })).status, 200, "recent installs are kept");
});
