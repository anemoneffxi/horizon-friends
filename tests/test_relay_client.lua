-- Integration test: the addon's relay client (fl_relay + fl_store + fl_http)
-- talking to a real local relay (`wrangler dev`). Simulates several players.
-- Run: luajit tests/test_relay_client.lua <relay_port>
local here = arg[0]:gsub('[^/]+$', '');
package.path = here .. '../addon/friends/?.lua;' .. here .. 'shim/?.lua;' .. package.path;
T = function (t) return t; end -- Ashita's table helper; json.lua only needs the constructor

local socket = require('socket');
local json = require('json');
local Store = require('fl_store');
local Relay = require('fl_relay');

local PORT = tonumber(arg[1]);
local SERVER = ('run%d-%d.test'):format(os.time(), math.random(1000, 9999)); -- fresh bucket per run
local tmp = os.tmpname();
os.remove(tmp);
os.execute('mkdir -p ' .. tmp);

local passed, failed = 0, 0;
local function check(name, cond, detail)
    if (cond) then passed = passed + 1; print('ok   ' .. name);
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (' :: ' .. tostring(detail)) or '')); end
end

-- What a friend would get from you: defaults.json with the relay already filled in.
local defaults = tmp .. '/defaults.json';
local f = io.open(defaults, 'w');
f:write(json.encode({ relay_enabled = true, relay_url = ('http://127.0.0.1:%d/'):format(PORT), relay_key = 'test-relay-key' }));
f:close();

local function player(name, zone, job, lvl, opts)
    opts = opts or {};
    local p = { notes = {} };
    p.store = Store.new(tmp .. '/' .. (opts.file or name) .. '.json', defaults);
    p.relay = Relay.new({ version = opts.version or '2.0.0', notify = function (kind, who, info)
        table.insert(p.notes, kind .. ':' .. tostring(who));
        if (kind == 'summary') then p.summary = info; end
    end });
    p.me = { logged_in = true, name = name, zone = zone, job = job, lvl = lvl, sjob = 5, slvl = 37 };
    function p.ctx()
        return { now = os.time(), cfg = p.store:relay(), me = p.me, server = SERVER, friends = p.store:names(), store = p.store, status_msg = p.status_msg };
    end
    -- Runs one sync (or sign-up) to completion, the way the game would (a tick per frame).
    function p.sync()
        socket.sleep(0.6); -- the test relay allows one sync per 500ms per install
        p.relay.next_sync = 0;
        local started = false;
        for _ = 1, 1500 do
            p.relay:tick(p.ctx());
            if (p.relay.req ~= nil) then started = true; end
            if (started and p.relay.req == nil) then return true; end
            socket.sleep(0.01);
        end
        return false;
    end
    -- Queues a link request with fn(cb) and ticks until its callback runs.
    function p.job(fn)
        local done, body, err, code = false, nil, nil, nil;
        fn(function (b, e, c) done, body, err, code = true, b, e, c; end);
        for _ = 1, 1500 do
            if (done) then break; end
            p.relay:tick(p.ctx());
            socket.sleep(0.01);
        end
        return body, err, code;
    end
    function p.code(target) return p.job(function (cb) p.relay:request_code(p.ctx(), target, cb); end); end
    function p.confirm(sender, code) return p.job(function (cb) p.relay:confirm(p.ctx(), sender, code, cb); end); end
    function p.status(who) return p.relay.statuses[who]; end
    function p.noted(s) return table.concat(p.notes, ','):find(s, 1, true) ~= nil; end
    return p;
end

-- Deterministic snapshots with the relay clock deliberately different from
-- the local clock. Respect actual offline results, even when everyone drops.
do
    local r = Relay.new({ version = '2.2.1' });
    local me = { logged_in = true, name = 'Viewer' };
    local cfg = { enabled = true, url = 'http://127.0.0.1:9' };
    local c = { cfg = cfg, server = SERVER, me = me, store = { token = function () return 'dummy'; end } };
    local id = cfg.url .. '|' .. SERVER .. '|Viewer';
    r.identity = id;
    local function reply(t, online, since)
        local rows = {};
        for _, who in ipairs({ 'Alpha', 'Bravo' }) do
            rows[#rows+1] = {name = who, linked = true, sharing = true, online = online,
                last_seen = 4000, since = since};
        end
        c.now = t;
        r:handle('sync', {ok = true, status = 200, body = json.encode({
            friends = rows, now = t + 3000, interval = online and 60 or 120
        })}, { identity = id }, c);
    end
    reply(1000, true, 3000);
    check('normal interval with two friends online', r.next_sync == 1060 and r.history[1].online == 2);
    reply(1160, false);
    check('fresh offline reply takes effect immediately', not r.stale and not r.statuses.Alpha.online and not r.statuses.Bravo.online);
    check('one early check after all go offline', r.next_sync == 1180 and r.history[1].youngest == 160);
    reply(1180, false);
    check('extra check preserves original idle deadline', r.next_sync == 1280);
    reply(1300, true, 4290);
    check('new sessions use server time and no invented uptime', #r.history == 3 and r.history[1].recent == 2
        and r.history[1].timed == 2 and r.history[1].gap == 120 and r.statuses.Alpha.since == 4290);
    r.unlink_check = false;
    c.now, c.me = 1301, { logged_in = false, uncertain = true };
    r:tick(c);
    check('one incomplete read does not send offline', r.req == nil and r.online_as == id);
    c.now, c.me = 1302, me;
    r:tick(c);
    check('recovery keeps existing identity and timer', r.online_as == id and not r.uncertain_since and r.req == nil);
    c.now, c.me = 1303, { logged_in = false, uncertain = true };
    r:tick(c);
    c.now = 1306;
    r:tick(c);
    check('a sustained loss does send offline', r.req_kind == 'offline' and r.req ~= nil and r.online_as == nil);
    check('offline diagnostic records missing data', r.last_offline.reason == 'character data unavailable'
        and r.last_offline.result == 'pending' and r.last_offline.at == 1306);
    r.req:cancel(); r.req = nil;
    r:handle('offline', {ok = false}, nil, c);
    check('a failed offline report is not shown as accepted', r.last_offline.result == 'failed');
    r:reset();
    check('reset clears previous sync diagnostics', #r.history == 0);
    -- If our character vanishes while the game is loading, the relay should
    -- get neither an offline message nor a new heartbeat from a guessed name.
    local function begin_load()
        cfg.enabled, cfg.hidden = true, false;
        r:reset();
        r.identity = id;
        reply(1400, true, 4250);
        r.unlink_check = false;
        c.now, c.me = 1458, { logged_in = false, uncertain = true, zoning = true };
        r:tick(c);
    end
    local function sent_offline()
        local ok = r.req_kind == 'offline' and r.req ~= nil and r.online_as == nil;
        if (r.req) then r.req:cancel(); r.req = nil; end
        return ok;
    end
    begin_load();
    c.now = 1470;
    r:tick(c);
    check('12 second zoning gap across a scheduled sync sends nothing',
        r.online_as == id and r.req == nil and r.last_zone_gap == 1470 and not r.uncertain_since);
    c.now, c.me = 1471, me;
    r:tick(c);
    check('overdue sync resumes on a valid character after loading', r.req_kind == 'sync' and r.req ~= nil and r.online_as == id);
    if (r.req) then r.req:cancel(); r.req = nil; end
    begin_load();
    c.now, c.me = 1466, { logged_in = false };
    r:tick(c);
    check('confirmed logout after zoning is sent immediately', sent_offline());
    begin_load();
    cfg.hidden = true;
    r:tick(c);
    check('Invisible during an incomplete zoning read sends offline', sent_offline());
    check('offline diagnostic includes loading flag', r.last_offline.reason == 'appearing offline' and r.last_offline.zoning);
    begin_load();
    cfg.enabled = false;
    r:tick(c);
    check('disabling live status mid-load sends offline', sent_offline());
    check('disabling has its own offline reason', r.last_offline.reason == 'live status disabled');
    r:reset();
    check('zoning diagnostic is cleared on reset', r.last_zone_gap == nil);
end

-- Post-zone job data can arrive after the name and zone are usable.
-- Observe exactly what the client would send without waiting on the network.
do
    local cfg, me, r, sent, c;
    local function tick(t)
        c.now = t;
        r:tick(c);
        if (r.req) then r:tick(c); end
    end
    local function enter(has_sub)
        cfg = { enabled = true, url = 'http://local.test', key = '', share_job = true, share_zone = true, share_times = true };
        me = { logged_in = true, name = 'Alpha', zone = 236, job = 18, lvl = 64, sjob = has_sub and 1 or 0, slvl = has_sub and 32 or 0 };
        c = { cfg = cfg, me = me, server = SERVER, friends = {}, store = {
            token = function() return 'test'; end, pending_unlinks = function() return {}; end } };
        r, sent = Relay.new({ version = '2.2.1' }), {};
        function r:request(ctx, path, body)
            sent[#sent+1] = { at = ctx.now, path = path, body = body };
            return { ok = true, status = 200, body = '{"interval":60,"friends":[]}', step = function() return true; end };
        end
        tick(1000);
        me.zoning = true;
        tick(1018);
        me.zoning, me.zone = false, 234;
        r:poke(1019);
    end
    enter(true);
    me.job, me.lvl, me.sjob, me.slvl = 0, 0, 0, 0;
    tick(1020);
    check('new zone with unavailable job defers the sync without logout', #sent == 1 and r.online_as ~= nil);
    me.job, me.lvl = 18, 64;
    tick(1021);
    check('previously present subjob gets time to load', #sent == 1);
    me.sjob, me.slvl = 4, 32;
    tick(1022);
    local p = sent[2] and sent[2].body.presence;
    check('new job is sent with new zone as soon as complete', #sent == 2 and p and p.zone == 234 and p.job == 18 and p.sjob == 4);
    enter(false);
    tick(1020);
    check('a character without a subjob syncs normally', #sent == 2 and sent[2].body.presence.sjob == nil);
    enter(true);
    me.job, me.lvl = nil, nil;
    tick(1020); tick(1024); tick(1025);
    check('five second ceiling keeps online presence fresh without guessing a job',
        #sent == 2 and sent[2].at == 1025 and sent[2].body.presence.online and sent[2].body.presence.job == nil);
    me.job, me.lvl = 18, 64;
    tick(1028); tick(1040);
    check('late job waits until the next allowed sync', #sent == 2 and r.next_sync == 1041);
    tick(1041); tick(1058);
    check('late job gets one correction', #sent == 3 and sent[3].body.presence.job == 18 and r.next_sync == 1101);
    enter(true);
    me.lvl = 0;
    tick(1020);
    cfg.share_job = false;
    tick(1021);
    check('job privacy bypasses job grace and clears all job fields',
        #sent == 2 and sent[2].body.presence.job == nil and sent[2].body.presence.sjob == nil and r.job_hint == nil);
    enter(true);
    me.slvl = 0;
    tick(1020);
    cfg.share_zone = false;
    tick(1021);
    check('withholding zone bypasses wait for a missing subjob level', #sent == 2 and sent[2].at == 1021 and sent[2].body.presence.zone == nil);
    enter(true);
    me.job = 0;
    tick(1020);
    cfg.hidden = true;
    tick(1021);
    check('Invisible takes priority during job recovery', #sent == 2 and sent[2].body.hidden and not sent[2].body.presence);
    enter(true);
    me.job = 0;
    tick(1020);
    me.logged_in = false;
    tick(1021);
    check('logout still sends offline while waiting for job data', #sent == 2 and sent[2].path == '/v2/offline' and not r.job_hint);

    enter(true);
    tick(1020); -- the old job looked valid on arrival
    me.sjob, me.slvl = 4, 0;
    tick(1022);
    check('an incomplete subjob alone does not trigger a sync', r.next_sync == 1080);
    me.slvl = 32;
    tick(1023); tick(1035); tick(1036); tick(1037);
    check('late subjob change triggers one rate-limited sync', #sent == 3 and sent[3].at == 1036
        and sent[3].body.presence.sjob == 4 and r.next_sync == 1096);
    me.job = 3;
    tick(1055); tick(1056);
    check('main job change in the same zone is shared', #sent == 4 and sent[4].body.presence.job == 3);
    cfg.share_job, me.job = false, 6;
    tick(1074); tick(1075);
    check('private job change does not accelerate sync', #sent == 4 and not r.job_hint);

    enter(true);
    tick(1020);
    c.resumed = true;
    tick(1050);
    c.resumed = false;
    tick(1051); tick(1052);
    check('resume refreshes once before the normal deadline', #sent == 3 and sent[3].at == 1051 and r.next_sync == 1111);
    r:retry_later(1052, 'unreachable');
    check('retry message counts down', r:status_message(1053):find('14s') and r:status_message(1066):find('1s'));
    r:retry_later(1067, 'unreachable');
    check('second short retry', r.next_sync == 1087);
    for i = 1, 6 do r:retry_later(1090, 'unreachable'); end
    check('long outages still back off', r.next_sync == 1390);
    c.resumed = true;
    tick(1130);
    c.resumed = false;
    tick(1131);
    check('wake can recover from a long local backoff', #sent == 4 and r.failures == 0);
    c.now = 1132;
    r:handle('sync', {ok = true, status = 429, body = '{"retry_after":90}'}, {url = cfg.url}, c);
    me.job, c.resumed = 1, true;
    tick(1170);
    c.resumed = false;
    r:retry();
    r:poke(1171);
    tick(1222);
    check('wake, manual retry and job updates respect server cooldown', #sent == 4 and r.next_sync == 1223);
    tick(1223);
    check('refresh at cooldown expiry uses current job', #sent == 5 and sent[5].body.presence.job == 1 and not r.cooldown);
    r:handle('sync', {ok = true, status = 429, body = '{"retry_after":90}'}, {url = cfg.url}, c);
    cfg.hidden = true;
    tick(1224); tick(1225);
    check('Invisible during cooldown uses offline without another sync', #sent == 6
        and sent[6].path == '/v2/offline' and not r.online_as and r.next_sync == 1314);
end

local anemone = player('Anemone', 245, 3, 75);
local selene = player('Selene', 230, 6, 70);

check('defaults.json enables the relay', anemone.store:relay().enabled and anemone.store:relay().url == ('http://127.0.0.1:%d'):format(PORT));

anemone.store:add('Selene', os.time());
anemone.store:add('Bob', os.time());
selene.store:add('Anemone', os.time());

-- First tick signs up, the next one syncs.
check('anemone signs up', anemone.sync() and anemone.store:token(SERVER, 'Anemone') ~= nil, anemone.relay.message);
check('token saved to disk', io.open(tmp .. '/Anemone.json'):read('*a'):find('"Anemone"') ~= nil);
check('anemone syncs', anemone.sync() and anemone.relay.state == 'ok', anemone.relay.message);
local s = anemone.status('Selene');
check('nothing known about selene yet', s and s.linked == false and s.sharing == nil and s.online == nil, json.encode(s or {}));
check('no login summary with nobody linked', anemone.summary == nil);
check('syncs rarely with nobody to watch', anemone.relay.interval == 300, anemone.relay.interval);
check('update notice from the relay', anemone.relay.update and anemone.relay.update.latest == '9.0.0'
    and anemone.relay.update.url == 'https://example.com/friends' and anemone.noted('update:9.0.0'), json.encode(anemone.relay.update or {}));

selene.sync(); selene.sync();
check('mutual adds alone share nothing', selene.status('Anemone') and selene.status('Anemone').linked == false);

-- Anemone presses Verify: gets a code, and starts watching closely for the link.
local body, err = anemone.code('Selene');
local code = body and body.code;
check('link code issued', code ~= nil and #code == 6, err);
check('code ready to send', anemone.relay.pending.Selene and anemone.relay.pending.Selene.kind == 'ready' and anemone.relay.pending.Selene.code == code);
check('fast polling while waiting', anemone.relay.next_sync <= os.time() + 21, anemone.relay.next_sync - os.time());
check('same code offered again', anemone.relay:ready_code('Selene', os.time()) == code);
check('sending a different code is ignored', anemone.relay:mark_sent('Selene', 'ZZZZZZ', os.time()) == false);
check('sent state once the tell goes out', anemone.relay:mark_sent('Selene', code, os.time()) and anemone.relay.pending.Selene.kind == 'sent');

-- Selene's addon sees the tell arrive from Anemone and confirms it. A wrong code first:
local _, msg, ecode = selene.confirm('Anemone', 'ABCDEF');
check('bad code explained', ecode == 'bad_code' and msg:find('valid') ~= nil, msg);
body, err = selene.confirm('Anemone', code);
check('selene confirms the code', body and body.linked == true and body.name == 'Anemone', err);
check('confirmed is remembered', selene.relay.pending.Anemone and selene.relay.pending.Anemone.kind == 'confirmed');

selene.sync();
local e = selene.status('Anemone');
check('selene sees anemone live', e and e.linked and e.sharing and e.online == true and e.zone == 245 and e.job == 3 and e.lvl == 75, json.encode(e or {}));
check('no duplicate "linked" alert for the confirmer', not selene.noted('linked:Anemone'), table.concat(selene.notes, ','));
check('confirm state cleared once linked', selene.relay.pending.Anemone == nil);

anemone.sync();
local a = anemone.status('Selene');
check('anemone sees selene live', a and a.sharing and a.online and a.zone == 230, json.encode(a or {}));
check('linked alert fired for anemone', anemone.noted('linked:Selene'), table.concat(anemone.notes, ','));
check('online alert fired', anemone.noted('online:Selene'), table.concat(anemone.notes, ','));
check('no longer waiting', anemone.relay.pending.Selene == nil);
check('normal interval with a friend online', anemone.relay.interval == 60, anemone.relay.interval);

-- Logging back in: one summary of who's online instead of an alert per friend.
anemone.relay.first_sync = true;
local notes_before = #anemone.notes;
anemone.sync();
local sm = anemone.summary;
check('login summary lists online friends', sm and sm.shared == 1 and #sm.online == 1 and sm.online[1].name == 'Selene' and sm.online[1].zone == 230,
    json.encode(sm or {}));
check('no per-friend alert at login', table.concat(anemone.notes, ',', notes_before + 1):find('online:', 1, true) == nil,
    table.concat(anemone.notes, ',', notes_before + 1));

-- Sharing toggles: Selene hides her zone and job.
selene.store.data.relay.share_zone = false;
selene.store.data.relay.share_job = false;
selene.sync();
anemone.sync();
a = anemone.status('Selene');
check('share toggles respected', a.online and a.zone == nil and a.job == nil, json.encode(a));

-- A status message and online time reach linked friends.
selene.status_msg = 'LFG Kuftal';
selene.sync();
anemone.sync();
a = anemone.status('Selene');
check('status message reaches a linked friend', a.msg == 'LFG Kuftal' and (a.since or 0) > 0 and a.since <= os.time(), json.encode(a));
selene.status_msg = nil;

-- Not sharing online times: friends see online, but not since when or when last on.
selene.store.data.relay.share_times = false;
selene.sync();
anemone.sync();
a = anemone.status('Selene');
check('online times can be hidden', a.online and a.since == nil and a.last_seen == nil and a.msg == nil, json.encode(a));
selene.store.data.relay.share_times = true;
selene.sync();

-- Appear offline.
selene.store.data.relay.hidden = true;
selene.sync();
anemone.sync();
check('appear offline', anemone.status('Selene').online == false);
check('hidden player still gets statuses', selene.status('Anemone').online == true);
selene.store.data.relay.hidden = false;
selene.store.data.relay.share_zone = true;
selene.store.data.relay.share_job = true;
selene.sync();

-- Appearing offline keeps your last zone and job as "last seen" details, but turning one
-- off while invisible takes it off the relay right away (not when you're next visible).
anemone.sync();
selene.store.data.relay.hidden = true;
selene.sync();
anemone.sync();
local sz = anemone.status('Selene');
check('invisible: offline, last zone and job kept', sz.online == false and sz.zone == 230 and sz.job == 6, json.encode(sz));
selene.store.data.relay.share_zone = false;
selene.sync();
anemone.sync();
sz = anemone.status('Selene');
check('turning zone off while invisible clears it', sz.online == false and sz.zone == nil and sz.job == 6, json.encode(sz));
selene.store.data.relay.share_job = false;
selene.sync();
anemone.sync();
sz = anemone.status('Selene');
check('...and job too', sz.online == false and sz.zone == nil and sz.job == nil and sz.lvl == nil, json.encode(sz));
selene.store.data.relay.hidden = false;
selene.store.data.relay.share_zone = true;
selene.store.data.relay.share_job = true;
selene.sync();

-- Logging out sends "offline".
selene.me = { logged_in = false };
for _ = 1, 300 do selene.relay:tick(selene.ctx()); if (selene.relay.req == nil and selene.relay.online_as == nil) then break; end; socket.sleep(0.01); end
for _ = 1, 300 do selene.relay:tick(selene.ctx()); if (selene.relay.req == nil) then break; end; socket.sleep(0.01); end
anemone.sync();
check('logout shows offline', anemone.status('Selene').online == false and (anemone.status('Selene').last_seen or 0) > 0);
check('logged-out client waits', selene.relay.state == 'waiting');
check('relay accepted the logout report', selene.relay.last_offline.reason == 'logged out'
    and selene.relay.last_offline.result == 'accepted');
selene.me = { logged_in = true, name = 'Selene', zone = 230, job = 6, lvl = 70 };
selene.sync();

-- Bob installs later and links by sending Anemone a code, but hasn't added Anemone yet.
local bob = player('Bob', 100, 1, 50);
bob.sync(); bob.sync();
body = bob.code('Anemone');
check('bob gets a code', body and body.code);
body, err = anemone.confirm('Bob', body and body.code or '');
check('anemone confirms bob', body and body.linked, err);
anemone.sync();
local b = anemone.status('Bob');
check('linked but bob has not added anemone', b and b.linked and b.sharing == false, json.encode(b or {}));
bob.store:add('Anemone', os.time());
bob.sync();
anemone.sync();
check('bob live after adding back', anemone.status('Bob').sharing and anemone.status('Bob').online);

-- A change made while a sync is on its way (blocking someone, appearing offline) goes out
-- right after it, not a whole interval later.
socket.sleep(0.6);
anemone.relay.next_sync = 0;
anemone.relay:tick(anemone.ctx());
check('a sync is on its way', anemone.relay.req ~= nil and anemone.relay.req_kind == 'sync');
anemone.relay:poke(os.time());
for _ = 1, 1500 do anemone.relay:tick(anemone.ctx()); if (anemone.relay.req == nil) then break; end; socket.sleep(0.01); end
check('a change during a sync is sent right after it', anemone.relay.state == 'ok' and anemone.relay.next_sync <= anemone.relay.last_start + 16,
    anemone.relay.next_sync - anemone.relay.last_start);

-- The relay goes quiet: after a while nobody shows online (last known status instead), and when
-- it answers again, friends who were on don't set off a second "online" alert.
check('selene online before the outage', anemone.status('Selene').online == true, json.encode(anemone.status('Selene') or {}));
anemone.relay.last_ok = os.time() - 1000;
anemone.relay:tick(anemone.ctx());
local st = anemone.status('Selene');
check('no answer for long: last known status, not online', anemone.relay.stale and st.online == false and st.was_online == true, json.encode(st));
local notes_before_stale = #anemone.notes;
anemone.sync();
check('relay answers again: fresh status', not anemone.relay.stale and anemone.status('Selene').online == true);
check('...with no repeat online alert', table.concat(anemone.notes, ',', notes_before_stale + 1):find('online:Selene', 1, true) == nil,
    table.concat(anemone.notes, ',', notes_before_stale + 1));

-- Someone else signs up as "Selene": allowed, but it can't see or touch anything.
local fake = player('Selene', 1, 1, 1, { file = 'fake' });
fake.store:add('Anemone', os.time());
fake.sync(); fake.sync();
check('fake selene signs up fine', fake.relay.state == 'ok', fake.relay.message);
check('fake selene sees nothing', fake.status('Anemone') and fake.status('Anemone').linked == false);
anemone.sync();
check("anemone still sees the real selene's data", anemone.status('Selene').zone == 230, json.encode(anemone.status('Selene')));

-- An old addon version is told to update and stops retrying.
local old = player('Oldie', 1, 1, 1, { version = '1.9.9' });
old.sync();
check('old version told to update', old.relay.state == 'error' and old.relay.blocked ~= nil
    and old.relay.message:find('too old') ~= nil and old.relay.message:find('2.0.0', 1, true) ~= nil, old.relay.message);
old.relay.next_sync = 0;
old.relay:tick(old.ctx());
check('blocked client does not retry', old.relay.req == nil);

-- The relay owner deletes Bob's data: Bob's addon signs up again on its own, links are gone.
local admin_result, admin_err;
anemone.store.data.relay.admin_key = 'test-admin-key-123';
anemone.relay:admin(anemone.ctx(), 'purge', 'Bob', function (r, e2) admin_result, admin_err = r, e2; end);
for _ = 1, 500 do anemone.relay:tick(anemone.ctx()); if (admin_result or admin_err) then break; end; socket.sleep(0.01); end
check('admin purge', admin_result and admin_result.purged == 1, admin_err or json.encode(admin_result or {}));
bob.sync(); bob.sync(); bob.sync();
check('purged install signs up again', bob.relay.state == 'ok' and bob.store:token(SERVER, 'Bob') ~= nil, bob.relay.message);
check('and has to link again', bob.status('Anemone') and bob.status('Anemone').linked == false, json.encode(bob.status('Anemone') or {}));

-- A link request queued before sign-up waits for it.
local fay = player('Fay', 1, 1, 1);
local fay_body;
fay.relay:request_code(fay.ctx(), 'Anemone', function (r) fay_body = r; end);
fay.sync(); -- signs up
for _ = 1, 500 do fay.relay:tick(fay.ctx()); if (fay_body) then break; end; socket.sleep(0.01); end
check('queued request runs after sign-up', fay_body and fay_body.code, json.encode(fay_body or {}));

-- Wrong relay key.
local badkey = player('Carl', 1, 1, 1);
badkey.store.data.relay.key = 'nope';
badkey.sync();
check('bad relay key explained', badkey.relay.message and badkey.relay.message:find('relay key') ~= nil, badkey.relay.message);

-- Relay down: backs off instead of hammering.
local down = player('Dana', 1, 1, 1);
down.store.data.relay.url = 'http://127.0.0.1:9';
down.sync();
check('unreachable relay backs off', down.relay.state == 'error' and down.relay.next_sync > os.time() + 10, down.relay.message);

-- No cacert.pem: an https relay is never contacted at all, and the reason is shown.
local nocert = player('Nell', 1, 1, 1);
nocert.store.data.relay.url = 'https://127.0.0.1:9';
for _ = 1, 5 do nocert.relay:tick(nocert.ctx()); end
check('no cacert.pem: nothing is sent', nocert.relay.req == nil and nocert.relay.state == 'error'
    and (nocert.relay.message or ''):find('cacert.pem', 1, true) ~= nil, nocert.relay.message);
local _, ncerr = nocert.code('Anemone');
check('...and link requests say why', ncerr ~= nil and ncerr:find('cacert.pem', 1, true) ~= nil, ncerr);

-- Changing the relay address: the old relay hears you left (with its own token), the new one
-- gets a sign-up of its own, and no token ever goes to a relay that didn't issue it.
local http = require('fl_http');
local real_new, sent = http.new, {};
http.new = function (opts) table.insert(sent, opts); return real_new(opts); end
local url_a = anemone.store:relay().url;
local token_a = anemone.store:token(SERVER, 'Anemone');
anemone.sync();
check('selene sees anemone before the switch', selene.sync() and selene.status('Anemone').online == true, json.encode(selene.status('Anemone') or {}));
anemone.store.data.relay.url = ('http://localhost:%d'):format(PORT);
anemone.sync(); -- the old relay hears we left
anemone.sync(); -- sign-up at the new address
anemone.sync(); -- first sync there
local token_b = anemone.store:token(SERVER, 'Anemone');
check('the new address gets its own sign-up', anemone.relay.state == 'ok' and token_b ~= nil and token_b ~= token_a, anemone.relay.message);
check('the old token stays with the old address', anemone.store:token(SERVER, 'Anemone', url_a) == token_a);
selene.sync();
check('the old relay heard we left', selene.status('Anemone').online == false, json.encode(selene.status('Anemone') or {}));
anemone.store.data.relay.url = ''; -- back to the address from defaults.json
anemone.sync(); -- the new relay hears we left
anemone.sync();
check('switching back reuses the old token, links intact', anemone.store:token(SERVER, 'Anemone') == token_a
    and anemone.status('Selene') ~= nil and anemone.status('Selene').linked == true, json.encode(anemone.status('Selene') or {}));
http.new = real_new;
local leaked, to_b = false, 0;
for _, o in ipairs(sent) do
    local body = o.body or '';
    if (o.url:find('://localhost', 1, true)) then
        to_b = to_b + 1;
        if (body:find(token_a, 1, true)) then leaked = true; end
    elseif (token_b ~= nil and body:find(token_b, 1, true)) then
        leaked = true;
    end
end
check('no token went to a relay that did not issue it', to_b >= 3 and not leaked, ('%d requests to the new address'):format(to_b));

-- Over the relay's 200-name limit: syncing carries on with 200 names (linked friends first),
-- and goes back to the whole list once it fits.
local gus = player('Gus', 1, 1, 1);
local zoey = player('Zoey', 2, 2, 2);
gus.store:add('Zoey', os.time());
zoey.store:add('Gus', os.time());
gus.sync(); gus.sync(); zoey.sync(); zoey.sync();
local zc = zoey.code('Gus');
gus.confirm('Zoey', zc and zc.code or '');
gus.sync();
check('gus and zoey linked', gus.status('Zoey') and gus.status('Zoey').linked == true, json.encode(gus.status('Zoey') or {}));
local letters, pals = 'abcdefghijklmnopqrstuvwxyz', {};
for i = 0, 204 do
    local n = 'Pal' .. letters:sub(i % 26 + 1, i % 26 + 1) .. letters:sub(math.floor(i / 26) + 1, math.floor(i / 26) + 1);
    table.insert(pals, n);
    gus.store:add(n, os.time());
end
gus.sync();
local count = 0;
for _ in pairs(gus.relay.statuses) do count = count + 1; end
check('over 200 names: still syncing, with 200 of them', gus.relay.state == 'ok' and count == 200 and gus.relay.capped ~= nil
    and gus.relay.capped.sent == 200 and gus.relay.capped.total == 206, tostring(gus.relay.message) .. ' / ' .. count);
check('linked friends come first', gus.status('Zoey') ~= nil and gus.status('Zoey').linked == true);
check('told once in chat', gus.noted('capped:nil'));
for i = 1, 10 do gus.store:remove(pals[i]); end
gus.sync();
count = 0;
for _ in pairs(gus.relay.statuses) do count = count + 1; end
check('back under the limit: the whole list again', gus.relay.state == 'ok' and gus.relay.capped == nil and count == 196, count);

-- Blocking removes the live-status link too, so adding them back takes a new tell.
-- (Just removing someone keeps the link, so adding back restores it.)
gus.store:block('Zoey', os.time());
gus.store:queue_unlink('Zoey');
gus.relay.unlink_check = true;
local gus_url = gus.store:relay().url;
for _ = 1, 1500 do
    gus.relay:tick(gus.ctx());
    if (#gus.store:pending_unlinks(gus_url, SERVER, 'Gus') == 0 and not gus.relay.unlinking) then break; end
    socket.sleep(0.01);
end
check('blocking sends the unlink', #gus.store:pending_unlinks(gus_url, SERVER, 'Gus') == 0);
zoey.sync();
check('the link is gone for the other side', zoey.status('Gus') ~= nil and zoey.status('Gus').linked == false, json.encode(zoey.status('Gus') or {}));
gus.store:add('Zoey', os.time()); -- adding back also unblocks
gus.sync();
check('adding back after a block needs a new tell', gus.status('Zoey') ~= nil and gus.status('Zoey').linked == false, json.encode(gus.status('Zoey') or {}));

-- Shutdown (unload) sends offline right away.
check('selene online before shutdown', anemone.sync() and anemone.status('Selene').online == true, json.encode(anemone.status('Selene') or {}));
selene.relay:shutdown(selene.ctx());
anemone.sync();
check('shutdown reported offline', anemone.status('Selene').sharing and anemone.status('Selene').online == false,
    json.encode(anemone.status('Selene') or {}));

-- Relay switched off: statuses clear, nothing is sent, queued requests fail politely.
local off_err;
selene.relay:request_code(selene.ctx(), 'Anemone', function (_, e2) off_err = e2; end);
selene.store.data.relay.enabled = false;
selene.relay:tick(selene.ctx());
check('disabled relay goes quiet', selene.relay.state == 'off' and next(selene.relay.statuses) == nil and selene.relay.req == nil);
check('queued request fails when turned off', off_err ~= nil and off_err:find('off') ~= nil, off_err);
local _, e3 = selene.code('Anemone');
check('requests refused while off', e3 ~= nil and e3:find('off') ~= nil, e3);

os.execute('rm -rf ' .. tmp);
print(('\n%d passed, %d failed'):format(passed, failed));
os.exit(failed == 0 and 0 or 1);
