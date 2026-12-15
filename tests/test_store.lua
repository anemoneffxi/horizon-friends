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
os.execute('rm -rf "' .. DIR .. '"');
print(('%d passed, %d failed'):format(passed, fails));
os.exit(fails == 0 and 0 or 1);
