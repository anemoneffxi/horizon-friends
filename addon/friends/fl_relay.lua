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
* Requests run in the background and never block the game.
--]]

local json = require('json');
local http = require('fl_http');
local util = require('fl_util');

local relay = {};
relay.__index = relay;

local MIN_GAP = 16;    -- the relay accepts one sync per install every 15s
local FAST_POLL = 20;  -- sync this often while waiting for a friend to confirm your code...
local FAST_FOR = 180;  -- ...for this long after you got the code
local MAX_JOBS = 5;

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

function relay.new(opts)
    return setmetatable({
        opts = opts,        -- { version, cafile, notify = function(kind, name, info) }
        statuses = {},      -- name -> { linked, sharing, online, last_seen, zone, job, lvl, sjob, slvl }
        pending = {},       -- name -> { kind = 'ready' | 'sent' | 'confirmed', code, t, expires }
        jobs = {},          -- queued link requests (codes and confirmations)
        state = 'off',      -- off | waiting | connecting | ok | error
        message = nil,
        last_ok = 0,
        last_start = 0,
        next_sync = 0,
        interval = 60,
        failures = 0,
        reregs = 0,
        identity = nil,     -- "server|Name" currently being synced
        online_as = nil,    -- identity we last told the relay was online
        blocked = nil,      -- identity we stopped retrying (needs /fl relay retry)
        first_sync = true,
        update = nil,       -- { latest, url } once the relay says a newer addon is out
        now = 0,
    }, relay);
end

function relay:request(ctx, path, body, extra_headers)
    body.relay_key = (ctx.cfg.key ~= '' and ctx.cfg.key) or nil;
    body.v = self.opts.version;
    return http.new({
        url = ctx.cfg.url .. path,
        method = 'POST',
        body = json.encode(body),
        headers = extra_headers,
        timeout = 15,
        cafile = ctx.cfg.url:match('^https://') and self.opts.cafile or nil,
        user_agent = 'ashita-friends/' .. tostring(self.opts.version),
    });
end

function relay:start(kind, ctx, path, body, meta)
    local ok, req = pcall(self.request, self, ctx, path, body);
    if (not ok) then
        self.state, self.message = 'error', 'Internal error: ' .. tostring(req);
        return;
    end
    self.req, self.req_kind, self.req_meta = req, kind, meta;
    self.last_start = ctx.now;
end

function relay:retry_later(now, msg)
    self.failures = self.failures + 1;
    local delay = math.min(300, 15 * 2 ^ (self.failures - 1));
    self.next_sync = now + delay;
    self.state = 'error';
    self.message = ('%s (retrying in %ds)'):format(msg, delay);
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
    self.next_sync = 0;
end

-- Ask for a sync soon (friends list or zone changed), within the relay's rate limit.
function relay:poke(now)
    self.next_sync = math.min(self.next_sync, math.max(now + 1, self.last_start + MIN_GAP));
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

function relay:send_offline(ctx)
    local server, name = (self.online_as or ''):match('^(.-)|(.+)$');
    self.online_as = nil;
    if (server == nil or ctx.cfg.url == '') then return; end
    local token = ctx.store:token(server, name);
    if (token == nil) then return; end
    self:start('offline', ctx, '/v2/offline', { server = server, name = name, token = token });
end

function relay:reset()
    self.statuses, self.pending, self.first_sync = {}, {}, true;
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
            if (f.sharing and f.online and not (old and old.sharing and old.online)) then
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

    self.statuses, self.first_sync = fresh, false;
end

function relay:handle(kind, r, meta, ctx)
    if (kind == 'offline') then return; end -- best effort; the relay also times people out
    local now = ctx.now;
    if (not r.ok) then return self:retry_later(now, 'Relay unreachable: ' .. tostring(r.err)); end
    local ok, body = pcall(json.decode, r.body or '');
    if (not ok or type(body) ~= 'table') then
        return self:retry_later(now, ('Relay sent an unexpected reply (HTTP %d)'):format(r.status or 0));
    end
    local err = body.error;

    if (r.status == 200 and kind == 'register') then
        if (type(body.token) ~= 'string') then return self:retry_later(now, 'Relay sent no token'); end
        ctx.store:set_token(meta.server, meta.name, body.token);
        self.failures, self.next_sync = 0, now;
        return;
    end
    if (r.status == 200) then
        self:apply(body, ctx);
        self.failures, self.reregs, self.state, self.message, self.last_ok = 0, 0, 'ok', nil, now;
        self.interval = math.max(MIN_GAP, tonumber(body.interval) or 60);
        self.next_sync = now + (self:waiting(now) and math.min(self.interval, FAST_POLL) or self.interval);
        self.online_as = (not meta.hidden) and meta.identity or nil;
        return;
    end

    if (err == 'update_required') then
        return self:block(update_text(body, self.opts.version));
    end
    if (r.status == 429) then
        self.next_sync = now + (tonumber(body.retry_after) or 15) + 1;
        if (err == 'too_many_adds') then
            self.state, self.message = 'error', "You've added a lot of names today. The relay will take the rest later.";
        end
        return;
    end
    if (err == 'not_registered' or err == 'bad_token') then
        -- The relay doesn't know this install (deleted after a long break, or by the relay owner): sign up again.
        ctx.store:set_token(meta.server, meta.name, nil);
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
        return self:block('Your list is over the relay limit of 200 friends.');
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
    if (not me.logged_in) then return cb(nil, 'Log in first.'); end
    if (#self.jobs >= MAX_JOBS) then return cb(nil, 'Too many requests at once. Try again in a moment.'); end
    table.insert(self.jobs, { path = path, fields = fields, cb = cb, server = ctx.server, name = me.name, deadline = ctx.now + 60 });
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
    local token = ctx.store:token(j.server, j.name);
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
    local ok, req = pcall(self.request, self, ctx, j.path, body);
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

--[[
* Called every frame.
* ctx = { now, cfg = store:relay(), me = tracker.me(), server, friends = { names }, store }
--]]
function relay:tick(ctx)
    local now = ctx.now;
    self.now = now;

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
    if (not on and #self.jobs > 0) then self:fail_jobs('Live status is off.'); end
    if (on or self.job ~= nil) then self:run_jobs(ctx); end -- lets a request already in flight finish
    if (self.req ~= nil) then return; end

    if (not on) then
        if (self.online_as ~= nil) then return self:send_offline(ctx); end
        if (self.identity ~= nil or next(self.statuses) ~= nil) then
            self:reset();
            self.identity = nil;
        end
        self.state = cfg.enabled and 'error' or 'off';
        self.message = cfg.enabled and 'No relay address set. Use /fl relay url <address>.' or nil;
        return;
    end

    if (not me.logged_in) then
        if (self.online_as ~= nil) then return self:send_offline(ctx); end
        self.state, self.message = 'waiting', 'Waiting for you to log in';
        return;
    end

    local identity = ctx.server .. '|' .. me.name;
    if (identity ~= self.identity) then
        if (self.online_as ~= nil and self.online_as ~= identity) then return self:send_offline(ctx); end
        self:reset();
        self.identity, self.next_sync, self.failures, self.reregs = identity, 0, 0, 0;
    end
    if (self.blocked == identity or now < self.next_sync or me.zoning) then return; end

    local meta = { server = ctx.server, name = me.name, identity = identity, hidden = cfg.hidden };
    local token = ctx.store:token(ctx.server, me.name);
    if (token == nil) then
        self.state, self.message = 'connecting', 'Signing up ' .. me.name .. ' with the relay';
        return self:start('register', ctx, '/v2/register', { server = ctx.server, name = me.name }, meta);
    end

    local body = { server = ctx.server, name = me.name, token = token, friends = ctx.friends };
    if (cfg.share_times == false) then body.hide_seen = true; end
    if (cfg.hidden) then
        body.hidden = true;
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
    local token = ctx.store:token(ctx.server, me.name);
    if (token == nil) then return cb({ ok = true }); end
    if (self.admin_req ~= nil) then return cb(nil, 'busy, try again in a moment'); end
    local ok, req = pcall(self.request, self, ctx, '/v2/unregister', { server = ctx.server, name = me.name, token = token });
    if (not ok) then return cb(nil, tostring(req)); end
    self.admin_req = req;
    self.admin_cb = function (body, err)
        if (body ~= nil) then
            ctx.store:set_token(ctx.server, me.name, nil);
            self.online_as = nil;
            self:reset();
        end
        cb(body, err);
    end;
end

-- On unload/exit: tell the relay we left (waits up to 2 seconds).
function relay:shutdown(ctx)
    if (self.req ~= nil) then self.req:cancel(); self.req = nil; end
    local server, name = (self.online_as or ''):match('^(.-)|(.+)$');
    self.online_as = nil;
    if (server == nil or ctx.cfg.url == '') then return; end
    local token = ctx.store:token(server, name);
    if (token == nil) then return; end
    local body = {
        server = server, name = name, token = token, v = self.opts.version,
        relay_key = (ctx.cfg.key ~= '' and ctx.cfg.key) or nil,
    };
    http.run_blocking({
        url = ctx.cfg.url .. '/v2/offline', method = 'POST', body = json.encode(body), timeout = 2,
        cafile = ctx.cfg.url:match('^https://') and self.opts.cafile or nil,
        user_agent = 'ashita-friends/' .. tostring(self.opts.version),
    }, 2);
end

return relay;
