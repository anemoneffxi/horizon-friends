// Horizon Friends relay (v2)
// A tiny presence service for the Ashita v4 "friends" addon.
//
// Model: mutual friends, confirmed in game.
//   - Each install of the addon registers a character name and gets a private token.
//     Names are not exclusive: a second PC or a reinstall just registers again.
//   - Every sync (about once a minute) sends: my presence + my full friends list.
//   - Two installs are "linked" only after one in-game /tell: install A asks for a
//     one-time code for character B, the player sends it to B by /tell, and B's
//     addon (which saw the tell arrive from A's character) reports it back.
//     Nobody can link with you without that tell, so a fake sign-up under your
//     name, or a friend's name, sees nothing.
//   - I see a friend's live status only if our installs are linked AND we have
//     both added each other. Before that, the relay says nothing about them,
//     not even whether they use the addon.
//
// Each game server gets its own Durable Object (keyed by the server host the
// addon reads from Ashita's boot config), so characters from different servers
// never mix, even if they share a name.

import { DurableObject } from "cloudflare:workers";

const VERSION = "2.2.0";
const DAY_S = 86400;
const MAX_BODY_BYTES = 8192;
const MAX_FRIENDS = 200;
const MAX_MSG = 40; // status message length, in characters

// Tunable with [vars] in wrangler.toml (all whole numbers).
const DEFAULTS = {
  ONLINE_TTL_S: 150, // seconds without a sync before someone shows offline (at the normal interval)
  MIN_SYNC_MS: 15000, // fastest one install may sync
  INTERVAL_S: 60, // suggested sync interval while a friend you share with is online
  IDLE_INTERVAL_S: 120, // ...while you share with friends but none are online
  LONELY_INTERVAL_S: 300, // ...while you aren't sharing with anyone yet
  CODE_TTL_S: 3600, // how long a link code stays valid
  CODES_PER_DAY: 30, // link codes one install may request per day
  REG_PER_IP_HOUR: 10, // new installs per IP address per hour
  REG_PER_HOUR: 2000, // new installs per game server per hour (safety valve)
  REQ_PER_IP_MIN: 120, // requests per IP address per minute
  BAD_CODES_PER_IP_HOUR: 30, // wrong link codes per IP address per hour
  ADDS_PER_DAY: 300, // names one install may add to its list per day
  MAX_INSTALLS: 50000, // per game server
  INACTIVE_DAYS: 90, // delete installs that haven't synced in this long
  UNLINKED_DAYS: 14, // ...or this long, if they never linked with anyone
};

const DEFAULT_MIN_ADDON = "2.0.0";

const NAME_RE = /^[A-Za-z]{3,15}$/;
const SERVER_RE = /^[a-z0-9][a-z0-9.:-]{0,63}$/;
const TOKEN_RE = /^[0-9A-Z]{32}$/;
const CODE_RE = /^[0-9A-HJKMNP-TV-Z]{6}$/;
const VERSION_RE = /^(\d{1,4})\.(\d{1,4})\.(\d{1,4})$/;
const B32 = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"; // Crockford base32, no I/L/O/U

class HttpError extends Error {
  constructor(status, code, extra = {}) {
    super(code);
    this.status = status;
    this.code = code;
    this.extra = extra;
  }
}

function reply(status, body) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

function randomB32(length) {
  const bytes = new Uint8Array(length);
  crypto.getRandomValues(bytes);
  let out = "";
  for (const b of bytes) out += B32[b & 31]; // 256 / 32 = 8, so this stays uniform
  return out;
}

async function sha256Hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function safeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  const enc = new TextEncoder();
  return crypto.subtle.timingSafeEqual(enc.encode(a), enc.encode(b));
}

function normName(value, code = "bad_name") {
  if (typeof value !== "string" || !NAME_RE.test(value)) throw new HttpError(400, code);
  return value[0].toUpperCase() + value.slice(1).toLowerCase();
}

function normServer(value) {
  if (typeof value !== "string") throw new HttpError(400, "bad_server");
  const s = value.trim().toLowerCase();
  if (!SERVER_RE.test(s)) throw new HttpError(400, "bad_server");
  return s;
}

function normToken(value) {
  const s = String(value ?? "").toUpperCase();
  if (!TOKEN_RE.test(s)) throw new HttpError(403, "bad_token");
  return s;
}

// A status message: one line, no control characters, at most MAX_MSG characters.
function cleanMsg(value) {
  if (typeof value !== "string") return null;
  const s = value.replace(/[\u0000-\u001f\u007f]/g, " ").replace(/\s+/g, " ").trim();
  if (!s) return null;
  return Array.from(s).slice(0, MAX_MSG).join("");
}

function optInt(value, lo, hi) {
  if (value === undefined || value === null) return null;
  if (!Number.isInteger(value) || value < lo || value > hi) throw new HttpError(400, "bad_field");
  return value;
}

function envInt(env, key, fallback) {
  const n = Number(env?.[key]);
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : fallback;
}

function parseVersion(v) {
  const m = typeof v === "string" ? v.match(VERSION_RE) : null;
  return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : null;
}

function versionAtLeast(v, min) {
  const a = parseVersion(v);
  const b = parseVersion(min);
  if (!a || !b) return false;
  for (let i = 0; i < 3; i++) if (a[i] !== b[i]) return a[i] > b[i];
  return true;
}

// Which addon versions the relay accepts, and which one is current.
function versionInfo(env) {
  const min = parseVersion(env?.MIN_ADDON_VERSION) ? env.MIN_ADDON_VERSION : DEFAULT_MIN_ADDON;
  let latest = parseVersion(env?.LATEST_ADDON_VERSION) ? env.LATEST_ADDON_VERSION : min;
  if (!versionAtLeast(latest, min)) latest = min;
  const url = typeof env?.UPDATE_URL === "string" && /^https:\/\/\S{1,200}$/.test(env.UPDATE_URL) ? env.UPDATE_URL : "";
  return { min_addon: min, latest_addon: latest, update_url: url };
}

async function readJson(request) {
  const declared = Number(request.headers.get("content-length") || 0);
  if (declared > MAX_BODY_BYTES) throw new HttpError(413, "too_large");
  const text = await request.text();
  if (text.length > MAX_BODY_BYTES) throw new HttpError(413, "too_large");
  if (text.length === 0) return {};
  try {
    const parsed = JSON.parse(text);
    if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error();
    return parsed;
  } catch {
    throw new HttpError(400, "bad_json");
  }
}

function requireAdmin(request, env) {
  if (!env.ADMIN_KEY) throw new HttpError(503, "admin_key_not_set");
  const header = request.headers.get("authorization") || "";
  const match = header.match(/^Bearer\s+(\S+)\s*$/i);
  if (!match || !safeEqual(match[1], env.ADMIN_KEY)) throw new HttpError(401, "unauthorized");
}

// Optional shared key. Anyone with the addon has it, so it only keeps out casual traffic.
function requireRelayKey(body, env) {
  if (!env.RELAY_KEY) return;
  if (!safeEqual(String(body.relay_key ?? ""), env.RELAY_KEY)) throw new HttpError(403, "bad_relay_key");
}

const ACTIONS = {
  "/v2/register": "register",
  "/v2/sync": "sync",
  "/v2/code": "code",
  "/v2/confirm": "confirm",
  "/v2/offline": "offline",
  "/v2/unlink": "unlink",
  "/v2/unregister": "unregister",
  "/v2/admin": "admin",
};

async function route(request, env) {
  const url = new URL(request.url);
  const path = url.pathname.replace(/\/+$/, "");
  const versions = versionInfo(env);

  if ((path === "/v2/health" || path === "/v1/health") && request.method === "GET") {
    return reply(200, { ok: true, version: VERSION, relay_key_required: Boolean(env.RELAY_KEY), ...versions });
  }
  if (request.method !== "POST") throw new HttpError(request.method === "GET" ? 404 : 405, "not_found");
  if (path.startsWith("/v1/")) throw new HttpError(426, "update_required", versions); // addon 1.x

  const action = ACTIONS[path];
  if (!action) throw new HttpError(404, "not_found");

  const body = await readJson(request);
  if (action === "admin") {
    requireAdmin(request, env);
  } else {
    requireRelayKey(body, env);
    if (!versionAtLeast(body.v, versions.min_addon)) throw new HttpError(426, "update_required", versions);
  }

  const server = normServer(body.server);
  const stub = env.SERVERS.get(env.SERVERS.idFromName(`server:${server}`));
  // Set by Cloudflare for every request. Only used in memory for rate limits, never stored.
  const ip = request.headers.get("cf-connecting-ip") || "local";
  const res = await stub[action](body, { ip });
  return reply(res.status, res.body);
}

export default {
  async fetch(request, env) {
    try {
      return await route(request, env);
    } catch (err) {
      if (err instanceof HttpError) return reply(err.status, { error: err.code, ...err.extra });
      console.error("relay error", err);
      return reply(500, { error: "internal" });
    }
  },
};

// Fixed-window counters, kept in memory only (they reset when the object restarts).
class Limits {
  constructor() {
    this.windows = new Map();
  }

  window(kind, key, windowS) {
    const now = Date.now();
    const id = `${kind}:${key}`;
    let w = this.windows.get(id);
    if (!w || now - w.start >= windowS * 1000) {
      w = { start: now, count: 0, ms: windowS * 1000 };
      this.windows.set(id, w);
      if (this.windows.size > 20000) {
        for (const [k, old] of this.windows) if (now - old.start >= old.ms) this.windows.delete(k);
      }
    }
    return w;
  }

  static wait(w) {
    return Math.max(1, Math.ceil((w.start + w.ms - Date.now()) / 1000));
  }

  // Counts `amount` and returns 0, or returns the seconds to wait if that would go over `max`.
  hit(kind, key, windowS, max, amount = 1) {
    const w = this.window(kind, key, windowS);
    if (w.count + amount > max) return Limits.wait(w);
    w.count += amount;
    return 0;
  }

  // Like hit(), but only checks.
  over(kind, key, windowS, max) {
    const w = this.window(kind, key, windowS);
    return w.count >= max ? Limits.wait(w) : 0;
  }
}

// One instance per game server. All state lives in this object's SQLite DB.
export class GameServer extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.cfg = {};
    for (const [key, value] of Object.entries(DEFAULTS)) this.cfg[key] = envInt(env, key, value);
    this.inactiveS = envInt(env, "INACTIVE_S", this.cfg.INACTIVE_DAYS * DAY_S);
    this.unlinkedS = envInt(env, "UNLINKED_S", this.cfg.UNLINKED_DAYS * DAY_S);
    this.versions = versionInfo(env);
    this.salt = randomB32(16);
    this.limits = new Limits();
    this.lastSync = new Map(); // install id -> ms (memory only, no storage writes)
    this.lastOffline = new Map();
    ctx.blockConcurrencyWhile(async () => {
      this.ensureSchema();
      if ((await ctx.storage.getAlarm()) === null) await ctx.storage.setAlarm(Date.now() + DAY_S * 1000);
    });
  }

  ensureSchema() {
    // Relay 1.x tables (names were exclusive, nothing was verified). Their data isn't carried over.
    this.sql.exec("DROP TABLE IF EXISTS players");
    this.sql.exec("DROP TABLE IF EXISTS friends");

    this.sql.exec(`CREATE TABLE IF NOT EXISTS installs (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL,
      token_hash TEXT NOT NULL UNIQUE,
      created_at INTEGER NOT NULL,
      last_sync INTEGER NOT NULL DEFAULT 0,
      last_seen INTEGER NOT NULL DEFAULT 0,
      online_until INTEGER NOT NULL DEFAULT 0,
      zone INTEGER, job INTEGER, lvl INTEGER, sjob INTEGER, slvl INTEGER,
      online_since INTEGER NOT NULL DEFAULT 0,
      msg TEXT,
      hide_seen INTEGER NOT NULL DEFAULT 0
    )`);
    // Relay 2.0 databases: add the 2.1 columns in place (an error just means it's already there).
    for (const column of ["online_since INTEGER NOT NULL DEFAULT 0", "msg TEXT", "hide_seen INTEGER NOT NULL DEFAULT 0"]) {
      try {
        this.sql.exec(`ALTER TABLE installs ADD COLUMN ${column}`);
      } catch {}
    }
    this.sql.exec("CREATE INDEX IF NOT EXISTS installs_by_name ON installs (name)");
    // An install's friends list (character names).
    this.sql.exec(`CREATE TABLE IF NOT EXISTS lists (
      install INTEGER NOT NULL,
      friend TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (install, friend)
    )`);
    // Two installs that confirmed each other with an in-game tell (a < b).
    this.sql.exec(`CREATE TABLE IF NOT EXISTS links (
      a INTEGER NOT NULL,
      b INTEGER NOT NULL,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (a, b)
    )`);
    this.sql.exec("CREATE INDEX IF NOT EXISTS links_by_b ON links (b)");
    // One-time link codes: issuer install -> target character name.
    this.sql.exec(`CREATE TABLE IF NOT EXISTS codes (
      code TEXT PRIMARY KEY,
      issuer INTEGER NOT NULL,
      target TEXT NOT NULL,
      expires_at INTEGER NOT NULL
    )`);
    this.sql.exec("CREATE INDEX IF NOT EXISTS codes_by_issuer ON codes (issuer, target)");
    this.installCount = this.sql.exec("SELECT COUNT(*) AS n FROM installs").one().n;
  }

  async run(fn) {
    try {
      return { status: 200, body: await fn() };
    } catch (err) {
      if (err instanceof HttpError) return { status: err.status, body: { error: err.code, ...err.extra } };
      throw err;
    }
  }

  // Per-IP request budget. Returns a short hash of the IP (the address itself isn't kept).
  async guard(meta) {
    const ip = (await sha256Hex(this.salt + String(meta?.ip ?? "local"))).slice(0, 20);
    const wait = this.limits.hit("req", ip, 60, this.cfg.REQ_PER_IP_MIN);
    if (wait) throw new HttpError(429, "slow_down", { retry_after: wait });
    return ip;
  }

  async install(body) {
    const name = normName(body.name);
    const token = normToken(body.token);
    const row = this.sql.exec("SELECT * FROM installs WHERE token_hash = ?", await sha256Hex(token)).toArray()[0];
    if (!row) throw new HttpError(404, "not_registered");
    if (row.name !== name) throw new HttpError(403, "bad_token");
    return row;
  }

  // Replace an install's friends list with the one the addon sent (writes only the differences).
  setFriends(me, list, nowS) {
    if (!Array.isArray(list)) throw new HttpError(400, "bad_friends");
    if (list.length > MAX_FRIENDS) throw new HttpError(400, "too_many_friends", { max: MAX_FRIENDS });
    const wanted = new Set();
    for (const n of list) {
      const name = normName(n, "bad_friend_name");
      if (name !== me.name) wanted.add(name);
    }
    const existing = new Set(
      this.sql.exec("SELECT friend FROM lists WHERE install = ?", me.id).toArray().map((r) => r.friend)
    );
    const adds = [...wanted].filter((name) => !existing.has(name));
    if (adds.length) {
      const wait = this.limits.hit("adds", me.id, DAY_S, this.cfg.ADDS_PER_DAY, adds.length);
      if (wait) throw new HttpError(429, "too_many_adds", { retry_after: wait });
    }
    for (const name of adds) {
      this.sql.exec("INSERT INTO lists (install, friend, created_at) VALUES (?, ?, ?)", me.id, name, nowS);
    }
    for (const name of existing) {
      if (!wanted.has(name)) this.sql.exec("DELETE FROM lists WHERE install = ? AND friend = ?", me.id, name);
    }
  }

  // What this install may see about each name on its list.
  statuses(me, nowS) {
    const rows = this.sql
      .exec(
        `SELECT l.friend AS name, u.id AS uid, u.last_seen, u.online_until, u.zone, u.job, u.lvl, u.sjob, u.slvl,
                u.online_since, u.msg, u.hide_seen,
                EXISTS (SELECT 1 FROM lists x WHERE x.install = u.id AND x.friend = ?) AS lists_me
           FROM lists l
           LEFT JOIN installs u
             ON u.name = l.friend
            AND EXISTS (SELECT 1 FROM links k WHERE k.a = MIN(u.id, ?) AND k.b = MAX(u.id, ?))
          WHERE l.install = ?
          ORDER BY l.friend`,
        me.name,
        me.id,
        me.id,
        me.id
      )
      .toArray();

    const byName = new Map();
    for (const r of rows) {
      let f = byName.get(r.name);
      if (!f) {
        f = { name: r.name, linked: false };
        byName.set(r.name, f);
      }
      if (r.uid === null) continue;
      f.linked = true;
      if (!r.lists_me) continue;
      // A friend can have more than one linked install (two PCs): show the freshest.
      const online = r.online_until > nowS;
      const best = f.best;
      if (!best || (online && !f.online) || (online === f.online && r.last_seen > best.last_seen)) {
        f.best = r;
        f.online = online;
      }
    }

    return [...byName.values()].map((f) => {
      if (!f.linked) return { name: f.name, linked: false };
      if (!f.best) return { name: f.name, linked: true, sharing: false };
      const b = f.best;
      const out = { name: f.name, linked: true, sharing: true, online: f.online, zone: b.zone, job: b.job, lvl: b.lvl, sjob: b.sjob, slvl: b.slvl };
      // Players can hide their online times: then friends get just online or offline.
      if (!b.hide_seen) {
        out.last_seen = b.last_seen;
        if (f.online && b.online_since > 0) out.since = b.online_since;
      }
      if (f.online && b.msg) out.msg = b.msg;
      return out;
    });
  }

  parsePresence(body) {
    if (body.hidden === true || !body.presence || typeof body.presence !== "object") return null;
    const p = body.presence;
    return {
      zone: optInt(p.zone, 0, 1023),
      job: optInt(p.job, 0, 31),
      lvl: optInt(p.lvl, 0, 99),
      sjob: optInt(p.sjob, 0, 31),
      slvl: optInt(p.slvl, 0, 99),
      msg: cleanMsg(p.msg),
    };
  }

  writePresence(me, body, presence, nowS, ttl) {
    const staleSync = nowS - me.last_sync >= 3600; // last_sync only drives cleanup, so hourly is enough
    const hideSeen = body.hide_seen === true ? 1 : 0;
    if (presence) {
      // Keep the session start while they stay online; a new session starts after being offline.
      const since = me.online_until > nowS && me.online_since > 0 ? me.online_since : nowS;
      this.sql.exec(
        `UPDATE installs SET last_seen = ?, last_sync = ?, online_until = ?, online_since = ?,
                zone = ?, job = ?, lvl = ?, sjob = ?, slvl = ?, msg = ?, hide_seen = ?
          WHERE id = ?`,
        nowS, nowS, nowS + ttl, since,
        presence.zone, presence.job, presence.lvl, presence.sjob, presence.slvl, presence.msg, hideSeen, me.id
      );
      return;
    }
    // No presence (appearing offline). The last zone and job stay as "last seen" details,
    // except ones the player has stopped sharing: those go now, not when they're next visible.
    const sets = [];
    const args = [];
    let touch = staleSync;
    if (body.hidden === true && me.online_until > nowS) {
      sets.push("online_until = 0", "online_since = 0", "last_seen = ?");
      args.push(nowS);
      touch = true;
    }
    const withhold = Array.isArray(body.withhold) ? body.withhold : [];
    if (withhold.includes("zone") && me.zone !== null) sets.push("zone = NULL");
    if (withhold.includes("job") && [me.job, me.lvl, me.sjob, me.slvl].some((v) => v !== null)) {
      sets.push("job = NULL", "lvl = NULL", "sjob = NULL", "slvl = NULL");
    }
    if (!sets.length && !touch && me.hide_seen === hideSeen) return; // nothing changed: no write
    sets.push("last_sync = ?", "hide_seen = ?");
    args.push(touch ? nowS : me.last_sync, hideSeen, me.id);
    this.sql.exec(`UPDATE installs SET ${sets.join(", ")} WHERE id = ?`, ...args);
  }

  async register(body, meta) {
    return this.run(async () => {
      const ip = await this.guard(meta);
      const name = normName(body.name);
      let wait = this.limits.hit("reg-ip", ip, 3600, this.cfg.REG_PER_IP_HOUR);
      if (wait) throw new HttpError(429, "slow_down", { retry_after: wait });
      wait = this.limits.hit("reg", "all", 3600, this.cfg.REG_PER_HOUR);
      if (wait) throw new HttpError(429, "slow_down", { retry_after: Math.min(wait, 600) });
      if (this.installCount >= this.cfg.MAX_INSTALLS) throw new HttpError(503, "relay_full");
      const token = randomB32(32);
      const nowS = Math.floor(Date.now() / 1000);
      this.sql.exec(
        "INSERT INTO installs (name, token_hash, created_at, last_sync) VALUES (?, ?, ?, ?)",
        name,
        await sha256Hex(token),
        nowS,
        nowS
      );
      this.installCount++;
      return { name, token };
    });
  }

  async sync(body, meta) {
    return this.run(async () => {
      await this.guard(meta);
      const me = await this.install(body);
      const nowMs = Date.now();
      const nowS = Math.floor(nowMs / 1000);
      const last = this.lastSync.get(me.id) || 0;
      if (nowMs - last < this.cfg.MIN_SYNC_MS) {
        throw new HttpError(429, "slow_down", { retry_after: Math.ceil((this.cfg.MIN_SYNC_MS - (nowMs - last)) / 1000) });
      }
      const presence = this.parsePresence(body);
      if (body.friends !== undefined) this.setFriends(me, body.friends, nowS);

      const friends = this.statuses(me, nowS);
      // Sync less often when there's nothing to watch.
      const shared = friends.filter((f) => f.sharing);
      const interval = shared.some((f) => f.online)
        ? this.cfg.INTERVAL_S
        : shared.length
          ? this.cfg.IDLE_INTERVAL_S
          : this.cfg.LONELY_INTERVAL_S;
      const ttl = Math.max(1, Math.round((this.cfg.ONLINE_TTL_S * interval) / this.cfg.INTERVAL_S));
      this.writePresence(me, body, presence, nowS, ttl);
      this.lastSync.set(me.id, nowMs);

      const out = { now: nowS, interval, friends, latest: this.versions.latest_addon };
      if (this.versions.update_url) out.update_url = this.versions.update_url;
      return out;
    });
  }

  // Step 1 of linking: a one-time code this install's player sends to `target` by /tell.
  async code(body, meta) {
    return this.run(async () => {
      const ip = await this.guard(meta);
      const me = await this.install(body);
      const target = normName(body.target, "bad_target");
      if (target === me.name) throw new HttpError(400, "bad_target");
      let wait = this.limits.hit("codes", me.id, DAY_S, this.cfg.CODES_PER_DAY);
      if (wait) throw new HttpError(429, "too_many_codes", { retry_after: wait });
      wait = this.limits.hit("codes-ip", ip, 3600, this.cfg.CODES_PER_DAY * 2);
      if (wait) throw new HttpError(429, "too_many_codes", { retry_after: wait });

      const nowS = Math.floor(Date.now() / 1000);
      this.sql.exec("DELETE FROM codes WHERE issuer = ? AND target = ?", me.id, target); // newest code wins
      let code = null;
      for (let i = 0; i < 5 && code === null; i++) {
        const c = randomB32(6);
        if (!this.sql.exec("SELECT 1 FROM codes WHERE code = ?", c).toArray().length) code = c;
      }
      if (code === null) throw new HttpError(503, "busy");
      this.sql.exec(
        "INSERT INTO codes (code, issuer, target, expires_at) VALUES (?, ?, ?, ?)",
        code,
        me.id,
        target,
        nowS + this.cfg.CODE_TTL_S
      );
      return { code, target, expires_in: this.cfg.CODE_TTL_S };
    });
  }

  // Step 2 of linking: the target's addon saw the code arrive in a tell from `sender`.
  async confirm(body, meta) {
    return this.run(async () => {
      const ip = await this.guard(meta);
      const me = await this.install(body);
      let wait = this.limits.over("bad-codes", ip, 3600, this.cfg.BAD_CODES_PER_IP_HOUR);
      if (wait) throw new HttpError(429, "slow_down", { retry_after: wait });
      const bad = () => {
        this.limits.hit("bad-codes", ip, 3600, Number.MAX_SAFE_INTEGER);
        return new HttpError(404, "bad_code");
      };

      const sender = normName(body.sender, "bad_sender");
      const code = String(body.code ?? "").toUpperCase();
      if (!CODE_RE.test(code)) throw bad();
      const row = this.sql.exec("SELECT * FROM codes WHERE code = ?", code).toArray()[0];
      if (!row || row.target !== me.name) throw bad();
      const nowS = Math.floor(Date.now() / 1000);
      if (row.expires_at <= nowS) {
        this.sql.exec("DELETE FROM codes WHERE code = ?", code);
        throw new HttpError(410, "code_expired");
      }
      const issuer = this.sql.exec("SELECT id, name FROM installs WHERE id = ?", row.issuer).toArray()[0];
      if (!issuer || issuer.name !== sender) throw bad();

      this.sql.exec("DELETE FROM codes WHERE code = ?", code);
      this.sql.exec(
        "INSERT OR IGNORE INTO links (a, b, created_at) VALUES (?, ?, ?)",
        Math.min(issuer.id, me.id),
        Math.max(issuer.id, me.id),
        nowS
      );
      return { linked: true, name: issuer.name };
    });
  }

  async offline(body, meta) {
    return this.run(async () => {
      await this.guard(meta);
      const me = await this.install(body);
      const nowMs = Date.now();
      if (nowMs - (this.lastOffline.get(me.id) || 0) < 5000) throw new HttpError(429, "slow_down", { retry_after: 5 });
      this.lastOffline.set(me.id, nowMs);
      const nowS = Math.floor(nowMs / 1000);
      if (me.online_until > nowS) {
        this.sql.exec("UPDATE installs SET online_until = 0, online_since = 0, last_seen = ? WHERE id = ?", nowS, me.id);
      }
      return { ok: true };
    });
  }

  // After a block: this install stops being linked with every install of `target`, and link
  // codes between them are dropped. Linking again takes a new tell. (Removing someone from
  // your list keeps the link, so adding them back needs no new tell; a block doesn't.)
  async unlink(body, meta) {
    return this.run(async () => {
      await this.guard(meta);
      const me = await this.install(body);
      const target = normName(body.target, "bad_target");
      if (target === me.name) throw new HttpError(400, "bad_target");
      const ids = this.sql.exec("SELECT id FROM installs WHERE name = ?", target).toArray().map((r) => r.id);
      for (const id of ids) {
        this.sql.exec("DELETE FROM links WHERE a = ? AND b = ?", Math.min(id, me.id), Math.max(id, me.id));
        this.sql.exec("DELETE FROM codes WHERE issuer = ? AND target = ?", id, me.name);
      }
      this.sql.exec("DELETE FROM codes WHERE issuer = ? AND target = ?", me.id, target);
      return { ok: true };
    });
  }

  // A player deleting this install's data (name, token, friends list, links).
  async unregister(body, meta) {
    return this.run(async () => {
      await this.guard(meta);
      const me = await this.install(body);
      this.deleteInstalls([me.id]);
      return { ok: true };
    });
  }

  deleteInstalls(ids) {
    for (const id of ids) {
      this.sql.exec("DELETE FROM lists WHERE install = ?", id);
      this.sql.exec("DELETE FROM links WHERE a = ? OR b = ?", id, id);
      this.sql.exec("DELETE FROM codes WHERE issuer = ?", id);
      this.sql.exec("DELETE FROM installs WHERE id = ?", id);
      this.lastSync.delete(id);
      this.lastOffline.delete(id);
    }
    this.installCount = Math.max(0, this.installCount - ids.length);
  }

  // Deletes installs that stopped syncing, and expired codes.
  cleanup(nowS) {
    const ids = this.sql
      .exec(
        `SELECT id FROM installs
          WHERE last_sync < ?
             OR (last_sync < ? AND NOT EXISTS (SELECT 1 FROM links WHERE a = installs.id OR b = installs.id))`,
        nowS - this.inactiveS,
        nowS - this.unlinkedS
      )
      .toArray()
      .map((r) => r.id);
    this.deleteInstalls(ids);
    this.sql.exec("DELETE FROM codes WHERE expires_at <= ?", nowS);
    this.installCount = this.sql.exec("SELECT COUNT(*) AS n FROM installs").one().n;
    return { removed: ids.length };
  }

  async alarm() {
    this.cleanup(Math.floor(Date.now() / 1000));
    await this.ctx.storage.setAlarm(Date.now() + DAY_S * 1000);
  }

  // Only reachable after the Worker checked the admin key.
  async admin(body) {
    return this.run(async () => {
      const nowS = Math.floor(Date.now() / 1000);
      switch (body.action) {
        case "info":
          return {
            installs: this.installCount,
            characters: this.sql.exec("SELECT COUNT(DISTINCT name) AS n FROM installs").one().n,
            online: this.sql.exec("SELECT COUNT(DISTINCT name) AS n FROM installs WHERE online_until > ?", nowS).one().n,
            links: this.sql.exec("SELECT COUNT(*) AS n FROM links").one().n,
          };
        case "purge":
        case "release": {
          // Deletes every install of a character (e.g. someone asks for their data to be removed).
          const name = normName(body.name);
          const ids = this.sql.exec("SELECT id FROM installs WHERE name = ?", name).toArray().map((r) => r.id);
          this.deleteInstalls(ids);
          return { purged: ids.length, name };
        }
        case "cleanup":
          return this.cleanup(nowS);
        default:
          throw new HttpError(400, "bad_action");
      }
    });
  }
}
