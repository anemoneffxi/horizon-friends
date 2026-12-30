--[[
* friends - live status through your relay (optional, off unless enabled).
*
* While you're logged in, about once a minute (less often when there's nothing
* to watch), this sends the relay: your character name, your friends list, and
* (unless you appear offline) your zone and job/level (each can be turned off), and
* your status message if you set one.
* It gets back live status for friends who added you back AND whose install is
* linked with yours. Linking takes one /tell: you send a friend a one-time code,
* their addon sees it arrive from your character and confirms it with the relay.
* Requests advance a step at a time from the frame callback.
--]]

local json = require('json');
local clock = require('socket').gettime;
local http = require('fl_http');
local util = require('fl_util');

local relay = {};
relay.__index = relay;

local MIN_GAP = 16;    -- the relay accepts one sync per install every 15s
local JOB_GRACE = 5;   -- allow the job fields to load after a zone transition
local FAST_POLL = 20;  -- sync this often while waiting for a friend to confirm your code...
local FAST_FOR = 180;  -- ...for this long after you got the code
local MAX_JOBS = 5;
local MAX_FRIENDS = 200; -- the relay's list limit (a relay can report a lower one)

local CAFILE_MISSING = "cacert.pem is missing from the addon folder, so live status can't check that it's really talking to your relay. Reinstall the addon to get it back.";

-- Messages for link requests that fail.
local JOB_ERRORS = {
    bad_code       = "That link code isn't valid anymore (a newer one may have replaced it).",
    code_expired   = 'That link code expired.',
    too_many_codes = "You've asked for a lot of link codes today. Try again later.",
    bad_target     = "That isn't a character name you can link with.",
    bad_sender     = "That tell didn't come from a valid character name.",
    slow_down      = 'The relay is busy. Try again in a moment.',
    not_registered = 'Still connecting to the relay. Try again in a moment.',
    bad_token      = 'Still connecting to the relay. Try again in a moment.',
    bad_relay_key  = 'The relay key is missing or wrong. Set it with /fl relay key <key>.',
}

local function update_text(body, have)
    local s = ('This version of the friends addon (%s) is too old for the relay. Please update to %s or newer.')
        :format(tostring(have), tostring(body.min_addon or 'the latest version'));
    if (type(body.update_url) == 'string' and body.update_url ~= '') then s = s .. ' Download: ' .. body.update_url; end
    return s;
end

-- Who we sync as: relay address, game server and character. A token belongs to all three.
local function identity_of(url, server, name) return url .. '|' .. server .. '|' .. name; end
local function split_identity(id)
    if (id == nil) then return nil; end
    return id:match('^(.-)|(.-)|(.+)$');
end

-- Friends show online on the relay for about 2.5 sync intervals after their last sync, so
-- once our own last good sync is older than that, we can't vouch for anyone being on.
local function stale_after(interval) return math.floor(interval * 2.5) + 15; end

function relay.new(opts)
    return setmetatable({
        opts = opts,        -- { version, cafile, notify = function(kind, name, info) }
        statuses = {},      -- name -> { linked, sharing, online, last_seen, zone, job, lvl, sjob, slvl }
        pending = {},       -- name -> { kind = 'ready' | 'sent' | 'confirmed', code, t, expires }
        jobs = {},          -- queued link requests (codes and confirmations)
        state = 'off',      -- off | waiting | connecting | ok | error
        message = nil,
        last_ok = 0,
        history = {}, -- three aggregate reply summaries, newest first, for /fl diagnose
        last_start = 0,
        next_sync = 0,
        interval = 60,
        failures = 0,
        reregs = 0,
        identity = nil,     -- "address|server|Name" currently being synced
        online_as = nil,    -- identity we last told the relay was online
        blocked = nil,      -- identity we stopped retrying (needs /fl relay retry)
        first_sync = true,
        update = nil,       -- { latest, url } once the relay says a newer addon is out
        poked = false,      -- something changed while a sync was on its way: send another soon
        stale = false,      -- statuses are older than the relay can vouch for (relay unreachable)
        capped = nil,       -- { sent, total } when the list is over the relay's limit
        max_friends = nil,  -- a lower limit the relay told us about
        unlink_check = false, -- look for links to remove after a block (see store:queue_unlink)
        unlinking = false,
        now = 0,
    }, relay);
end

-- True when this relay address can't be reached safely (https without cacert.pem).
function relay:insecure(url)
    return url:match('^https://') ~= nil and self.opts.cafile == nil;
end

function relay:request(ctx, path, body, extra_headers, url)
    url = url or ctx.cfg.url;
    body.relay_key = (ctx.cfg.key ~= '' and ctx.cfg.key) or nil;
    body.v = self.opts.version;
    return http.new({
        url = url .. path,
        method = 'POST',
        body = json.encode(body),
        headers = extra_headers,
        timeout = 15,
        cafile = url:match('^https://') and self.opts.cafile or nil,
        user_agent = 'ashita-friends/' .. tostring(self.opts.version),
    });
end

function relay:start(kind, ctx, path, body, meta, url)
    local ok, req = pcall(self.request, self, ctx, path, body, nil, url);
    if (not ok) then
        self.state, self.message = 'error', 'Internal error: ' .. tostring(req);
        return;
    end
    self.req, self.req_kind, self.req_meta = req, kind, meta;
    self.last_start = ctx.now;
    if (kind == 'sync') then self.poked = false; end -- this one carries the latest changes
end

function relay:retry_later(now, msg)
    self.failures = self.failures + 1;
    -- Two short retries for brief outages, then back off up to five minutes.
    local delay = math.min(300, math.max(15, 10 * 2 ^ (self.failures - 1)));
    self.next_sync = now + delay;
    self.state = 'error';
    self.message = msg;
end

function relay:status_message(now)
    if (self.state == 'error' and self.message and not self.blocked and
        (self.failures > 0 or self.cooldown) and self.next_sync > now) then
        return ('%s (retrying in %ds)'):format(self.message, self.next_sync - now);
    end
    return self.message;
end

function relay:block(msg)
    self.blocked = self.identity;
    self.state = 'error';
    self.message = msg;
end

-- Clears a "stopped retrying" state after the user fixed something.
function relay:retry()
    self.blocked = nil;
    self.failures = 0;
    self.reregs = 0;
    self.next_sync = self.cooldown or 0;
end

-- Ask for a sync soon (friends list, zone or privacy settings changed), within the relay's
-- rate limit. A sync already on its way was built before the change, so another follows it.
function relay:poke(now)
    self.next_sync = math.min(self.next_sync, math.max(now + 1, self.last_start + MIN_GAP));
    if (self.cooldown) then self.next_sync = math.max(self.next_sync, self.cooldown); end
    if (self.req ~= nil) then self.poked = true; end
end

-- Forgets any link code you got for (or sent to) this name, e.g. after you block them.
function relay:drop(name)
    self.pending[name] = nil;
end

-- True while a code you got (or sent) is fresh enough that the friend may confirm it any second.
function relay:waiting(now)
    for _, p in pairs(self.pending) do
        if ((p.kind == 'ready' or p.kind == 'sent') and now - p.t < FAST_FOR) then return true; end
    end
    return false;
end

-- A code for `name` that's still good to send (so pressing Verify again doesn't use up a new one).
function relay:ready_code(name, now)
    local p = self.pending[name];
    if (p ~= nil and (p.kind == 'ready' or p.kind == 'sent') and p.code ~= nil and now < p.expires - 60) then return p.code; end
    return nil;
end

-- The player sent their code by /tell: watch closely for the friend's addon to confirm it.
function relay:mark_sent(name, code, now)
    local p = self.pending[name];
    if (p == nil or p.code ~= code or p.kind == 'confirmed') then return false; end
    p.kind, p.t = 'sent', now;
    self.next_sync = math.min(self.next_sync, math.max(now + FAST_POLL, self.last_start + MIN_GAP));
    return true;
end

-- Tells the relay we went offline, with the token for the relay we were online on
-- (which may not be the one in your settings anymore).
function relay:send_offline(ctx, reason)
    local url, server, name = split_identity(self.online_as);
    self.job_hint = nil;
    self.online_as = nil;
    if (url == nil or url == '' or self:insecure(url)) then return; end
    local token = ctx.store:token(server, name, url);
    if (token == nil) then return; end
    self.last_offline = { at = ctx.now, reason = reason, zoning = ctx.me.zoning, result = 'pending' };
    self:start('offline', ctx, '/v2/offline', { server = server, name = name, token = token }, nil, url);
    if (not self.req) then self.last_offline.result = 'failed'; end
end

function relay:reset()
    self.job_hint = nil;
    self.idle_deadline = nil;
    self.history, self.uncertain_since, self.last_zone_gap = {}, nil, nil;
    self.last_ok = 0;
    self.statuses, self.pending, self.first_sync = {}, {}, true;
    self.stale, self.capped, self.max_friends, self.capped_told = false, nil, nil, false;
end

-- Once the relay has been out of reach too long, stop showing anyone as online: they show
-- their last known status instead, until the relay answers again.
function relay:check_stale(now)
    if (self.stale or self.last_ok == 0 or next(self.statuses) == nil) then return; end
    if (now - self.last_ok <= stale_after(self.interval)) then return; end
    self.stale = true;
    for _, f in pairs(self.statuses) do
        if (f.online) then
            f.online, f.was_online, f.since, f.msg = false, true, nil, nil;
            if (f.last_seen ~= nil) then f.last_seen = math.max(f.last_seen, self.last_ok); end
        end
    end
end

-- The names to send: all of them, or when that's over the relay's limit, linked friends
-- first, then pinned ones, then the rest in order.
function relay:pick_friends(ctx)
    local names, max = ctx.friends or {}, self.max_friends or MAX_FRIENDS;
    if (#names <= max) then
        self.capped = nil;
        return names;
    end
    local rank = {};
    for _, n in ipairs(names) do
        local st, e = self.statuses[n], ctx.store and ctx.store:entry(n);
        rank[n] = (st ~= nil and st.linked) and 0 or ((e ~= nil and e.pinned) and 1 or 2);
    end
    local sorted = {};
    for i, n in ipairs(names) do sorted[i] = n; end
    table.sort(sorted, function (a, b)
        if (rank[a] ~= rank[b]) then return rank[a] < rank[b]; end
        return a < b;
    end);
    local out = {};
    for i = 1, max do out[i] = sorted[i]; end
    self.capped = { sent = max, total = #names };
    return out;
end

function relay:apply(body, ctx)
    local fresh = {};
    for _, f in ipairs(type(body.friends) == 'table' and body.friends or {}) do
        if (type(f) == 'table' and type(f.name) == 'string') then fresh[f.name] = f; end
    end

    local notify = self.opts.notify;
    for name, f in pairs(fresh) do
        local old = self.statuses[name];
        local p = self.pending[name];
        if (f.linked) then self.pending[name] = nil; end
        if (notify and not self.first_sync) then
            -- 'confirmed' means we already told the player when their addon confirmed it.
            if (f.linked and not (old and old.linked) and not (p and p.kind == 'confirmed')) then
                notify('linked', name, f);
            end
            -- (was_online: online before the relay went out of reach, so not news now.)
            if (f.sharing and f.online and not (old and old.sharing and (old.online or old.was_online))) then
                notify('online', name, f);
            end
        end
    end
    for name, p in pairs(self.pending) do
        if (self.now >= p.expires) then self.pending[name] = nil; end
    end

    if (type(body.latest) == 'string' and util.version_lt(self.opts.version, body.latest)) then
        if (self.update == nil or self.update.latest ~= body.latest) then
            self.update = { latest = body.latest, url = (type(body.update_url) == 'string' and body.update_url ~= '') and body.update_url or nil };
            if (notify) then notify('update', body.latest, self.update); end
        end
    else
        self.update = nil;
    end

    -- First sync after logging in: one summary instead of an alert per friend.
    if (notify and self.first_sync) then
        local online, shared = {}, 0;
        for name, f in pairs(fresh) do
            if (f.sharing) then
                shared = shared + 1;
                if (f.online) then table.insert(online, { name = name, zone = f.zone }); end
            end
        end
        if (shared > 0) then
            table.sort(online, function (x, y) return x.name < y.name; end);
            notify('summary', nil, { online = online, shared = shared });
        end
    end

    self.statuses, self.first_sync, self.stale = fresh, false, false;
end

-- Keep counts and timing only. Use the server's clock for the ages to avoid
-- diagnosing time skew on the viewer's PC as a restarted session.
local function summarize(statuses, old, server_now)
    local s = { shared = 0, online = 0, recent = 0, timed = 0 };
    for name, f in pairs(statuses) do
        if (f.sharing) then
            s.shared = s.shared + 1;
            if (f.online) then
                s.online = s.online + 1;
                if (server_now and type(f.since) == 'number' and f.since <= server_now) then
                    s.timed = s.timed + 1;
                    if (server_now - f.since < 60) then s.recent = s.recent + 1; end
                end
            elseif (server_now and old[name] and old[name].online and type(f.last_seen) == 'number' and f.last_seen > 0) then
                local age = math.max(0, server_now - f.last_seen);
                s.youngest = math.min(s.youngest or age, age);
            end
        end
    end
    return s;
end

function relay:handle(kind, r, meta, ctx)
    if (kind == 'offline') then
        if (self.last_offline) then self.last_offline.result = r.ok and r.status == 200 and 'accepted' or 'failed'; end
        return; -- best effort; the relay also times people out
    end
    local now = ctx.now;
    if (not r.ok) then return self:retry_later(now, 'Relay unreachable: ' .. tostring(r.err)); end
    local started = clock();
    local ok, body = pcall(json.decode, r.body or '');
    if (not ok or type(body) ~= 'table') then
        return self:retry_later(now, ('Relay sent an unexpected reply (HTTP %d)'):format(r.status or 0));
    end
    local err = body.error;

    if (r.status == 200 and kind == 'register') then
        if (type(body.token) ~= 'string') then return self:retry_later(now, 'Relay sent no token'); end
        ctx.store:set_token(meta.server, meta.name, body.token, meta.url);
        self.failures, self.next_sync = 0, now;
        return;
    end
    if (r.status == 200) then
        local previous, old = self.history[1], self.statuses;
        self:apply(body, ctx);
        local s = summarize(self.statuses, old, tonumber(body.now));
        s.at = now;
        s.gap = self.last_ok > 0 and now - self.last_ok or nil;
        s.peak_ms, s.tls_ms, s.dns_ms = r.peak_ms, r.tls_ms or 0, r.dns_ms or 0;
        s.reused_tls = r.reused_tls;
        s.apply_ms = (clock() - started) * 1000;
        table.insert(self.history, 1, s);
        self.history[4] = nil;
        self.failures, self.reregs, self.state, self.message, self.last_ok = 0, 0, 'ok', nil, now;
        self.interval = math.max(MIN_GAP, tonumber(body.interval) or 60);
        self.next_sync = now + (self:waiting(now) and math.min(self.interval, FAST_POLL) or self.interval);
        -- Respect the new snapshot immediately, including Invisible. When
        -- the last online contact disappears, recheck once before going idle.
        local deadline = self.idle_deadline;
        self.idle_deadline = nil;
        if (s.shared > 0 and s.online == 0) then
            if (previous and previous.online > 0 and self.next_sync > now + FAST_POLL) then
                self.idle_deadline = self.next_sync;
                self.next_sync = now + FAST_POLL;
            elseif (deadline and deadline > now) then
                -- An extra poll shouldn't push the original idle poll later.
                self.next_sync = math.min(self.next_sync, math.max(deadline, self.last_start + MIN_GAP));
            end
        end
        if (self.poked) then
            -- Something changed (a block, appearing offline...) after this sync was built.
            self.next_sync = math.min(self.next_sync, math.max(now + 1, self.last_start + MIN_GAP));
        end
        if (meta.hidden and self.online_as) then
            self.last_offline = { at = now, reason = 'appearing offline', result = 'accepted' };
        end
        self.online_as = (not meta.hidden) and meta.identity or nil;
        self.job_hint = meta.job_hint;
        self.unlink_check = true;
        if (self.capped ~= nil and not self.capped_told) then
            self.capped_told = true;
            if (self.opts.notify) then self.opts.notify('capped', nil, self.capped); end
        end
        return;
    end

    if (err == 'update_required') then
        return self:block(update_text(body, self.opts.version));
    end
    if (r.status == 429) then
        self.cooldown = now + math.max(1, math.ceil(tonumber(body.retry_after) or 15)) + 1;
        self.cooldown_url, self.next_sync = meta.url, self.cooldown;
        self.state, self.message = 'error', 'Relay rate limit reached.';
        if (err == 'too_many_adds') then
            self.state, self.message = 'error', "You've added a lot of names today. The relay will take the rest later.";
        end
        return;
    end
    if (err == 'not_registered' or err == 'bad_token') then
        -- The relay doesn't know this install (deleted after a long break, or by the relay owner): sign up again.
        ctx.store:set_token(meta.server, meta.name, nil, meta.url);
        self.reregs = self.reregs + 1;
        if (self.reregs > 3) then
            return self:block('The relay keeps rejecting this character. Try /fl relay retry later.');
        end
        self.next_sync = now;
        return;
    end
    if (err == 'bad_relay_key') then
        return self:block('The relay key is missing or wrong. Set it with /fl relay key <key>.');
    end
    if (err == 'bad_server') then
        return self:block('The game server name is not valid for the relay. Set one with /fl relay server <name>.');
    end
    if (err == 'too_many_friends') then
        -- This relay takes fewer names than we sent: send its limit (best first) from now on.
        local max = math.floor(tonumber(body.max) or 0);
        if (max > 0 and max < (self.max_friends or MAX_FRIENDS)) then
            self.max_friends = max;
            self.next_sync = now + 1;
            return;
        end
        return self:retry_later(now, ('Your list is over the relay limit of %s friends'):format(tostring(body.max or MAX_FRIENDS)));
    end
    if (err == 'relay_full') then
        return self:retry_later(now, 'The relay is full right now');
    end
    return self:retry_later(now, ('Relay error: %s (HTTP %d)'):format(tostring(err or 'unknown'), r.status or 0));
end

-- Link requests -------------------------------------------------------------------

function relay:queue(ctx, path, fields, cb)
    local cfg, me = ctx.cfg, ctx.me;
    if (not cfg.enabled or cfg.url == '') then return cb(nil, 'Live status is off. Turn it on with /fl relay on.'); end
    if (self:insecure(cfg.url)) then return cb(nil, CAFILE_MISSING); end
    if (not me.logged_in) then return cb(nil, 'Log in first.'); end
    if (#self.jobs >= MAX_JOBS) then return cb(nil, 'Too many requests at once. Try again in a moment.'); end
    table.insert(self.jobs, { path = path, fields = fields, cb = cb, url = cfg.url, server = ctx.server, name = me.name, deadline = ctx.now + 60 });
end

function relay:fail_jobs(msg)
    local jobs = self.jobs;
    self.jobs = {};
    for _, j in ipairs(jobs) do j.cb(nil, msg); end
end

function relay:run_jobs(ctx)
    if (self.job ~= nil) then
        if (not self.job.req:step()) then return; end
        local r, j = self.job.req, self.job.j;
        self.job = nil;
        if (not r.ok) then return j.cb(nil, 'Relay unreachable: ' .. tostring(r.err)); end
        local ok, body = pcall(json.decode, r.body or '');
        if (not ok or type(body) ~= 'table') then
            return j.cb(nil, ('Relay sent an unexpected reply (HTTP %d)'):format(r.status or 0));
        end
        if (r.status == 200) then return j.cb(body); end
        local err = tostring(body.error or ('HTTP ' .. tostring(r.status)));
        if (err == 'update_required') then return j.cb(nil, update_text(body, self.opts.version), err); end
        return j.cb(nil, JOB_ERRORS[err] or ('Relay error: ' .. err), err);
    end

    local j = self.jobs[1];
    if (j == nil) then return; end
    local token = ctx.store:token(j.server, j.name, j.url);
    if (token == nil) then
        -- Not signed up yet (just logged in or just turned live status on): wait a little.
        if (ctx.now > j.deadline or self.blocked ~= nil) then
            table.remove(self.jobs, 1);
            j.cb(nil, "Couldn't reach the relay. " .. (self.message or 'Try again in a moment.'));
        end
        return;
    end
    table.remove(self.jobs, 1);
    local body = { server = j.server, name = j.name, token = token };
    for k, v in pairs(j.fields) do body[k] = v; end
    local ok, req = pcall(self.request, self, ctx, j.path, body, nil, j.url);
    if (not ok) then return j.cb(nil, 'Internal error: ' .. tostring(req)); end
    self.job = { req = req, j = j };
end

-- Gets a one-time code to send `target` by /tell. cb(body) or cb(nil, message, error_code).
function relay:request_code(ctx, target, cb)
    self:queue(ctx, '/v2/code', { target = target }, function (body, err, code)
        if (body ~= nil) then
            if (type(body.code) ~= 'string' or util.parse_verify(util.verify_message(body.code)) == nil) then
                return cb(nil, 'The relay sent a bad code.');
            end
            self.pending[target] = { kind = 'ready', code = body.code, t = self.now, expires = self.now + (tonumber(body.expires_in) or 3600) };
            -- Watch closely for a while so the link shows up soon after they confirm it.
            self.next_sync = math.min(self.next_sync, math.max(self.now + FAST_POLL, self.last_start + MIN_GAP));
        end
        cb(body, err, code);
    end);
end

-- Reports a code that arrived in a tell from `sender`. cb(body) or cb(nil, message, error_code).
function relay:confirm(ctx, sender, code, cb)
    self:queue(ctx, '/v2/confirm', { sender = sender, code = code }, function (body, err, ecode)
        if (body ~= nil) then
            self.pending[sender] = { kind = 'confirmed', t = self.now, expires = self.now + 120 };
            self:poke(self.now);
        end
        cb(body, err, ecode);
    end);
end

-- Removes this sign-up's link with someone you blocked (one at a time, in the background).
function relay:send_unlink(ctx)
    local url, server, me = ctx.cfg.url, ctx.server, ctx.me.name;
    local name = ctx.store:pending_unlinks(url, server, me)[1];
    if (name == nil) then return; end
    self.unlinking = true;
    self:queue(ctx, '/v2/unlink', { target = name }, function (body, _, code)
        self.unlinking = false;
        -- Done, or this relay is too old to do it (not_found): either way nothing more to send.
        if (body ~= nil or code == 'not_found' or code == 'bad_target') then
            ctx.store:unlink_done(url, server, me, name);
            self.unlink_check = true; -- the next one, if any
        end
    end);
end

-- Some characters have no subjob. Only expect one if it is present now
-- or was shared before this zone change. Never reuse old job values.
local function job_ready(me, expect_sub)
    if ((me.job or 0) <= 0 or (me.lvl or 0) <= 0) then return false; end
    if ((me.sjob or 0) > 0) then return (me.slvl or 0) > 0; end
    return not expect_sub;
end

--[[
* Called every frame.
* ctx = { now, cfg = store:relay(), me = tracker.me(), server, friends = { names }, store }
--]]
function relay:tick(ctx)
    local now = ctx.now;
    self.now = now;
    self:check_stale(now);

    if (self.req ~= nil and self.req:step()) then
        local r, kind, meta = self.req, self.req_kind, self.req_meta;
        self.req = nil;
        self:handle(kind, r, meta, ctx);
    end
    if (self.admin_req ~= nil and self.admin_req:step()) then
        local r, cb = self.admin_req, self.admin_cb;
        self.admin_req, self.admin_cb = nil, nil;
        local ok, body = pcall(json.decode, r.body or '');
        if (not r.ok) then cb(nil, r.err);
        elseif (not ok or type(body) ~= 'table') then cb(nil, 'unexpected reply');
        elseif (r.status ~= 200) then cb(nil, tostring(body.error or ('HTTP ' .. tostring(r.status))));
        else cb(body); end
    end

    local cfg, me = ctx.cfg, ctx.me;
    local on = cfg.enabled and cfg.url ~= '';
    -- Handle the old request first: a timeout during sleep can be retried,
    -- but a server-specified cooldown always takes priority over local changes.
    if (self.cooldown and (now >= self.cooldown or cfg.url ~= self.cooldown_url)) then
        self.cooldown, self.cooldown_url = nil, nil;
    end
    if (ctx.resumed and on and not self.blocked and not self.cooldown) then self:poke(now); end
    if (not on or cfg.hidden or not cfg.share_job) then self.job_hint = nil; end
    if (me.zoning and self.job_hint) then self.job_hint.loading = true; end
    if (me.logged_in or not me.uncertain or not on or cfg.hidden) then self.uncertain_since = nil; end
    if (on and self:insecure(cfg.url)) then
        -- No way to check the relay's certificate: send nothing at all.
        if (#self.jobs > 0) then self:fail_jobs(CAFILE_MISSING); end
        if (self.job ~= nil) then self:run_jobs(ctx); end -- one already on its way (to an earlier address) may finish
        self.state, self.message = 'error', CAFILE_MISSING;
        return;
    end
    if (not on and #self.jobs > 0) then self:fail_jobs('Live status is off.'); end
    if (on or self.job ~= nil) then self:run_jobs(ctx); end -- lets a request already in flight finish
    if (self.req ~= nil) then return; end

    if (not on) then
        if (self.online_as ~= nil) then return self:send_offline(ctx, 'live status disabled'); end
        if (self.identity ~= nil or next(self.statuses) ~= nil) then
            self:reset();
            self.identity = nil;
        end
        self.state = cfg.enabled and 'error' or 'off';
        self.message = cfg.enabled and 'No relay address set. Use /fl relay url <address>.' or nil;
        return;
    end

    -- The client already skips syncs during zoning. Don't report a logout
    -- if the character becomes unreadable during the same load. No keepalive
    -- is sent, so the relay's ordinary expiry still bounds this pause.
    -- Offline has a separate endpoint: a sync cooldown must not delay hiding.
    if (cfg.hidden and self.online_as and (me.zoning or self.cooldown)) then
        return self:send_offline(ctx, 'appearing offline');
    end
    if (me.zoning and self.online_as) then
        if (not me.logged_in) then
            self.uncertain_since = nil;
            self.last_zone_gap = now;
            return;
        end
    end
    if (not me.logged_in) then
        -- Allow a short retry for incomplete reads outside zoning.
        if (me.uncertain and self.online_as and not cfg.hidden) then
            self.uncertain_since = self.uncertain_since or now;
            if (now - self.uncertain_since < 3) then return; end
        end
        if (self.online_as ~= nil) then
            return self:send_offline(ctx, cfg.hidden and 'appearing offline' or
                (me.uncertain and 'character data unavailable' or 'logged out'));
        end
        self.state, self.message = 'waiting', 'Waiting for you to log in';
        return;
    end

    local identity = identity_of(cfg.url, ctx.server, me.name);
    if (identity ~= self.identity) then
        -- New character, server or relay address: the old relay hears we left (with its own token).
        if (self.online_as ~= nil and self.online_as ~= identity) then
            return self:send_offline(ctx, 'character, server or relay changed');
        end
        self:reset();
        self.identity, self.next_sync, self.failures, self.reregs = identity, 0, 0, 0;
    end
    if (self.blocked == identity) then return; end
    if (self.unlink_check and self.state == 'ok' and not self.unlinking) then
        self.unlink_check = false;
        self:send_unlink(ctx);
    end
    if (self.cooldown) then self.next_sync = self.cooldown; return; end
    if (me.zoning) then return; end
    local prev = self.job_hint;
    -- Compare a complete sample to the last successful publication. Schedule
    -- once, not every frame: a failed correction must still respect backoff.
    if (prev and not prev.scheduled and self.failures == 0 and job_ready(me, prev.expect_sub)
        and (prev.repair or prev.job ~= me.job or prev.sjob ~= (me.sjob or 0))) then
        prev.scheduled = true;
        self:poke(now);
    end
    if (now < self.next_sync) then return; end

    local meta = { url = cfg.url, server = ctx.server, name = me.name, identity = identity, hidden = cfg.hidden };
    if (cfg.share_job and not cfg.hidden) then
        local arriving = prev and (prev.loading or prev.zone ~= me.zone);
        local has_sub = (me.sjob or 0) > 0;
        local expect_sub = has_sub or (arriving and prev.has_sub);
        local incomplete = not job_ready(me, expect_sub);
        -- Return to the frame loop until a fresh sample or the deadline.
        -- A privacy change can still go out on its original schedule.
        if (arriving and incomplete and prev.share_zone == cfg.share_zone and prev.share_times == cfg.share_times) then
            prev.wait_from = prev.wait_from or now;
            if (now - prev.wait_from < JOB_GRACE) then return; end
        end
        meta.job_hint = { zone = me.zone, job = me.job, sjob = me.sjob or 0,
            has_sub = has_sub, expect_sub = expect_sub, repair = incomplete,
            share_zone = cfg.share_zone, share_times = cfg.share_times };
    end
    local token = ctx.store:token(ctx.server, me.name, cfg.url);
    if (token == nil) then
        self.state, self.message = 'connecting', 'Signing up ' .. me.name .. ' with the relay';
        return self:start('register', ctx, '/v2/register', { server = ctx.server, name = me.name }, meta);
    end

    local body = { server = ctx.server, name = me.name, token = token, friends = self:pick_friends(ctx) };
    if (cfg.share_times == false) then body.hide_seen = true; end
    if (cfg.hidden) then
        body.hidden = true;
        -- Details you stopped sharing go from the relay even while you appear offline
        -- (it keeps your last zone and job as "last seen" details otherwise).
        local withhold = {};
        if (not cfg.share_zone) then table.insert(withhold, 'zone'); end
        if (not cfg.share_job) then table.insert(withhold, 'job'); end
        if (#withhold > 0) then body.withhold = withhold; end
    else
        local p = { online = true };
        if (cfg.share_zone and (me.zone or 0) > 0) then p.zone = me.zone; end
        if (cfg.share_job and (me.job or 0) > 0) then
            p.job, p.lvl = me.job, me.lvl;
            if ((me.sjob or 0) > 0) then p.sjob, p.slvl = me.sjob, me.slvl; end
        end
        if (ctx.status_msg ~= nil) then p.msg = ctx.status_msg; end
        body.presence = p;
    end
    if (self.state ~= 'ok') then self.state = 'connecting'; end
    self:start('sync', ctx, '/v2/sync', body, meta);
end

-- Admin calls (relay owner only). cb(body) on success, cb(nil, err) on failure.
function relay:admin(ctx, action, name, cb)
    if (self.admin_req ~= nil) then return cb(nil, 'another admin request is still running'); end
    if (ctx.cfg.url == '') then return cb(nil, 'no relay address set'); end
    if (self:insecure(ctx.cfg.url)) then return cb(nil, CAFILE_MISSING); end
    if (ctx.cfg.admin_key == '') then return cb(nil, 'no admin key set (/fl admin key <key>)'); end
    local ok, req = pcall(self.request, self, ctx, '/v2/admin',
        { server = ctx.server, action = action, name = name },
        { Authorization = 'Bearer ' .. ctx.cfg.admin_key });
    if (not ok) then return cb(nil, tostring(req)); end
    self.admin_req, self.admin_cb = req, cb;
end

-- Deletes this character's data from the relay (this install's name, token, list and links).
function relay:forget(ctx, cb)
    local me = ctx.me;
    if (not me.logged_in) then return cb(nil, 'log in first'); end
    local url = ctx.cfg.url;
    local token = ctx.store:token(ctx.server, me.name, url);
    if (token == nil) then return cb({ ok = true }); end
    if (self:insecure(url)) then return cb(nil, CAFILE_MISSING); end
    if (self.admin_req ~= nil) then return cb(nil, 'busy, try again in a moment'); end
    local ok, req = pcall(self.request, self, ctx, '/v2/unregister', { server = ctx.server, name = me.name, token = token }, nil, url);
    if (not ok) then return cb(nil, tostring(req)); end
    self.admin_req = req;
    self.admin_cb = function (body, err)
        if (body ~= nil) then
            ctx.store:set_token(ctx.server, me.name, nil, url);
            self.online_as = nil;
            self:reset();
        end
        cb(body, err);
    end;
end

-- On unload/exit: tell the relay we left (one-second budget, no DNS lookup).
function relay:shutdown(ctx)
    if (self.req ~= nil) then self.req:cancel(); self.req = nil; end
    local url, server, name = split_identity(self.online_as);
    self.online_as = nil;
    if (url == nil or url == '' or self:insecure(url)) then return; end
    local token = ctx.store:token(server, name, url);
    if (token == nil) then return; end
    local body = {
        server = server, name = name, token = token, v = self.opts.version,
        relay_key = (ctx.cfg.key ~= '' and ctx.cfg.key) or nil,
    };
    http.run_blocking({
        url = url .. '/v2/offline', method = 'POST', body = json.encode(body), timeout = 1, cached_dns_only = true,
        cafile = url:match('^https://') and self.opts.cafile or nil,
        user_agent = 'ashita-friends/' .. tostring(self.opts.version),
    }, 1);
end

return relay;
