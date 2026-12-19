-- Unit tests for fl_util.lua. Run: luajit tests/test_util.lua
package.path = arg[0]:gsub('[^/]+$', '') .. '../addon/friends/?.lua;' .. package.path;
local util = require('fl_util');
local passed, failed = 0, 0;
local function eq(name, got, want)
    if (got == want) then passed = passed + 1; print('ok   ' .. name);
    else failed = failed + 1; print(('FAIL %s :: got %s, want %s'):format(name, tostring(got), tostring(want))); end
end

eq('norm_name casing', util.norm_name('aNEMONE'), 'Anemone');
eq('norm_name trims', util.norm_name('  selene '), 'Selene');
eq('norm_name too short', util.norm_name('Al'), nil);
eq('norm_name too long', util.norm_name(('a'):rep(16)), nil);
eq('norm_name digits', util.norm_name('Bob1'), nil);
eq('norm_name space inside', util.norm_name('Bo b'), nil);
eq('norm_name nil', util.norm_name(nil), nil);

eq('note trims and joins lines', util.clean_note('  PLD main\n  met in   Kuftal '), 'PLD main met in Kuftal');
eq('note empty clears', util.clean_note('   '), nil);
eq('note capped at 100', #util.clean_note(('x'):rep(150)), 100);
eq('note non-string', util.clean_note(5), nil);
-- Limits count characters, so Japanese (3 bytes each) is never cut mid-character.
local A = '\227\129\130'; -- "あ"
eq('note counts characters, not bytes', util.clean_note(A:rep(120)), A:rep(100));
eq('note keeps a short Japanese note whole', util.clean_note(A:rep(40)), A:rep(40));
eq('group counts characters, not bytes', util.clean_group(A:rep(25)), A:rep(20));
eq('group never ends on half a character', util.clean_group(('a'):rep(19) .. A .. A), ('a'):rep(19) .. A);
eq('cut_chars mixed widths', util.cut_chars('é' .. A .. 'xyz', 3), 'é' .. A .. 'x');
eq('cut_chars shorter string unchanged', util.cut_chars('abc', 10), 'abc');
eq('cut_chars empty', util.cut_chars('', 5), '');
eq('search by zone', util.matches('Bob', nil, 'jeuno', nil, 'Lower Jeuno'), true);
eq('search by subjob', util.matches('Bob', nil, 'mnk', nil, nil, 'WAR50/MNK25'), true);
eq('search empty matches all', util.matches('Selene', nil, '  '), true);
eq('search by name, any case', util.matches('Selene', nil, 'LEN'), true);
eq('search by note', util.matches('Bob', 'PLD main', 'pld'), true);
eq('search no match', util.matches('Bob', 'PLD main', 'whm'), false);
eq('search is literal, not a pattern', util.matches('Bob', 'a.b', '.'), true);
eq('search pattern chars safe', util.matches('Bob', nil, '%['), false);

eq('status trims to one line', util.clean_status('  LFG\n  Kuftal  '), 'LFG Kuftal');
eq('status empty clears', util.clean_status('   '), nil);
eq('status capped at 40', #util.clean_status(('x'):rep(60)), 40);
eq('status never cuts a character in half', util.clean_status(('\226\152\133'):rep(45)), ('\226\152\133'):rep(40));
eq('duration under a minute', util.duration(30), '<1m');
eq('duration minutes', util.duration(35 * 60 + 10), '35m');
eq('duration hours and minutes', util.duration(2 * 3600 + 15 * 60), '2h 15m');
eq('duration whole hours', util.duration(2 * 3600), '2h');
eq('duration long', util.duration(14 * 3600 + 20 * 60), '14h');
eq('duration nonsense', util.duration(nil), '<1m');
eq('group trims and caps', util.clean_group('  my   static group with a long name  '), 'my static group with');
eq('group empty clears', util.clean_group('  '), nil);
eq('search by group', util.matches('Bob', nil, 'link', 'Linkshell'), true);
eq('search group no match', util.matches('Bob', nil, 'static', 'Linkshell'), false);
eq('job abbr', util.job_abbr(3), 'WHM');
eq('job abbr none', util.job_abbr(0), nil);

eq('job full', util.job_string(3, 75, 5, 37), 'WHM75/RDM37');
eq('job no sub', util.job_string(1, 50, 0, 0), 'WAR50');
eq('job none', util.job_string(0, 0), '');
eq('job unknown id', util.job_string(99, 1), '');

eq('ago never', util.ago(0, 1000), 'never');
eq('ago just now', util.ago(990, 1000), 'just now');
eq('ago minutes', util.ago(1000 - 300, 1000), '5m ago');
eq('ago hours', util.ago(100000 - 7200, 100000), '2h ago');
eq('ago days', util.ago(1000000 - 3 * 86400, 1000000), '3d ago');
eq('ago future clamps', util.ago(2000, 1000), 'just now');

eq('server basic', util.parse_server('--server play.horizonxi.com --user bob'), 'play.horizonxi.com');
eq('server equals', util.parse_server('--user x --server=Bootstrap.Example.COM'), 'bootstrap.example.com');
eq('server quoted', util.parse_server('--server "1.2.3.4:54231"'), '1.2.3.4:54231');
eq('server missing', util.parse_server('/game eAZcFcB'), nil);
eq('server nil', util.parse_server(nil), nil);

eq('url trims slash', util.clean_url('https://a.b.workers.dev/'), 'https://a.b.workers.dev');
eq('url with port', util.clean_url('http://127.0.0.1:8787'), 'http://127.0.0.1:8787');
eq('url with path', util.clean_url('https://example.com/friends/'), 'https://example.com/friends');
eq('url rejects scheme', util.clean_url('ftp://x.com'), nil);
eq('url rejects spaces', util.clean_url('https://a b.com'), nil);

local a = util.args('/fl add Selene "Bob" carl');
eq('args count', #a, 5);
eq('args quoted', a[4], 'Bob');
eq('args last', a[5], 'carl');
eq('args empty', #util.args('   '), 0);

local pkt = string.char(0x17, 0x0A, 0, 0, 5, 0, 230, 0) .. 'Selene' .. ('\0'):rep(9) .. 'hi\0';
local kind, zone, name, msg = util.parse_chat(pkt);
eq('chat kind', kind, 5);
eq('chat zone', zone, 230);
eq('chat name', name, 'Selene');
eq('chat message', msg, 'hi');
local big = string.char(0x17, 0, 0, 0, 3, 0, 0x2C, 0x01) .. 'Fifteenletters' .. 'x' .. 'msg';
eq('chat 16-bit zone', select(2, util.parse_chat(big)), 300);
eq('chat full-length name', select(3, util.parse_chat(big)), 'Fifteenlettersx');
eq('chat message without terminator', select(4, util.parse_chat(big)), 'msg');
eq('chat too short', util.parse_chat('abc'), nil);

-- link codes in tells
eq('verify message', util.verify_message('7K2M9Q'), '[friends] verify 7K2M9Q');
eq('parse verify', util.parse_verify('[friends] verify 7K2M9Q'), '7K2M9Q');
eq('parse verify lowercase', util.parse_verify('[Friends] Verify 7k2m9q'), '7K2M9Q');
eq('parse verify with text around', util.parse_verify('hey! [friends] verify 7K2M9Q thanks'), '7K2M9Q');
eq('parse verify wrong length', util.parse_verify('[friends] verify 7K2M9'), nil);
eq('parse verify bad letters', util.parse_verify('[friends] verify 7K2M9U'), nil);
eq('parse verify plain chat', util.parse_verify('verify 7K2M9Q'), nil);
eq('parse verify nil', util.parse_verify(nil), nil);
eq('round trip', util.parse_verify(util.verify_message('ABCDEF')), 'ABCDEF');

-- versions
eq('version older', util.version_lt('2.0.0', '2.0.1'), true);
eq('version newer', util.version_lt('2.1.0', '2.0.9'), false);
eq('version equal', util.version_lt('2.0.0', '2.0.0'), false);
eq('version numeric not text', util.version_lt('2.0.9', '2.0.10'), true);
eq('version junk is older', util.version_lt('test', '2.0.0'), true);
eq('version bad latest ignored', util.version_lt('2.0.0', 'soon'), false);

-- status_for priorities
local now = 100000;
local live_on = { linked = true, sharing = true, online = true, zone = 245, job = 3, lvl = 75 };
local live_off = { linked = true, sharing = true, online = false, last_seen = now - 7200, zone = 245 };
eq('live online wins', util.status_for(live_on, { t = now - 5, how = 'tell' }, now - 1, now, 1).kind, 'online');
eq('nearby beats seen', util.status_for(nil, { t = now - 5, how = 'tell' }, now - 2, now, 7).kind, 'nearby');
eq('nearby uses my zone', util.status_for(nil, nil, now - 2, now, 7).zone, 7);
eq('stale nearby ignored', util.status_for(nil, nil, now - 60, now, 7).kind, 'unknown');
-- Live status wins over everything for friends who share it, online or offline.
local s = util.status_for(live_off, { t = now - 30, how = 'linkshell' }, nil, now, 1);
eq('live offline beats a fresh sighting', s.kind .. ':' .. s.t .. ':' .. s.zone, 'offline:' .. (now - 7200) .. ':245');
s = util.status_for(live_off, nil, now - 1, now, 7);
eq('live offline beats standing nearby', s.kind, 'offline');
s = util.status_for(live_on, nil, now - 1, now, 7);
eq('live online keeps the relay zone over nearby', s.kind .. ':' .. s.zone, 'online:245');
eq('live offline is linked', s.linked, true);
s = util.status_for({ linked = true, sharing = true, online = true, since = now - 600, msg = 'LFG' }, nil, nil, now, 1);
eq('live online carries since and status', s.kind .. ':' .. s.since .. ':' .. s.msg, 'online:' .. (now - 600) .. ':LFG');
s = util.status_for({ linked = true, sharing = true, online = false }, nil, nil, now, 1);
eq('hidden times: offline with no time', s.kind .. ':' .. s.t, 'offline:0');
s = util.status_for(nil, { t = now - 30, how = 'linkshell', zone = 100 }, nil, now, 1);
eq('recent sighting without live', s.kind .. ':' .. tostring(s.recent) .. ':' .. s.zone, 'seen:true:100');
s = util.status_for(nil, { t = now - 3600, how = 'party' }, nil, now, 1);
eq('old sighting is not recent', s.kind .. ':' .. tostring(s.recent), 'seen:false');
s = util.status_for({ linked = true, sharing = false }, { t = now - 30, how = 'tell' }, nil, now, 1);
eq('linked but not sharing uses sightings', s.kind .. ':' .. tostring(s.unshared), 'seen:true');
s = util.status_for({ name = 'X', linked = false }, nil, nil, now, 1);
eq('not linked shows nothing extra', s.kind .. tostring(s.linked) .. tostring(s.unshared), 'unknownfalsefalse');
s = util.status_for({ linked = true, sharing = false }, nil, nil, now, 1);
eq('linked but not sharing', s.kind .. tostring(s.unshared), 'unknowntrue');
s = util.status_for({ linked = true, sharing = false, online = true, zone = 5 }, nil, nil, now, 1);
eq('no live data without sharing', s.kind, 'unknown');
s = util.status_for({ linked = false }, { t = now - 9000 }, nil, now, 1);
eq('not linked falls back to sightings', s.kind, 'seen');

local rows = util.sort_rows({
    { name = 'Zed', status = { kind = 'unknown' } },
    { name = 'Una', status = { kind = 'unknown', unshared = true } },
    { name = 'Old', status = { kind = 'seen', t = now - 9000 } },
    { name = 'Amy', status = { kind = 'offline', t = now - 100 } },
    { name = 'Bob', status = { kind = 'online' } },
    { name = 'Ann', status = { kind = 'online' } },
    { name = 'Cat', status = { kind = 'seen', recent = true, t = now - 10 } },
    { name = 'Dan', status = { kind = 'nearby' } },
    { name = 'New', status = { kind = 'seen', t = now - 1000 } },
});
local order = {};
for _, r in ipairs(rows) do table.insert(order, r.name); end
eq('sort order', table.concat(order, ','), 'Ann,Bob,Dan,Cat,Amy,New,Old,Una,Zed');
rows = util.sort_rows({
    { name = 'Bob', status = { kind = 'online' } },
    { name = 'Zed', pinned = true, status = { kind = 'unknown' } },
    { name = 'Amy', pinned = true, status = { kind = 'online' } },
    { name = 'Cat', status = { kind = 'unknown' } },
});
order = {};
for _, r in ipairs(rows) do table.insert(order, r.name); end
eq('pinned first, then the usual order', table.concat(order, ','), 'Amy,Zed,Bob,Cat');

-- Sorting by a clicked column header.
local function sorted(spec, list)
    local copy = {};
    for _, r in ipairs(list) do table.insert(copy, r); end
    util.sort_rows(copy, spec);
    local names = {};
    for _, r in ipairs(copy) do table.insert(names, r.name); end
    return table.concat(names, ',');
end
local people = {
    { name = 'Cat', where = 'Lower Jeuno', job_name = 'WHM', job_lvl = 75, note = 'healer', status = { kind = 'online' } },
    { name = 'amy', where = '', job_name = 'BLM', job_lvl = 60, status = { kind = 'unknown' } },
    { name = 'Bob', where = 'Bastok Markets', job_name = 'WHM', job_lvl = 30, note = 'Alt', status = { kind = 'seen', t = now - 50, recent = true } },
    { name = 'Dan', where = 'Kazham', status = { kind = 'offline', t = now - 9000 } },
};
eq('sort by name, any case', sorted({ key = 'name' }, people), 'amy,Bob,Cat,Dan');
eq('sort by name reversed', sorted({ key = 'name', desc = true }, people), 'Dan,Cat,Bob,amy');
eq('sort by where, empty last', sorted({ key = 'where' }, people), 'Bob,Dan,Cat,amy');
eq('sort by where reversed, empty still last', sorted({ key = 'where', desc = true }, people), 'Cat,Dan,Bob,amy');
eq('sort by job, then higher level first', sorted({ key = 'job' }, people), 'amy,Cat,Bob,Dan');
eq('sort by note, empty last', sorted({ key = 'note' }, people), 'Bob,Cat,amy,Dan');
eq('sort by status is the normal order', sorted({ key = 'status' }, people), sorted(nil, people));
eq('sort by status reversed', sorted({ key = 'status', desc = true }, people), 'amy,Dan,Bob,Cat');
people[4].pinned = true;
eq('pinned stays on top whatever the sort', sorted({ key = 'name' }, people), 'Dan,amy,Bob,Cat');

print(('\n%d passed, %d failed'):format(passed, failed));
os.exit(failed == 0 and 0 or 1);
