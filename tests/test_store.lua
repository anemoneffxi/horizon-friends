-- Saved data: loading older saves, and group create/rename/delete.
-- Run from the project root: luajit tests/test_store.lua
T = function (t) return t; end -- Ashita's table helper; json.lua only needs the constructor
local here = (arg and arg[0] or ''):match('^(.*[/\\])') or './';
package.path = here .. '../addon/friends/?.lua;' .. here .. 'shim/?.lua;' .. package.path;
local DIR = os.tmpname();
os.remove(DIR);
os.execute('mkdir -p "' .. DIR .. '"');
local store = require('fl_store');
local json = require('json');
local passed, fails = 0, 0;
local function check(name, ok, extra)
    print((ok and 'ok   ' or 'FAIL ') .. name .. (ok and '' or ('  ' .. tostring(extra))));
    if (ok) then passed = passed + 1; else fails = fails + 1; end
end

-- A 2.1.0 save: friends carry groups, there's no group list (two spellings of one group).
local f = io.open(DIR .. '/friends.json', 'wb');
f:write(json.encode({ version = 2, friends = {
    Bob = { added = 1, group = 'Linkshell' }, Carl = { added = 2, group = 'linkshell' },
    Dee = { added = 3, group = 'Crafters' }, Eve = { added = 4 } }, blocked = {} }));
f:close();
local s = store.new(DIR .. '/friends.json', '/nonexistent/defaults.json');
local groups, counts = s:groups();
check('old save: groups list built from friends', #groups == 2 and groups[1] == 'Crafters' and groups[2]:lower() == 'linkshell', table.concat(groups, ','));
check('old save: one spelling per group', s.data.friends.Bob.group == s.data.friends.Carl.group and counts[groups[2]] == 2);
check('old save: no group stays none', s.data.friends.Eve.group == nil);

-- A save with a messy group list (duplicates, blanks, a non-table).
f = io.open(DIR .. '/friends2.json', 'wb');
f:write(json.encode({ version = 2, friends = { Bob = { added = 1, group = 'STATIC' } }, blocked = {}, groups = { 'Static', 'static', '', '  ', 'Empty One' } }));
f:close();
s = store.new(DIR .. '/friends2.json', '/nonexistent/defaults.json');
groups, counts = s:groups();
check('messy list: deduped, blanks dropped', #groups == 2 and groups[1] == 'Empty One' and groups[2] == 'Static', table.concat(groups, ','));
check('messy list: friend uses the saved spelling', s.data.friends.Bob.group == 'Static' and counts.Static == 1 and counts['Empty One'] == 0);

-- Rename onto an existing group merges them; delete clears members.
s:create_group('Party');
s:set_group('Bob', 'Party');
local target, was = s:rename_group('party', 'empty one');
groups, counts = s:groups();
check('rename onto another group merges', target == 'Empty One' and was == 'Party' and #groups == 2 and counts['Empty One'] == 1, table.concat(groups, ','));
local g, moved = s:delete_group('EMPTY ONE');
check('delete clears members', g == 'Empty One' and moved == 1 and s.data.friends.Bob.group == nil);
check('delete unknown group', s:delete_group('Nope') == nil);
check('rename to blank refused', s:rename_group('Static', '   ') == nil);

-- The defaults.json that ships: live status stays off until a player turns it on,
-- and then the preset relay address and key are used without typing anything.
local shipped_path = here .. '../addon/friends/defaults.json';
local fresh = store.new(DIR .. '/brand-new.json', shipped_path);
local cfg = fresh:relay();
local shipped = json.decode(io.open(shipped_path, 'rb'):read('*a'));
check('shipped defaults keep live status off', shipped.relay_enabled == false and cfg.enabled == false);
fresh.data.relay.enabled = true;
cfg = fresh:relay();
check('turning it on uses the preset relay', cfg.enabled and cfg.url == (shipped.relay_url or '') and cfg.key == (shipped.relay_key or ''),
    cfg.url .. ' / ' .. cfg.key);

-- Saves and loads back.
s:create_group('Kept Empty');
s:save();
local again = store.new(DIR .. '/friends2.json', '/nonexistent/defaults.json');
groups = again:groups();
check('empty groups survive a reload', table.concat(groups, ',') == 'Kept Empty,Static', table.concat(groups, ','));

local function write(path, t) local h = io.open(path, 'wb'); h:write(json.encode(t)); h:close(); end
local function read(path) local h = io.open(path, 'rb'); if (h == nil) then return nil; end local t = h:read('*a'); h:close(); return t; end

-- Tokens belong to one relay address: a token is never handed to a different relay.
local defaults_a = DIR .. '/defaults-a.json';
write(defaults_a, { relay_enabled = true, relay_url = 'https://relay-a.example/', relay_key = 'k' });
-- A 2.1.0 save keeps tokens per game server only: they move under the relay in use.
write(DIR .. '/old-tokens.json', { version = 2, friends = {}, blocked = {},
    relay = { tokens = { ['play.horizonxi.com'] = { Anemone = 'TOKENOLD', Meraki = 'TOKENMULE' } } } });
local t = store.new(DIR .. '/old-tokens.json', defaults_a);
check('old tokens move under the relay in use', t:token('play.horizonxi.com', 'Anemone') == 'TOKENOLD'
    and t.data.relay.tokens['https://relay-a.example'] ~= nil and t.data.relay.tokens['play.horizonxi.com'] == nil, json.encode(t.data.relay.tokens));
t.data.relay.url = 'https://relay-b.example';
check('another relay address has no token', t:token('play.horizonxi.com', 'Anemone') == nil);
t:set_token('play.horizonxi.com', 'Anemone', 'TOKENB');
check('its own token is kept separately', t:token('play.horizonxi.com', 'Anemone') == 'TOKENB'
    and t:token('play.horizonxi.com', 'Anemone', 'https://relay-a.example') == 'TOKENOLD');
t.data.relay.url = '';
check('switching back finds the first token', t:token('play.horizonxi.com', 'Anemone') == 'TOKENOLD');
local reloaded = store.new(DIR .. '/old-tokens.json', defaults_a);
check('tokens per address survive a reload', reloaded:token('play.horizonxi.com', 'Anemone', 'https://relay-b.example') == 'TOKENB'
    and reloaded:token('play.horizonxi.com', 'Meraki', 'https://relay-a.example') == 'TOKENMULE');

-- Blocking queues a link removal for each of your sign-ups; unblocking first cancels it.
local A, B, S = 'https://relay-a.example', 'https://relay-b.example', 'play.horizonxi.com';
t:queue_unlink('Vex');
check('unlink queued for every sign-up', #t:pending_unlinks(A, S, 'Anemone') == 1 and #t:pending_unlinks(A, S, 'Meraki') == 1
    and #t:pending_unlinks(B, S, 'Anemone') == 1, json.encode(t.data.relay.unlinks));
t:unlink_done(A, S, 'Anemone', 'Vex');
check('done for one sign-up, still waiting on the others', #t:pending_unlinks(A, S, 'Anemone') == 0 and #t:pending_unlinks(A, S, 'Meraki') == 1);
t:cancel_unlink('Vex');
check('unblocking cancels the rest', next(t.data.relay.unlinks) == nil, json.encode(t.data.relay.unlinks));
t:queue_unlink('Wren');
t:set_token(S, 'Meraki', nil, A);
check('a sign-up that is gone drops its queue', #t:pending_unlinks(A, S, 'Meraki') == 0 and #t:pending_unlinks(A, S, 'Anemone') == 1);

-- A save that fails part way never loses the previous save, and says why.
local path = DIR .. '/safe.json';
local ss = store.new(path, '/nonexistent/defaults.json');
ss:add('Bob', 1);
check('first save', ss:save() == true and read(path):find('"Bob"') ~= nil);
ss:add('Carl', 2);
local real_open = io.open;
io.open = function (p, mode)
    if (p == path .. '.tmp') then
        return { write = function () return nil, 'No space left on device'; end, close = function () return true; end };
    end
    return real_open(p, mode);
end
local ok_save, save_err = ss:save();
io.open = real_open;
check('a failed write reports failure', ok_save == false and tostring(save_err):find('No space') ~= nil and ss.save_error ~= nil and ss.dirty == true, tostring(save_err));
check('...and the previous save is untouched', read(path):find('"Bob"') ~= nil and read(path):find('"Carl"') == nil);
check('...and no half-written copy is left', read(path .. '.tmp') == nil);
-- The swap fails (on Windows a rename can't replace a file): the old file goes back in place.
local real_rename = os.rename;
os.rename = function (a, b) if (a == path .. '.tmp') then return nil, 'denied'; end return real_rename(a, b); end
ok_save = ss:save();
os.rename = real_rename;
check('a failed swap reports failure', ok_save == false and ss.dirty == true);
check('...and puts the old file back', read(path) ~= nil and read(path):find('"Bob"') ~= nil and read(path):find('"Carl"') == nil);
check('saving works again afterwards', ss:save() == true and ss.save_error == nil and ss.dirty == false and read(path):find('"Carl"') ~= nil);
check('the previous save is kept as .bak', (read(path .. '.bak') or ''):find('"Bob"') ~= nil and read(path .. '.bak'):find('"Carl"') == nil);
-- Interrupted between steps: the previous save (.bak), or the new copy (.tmp) if it was written in full.
os.remove(path);
local rec = store.new(path, '/nonexistent/defaults.json');
check('missing save: the previous one comes back from .bak', rec:is_friend('Bob') and rec.dirty == true);
write(path .. '.tmp', { version = 2, friends = { Bob = { added = 1 }, Carl = { added = 2 }, Dee = { added = 3 } }, blocked = {} });
rec = store.new(path, '/nonexistent/defaults.json');
check('...or the new copy from .tmp', rec:is_friend('Dee'));
f = io.open(path, 'wb'); f:write('{"friends": {"Bob"'); f:close(); -- damaged
rec = store.new(path, '/nonexistent/defaults.json');
check('damaged save: kept aside as .bad, and a good copy loaded', read(path .. '.bad') ~= nil and rec:is_friend('Dee'));

-- Simulate running out of space when restoring the only valid copy.
for _, suffix in ipairs({ '.tmp', '.bak' }) do
    os.remove(path);
    os.remove(path .. '.tmp');
    os.remove(path .. '.bak');
    write(path .. suffix, { friends = { Dee = { added = 3 } } });
    rec = store.new(path, '/nonexistent/defaults.json');
    io.open = function (p, mode)
        local file = real_open(p, mode);
        if (mode ~= 'wb') then return file; end
        return { write = function () return nil, 'disk full'; end, close = function () return file:close(); end };
    end
    local saved = rec:save();
    io.open = real_open;
    check('failed recovery preserves ' .. suffix, not saved and store.new(path, '/nonexistent/defaults.json'):is_friend('Dee'));
    check('recovery retry restores primary from ' .. suffix, rec:save() and read(path):find('"Dee"') ~= nil);
end

os.execute('rm -rf "' .. DIR .. '"');
print(('%d passed, %d failed'):format(passed, fails));
os.exit(fails == 0 and 0 or 1);
