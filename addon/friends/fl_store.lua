--[[
* friends - saved data.
*
* One JSON file shared by all characters on this install:
*   <Ashita>\config\addons\friends\friends.json
* Relay address/key can also come from defaults.json in the addon folder, so a
* pre-configured copy can be handed to friends.
--]]

local json = require('json');
local util = require('fl_util');

local store = {};
store.__index = store;

local function fresh()
    return {
        version = 2,
        friends = {},   -- name -> { added, note, pinned, group, seen = { t, how, zone, job, lvl, sjob, slvl }, searched }
        blocked = {},   -- name -> time you blocked them
        groups = {},    -- your groups (they stay until you delete them, even when empty)
        relay = {
            enabled = nil, -- nil = follow defaults.json
            url = '',
            key = '',
            server = '',   -- manual game-server override; '' = read it from Ashita's boot config
            share_zone = true,
            share_job = true,
            share_times = true, -- let friends see how long you've been on and when you were last on
            hidden = false, -- "appear offline"
            notify = true,       -- chat line when a friend comes online
            notify_links = true, -- chat line when someone sends you a link code
            notify_summary = true, -- list online friends when you log in
            sound = true,        -- play a sound when a friend comes online
            notify_pinned_only = false, -- online messages and sounds only for pinned friends
            sound_file = 'Chime', -- which one, from the addon's sounds folder
            tokens = {},    -- relay address -> { server -> { character -> token } }
            unlinks = {},   -- "address server character" -> { name = true }: links to remove after a block
            admin_key = '',
        },
        -- theme: 'xi' (game style) or 'plain'; color: a preset name from fl_theme, or 'custom' (custom_color)
        ui = { visible = true, theme = 'xi', color = 'navy', custom_color = { 0.30, 0.45, 0.80 }, opacity = 0.92, locked = false, overlay = false, overlay_min = false,
            compact = false, -- stack friend details even in a wide window
            hide_busy = true, collapsed = {}, -- collapsed: group name -> true
            overlay_scale = 1.0,      -- overlay text size, 0.7 to 1.5
            overlay_style = 'full',   -- 'full' (zone and job), 'names' (one per line) or 'row' (one line per group)
            overlay_seen = true },    -- include friends seen in the last 10 minutes
    };
end

-- Fills in any missing settings from the defaults without touching saved values.
local function fill(dst, src)
    for k, v in pairs(src) do
        if (dst[k] == nil) then
            dst[k] = (type(v) == 'table') and fill({}, v) or v;
        elseif (type(v) == 'table' and type(dst[k]) == 'table' and next(v) ~= nil) then
            fill(dst[k], v);
        end
    end
    return dst;
end

local function read_json(path)
    if (path == nil) then return nil, false; end
    local f = io.open(path, 'rb');
    if (f == nil) then return nil, false; end
    local text = f:read('*a');
    f:close();
    local ok, data = pcall(json.decode, text);
    if (not ok or type(data) ~= 'table') then return nil, true; end
    return data, true;
end

function store.new(path, defaults_path)
    local self = setmetatable({ path = path, dirty = false, last_save = 0 }, store);
    self.shipped = read_json(defaults_path) or {};
    local data, existed = read_json(path);
    if (data == nil and existed) then
        -- Keep a copy of a damaged file instead of silently overwriting it.
        os.remove(path .. '.bad');
        os.rename(path, path .. '.bad');
    end
    local recovered = false;
    if (data == nil) then
        -- Missing or damaged: a save was interrupted. Use its new copy if that was written
        -- in full, else the previous save (see store:save).
        data = read_json(path .. '.tmp') or read_json(path .. '.bak');
        recovered = data ~= nil;
    end
    self.data = fill(data or {}, fresh());
    if (recovered) then self.recovering = true; self:mark(true); end
    -- Normalize names in case the file was edited by hand.
    local friends = {};
    for name, entry in pairs(self.data.friends) do
        local n = util.norm_name(name);
        if (n ~= nil) then
            entry = (type(entry) == 'table') and entry or { added = 0 };
            entry.note = util.clean_note(entry.note);
            entry.pinned = (entry.pinned == true) or nil;
            entry.group = util.clean_group(entry.group);
            friends[n] = entry;
        end
    end
    self.data.friends = friends;
    local blocked = {};
    for name, t in pairs(self.data.blocked) do
        local n = util.norm_name(name);
        if (n ~= nil) then blocked[n] = tonumber(t) or 0; end
    end
    self.data.blocked = blocked;
    -- Groups: tidy the list, then make sure every friend's group is on it (one spelling each).
    local groups = {};
    for _, g in ipairs(type(self.data.groups) == 'table' and self.data.groups or {}) do
        g = util.clean_group(g);
        if (g ~= nil) then
            local dup = false;
            for _, have in ipairs(groups) do if (have:lower() == g:lower()) then dup = true; end end
            if (not dup) then table.insert(groups, g); end
        end
    end
    self.data.groups = groups;
    for _, e in pairs(self.data.friends) do
        if (e.group ~= nil) then e.group = self:find_group(e.group) or self:add_group(e.group); end
    end
    local u = self.data.ui;
    u.overlay_scale = math.max(0.7, math.min(1.5, tonumber(u.overlay_scale) or 1.0));
    if (u.overlay_style ~= 'names' and u.overlay_style ~= 'row') then u.overlay_style = 'full'; end
    u.overlay_seen = u.overlay_seen ~= false;
    self:migrate_tokens();
    if (type(self.data.relay.unlinks) ~= 'table') then self.data.relay.unlinks = {}; end
    self.data.dismissed = nil; -- 1.x friend requests; links now start with a tell
    self.data.version = 2;
    return self;
end

-- Up to 2.1.0, tokens were kept per game server only, so changing the relay address sent a
-- token to a relay it didn't come from. Now each relay address keeps its own. The old ones
-- belong to the relay in your settings now (a token from any earlier address was already
-- replaced when that relay didn't know it).
function store:migrate_tokens()
    local tokens = self.data.relay.tokens;
    if (type(tokens) ~= 'table') then tokens = {}; self.data.relay.tokens = tokens; end
    local old = {};
    for key, value in pairs(tokens) do
        if (type(key) ~= 'string' or type(value) ~= 'table') then
            tokens[key] = nil;
        elseif (not key:find('://', 1, true)) then
            old[key] = value; -- server -> { character -> token }
            tokens[key] = nil;
        end
    end
    local url = self:relay().url;
    if (next(old) == nil or url == '') then return; end
    tokens[url] = tokens[url] or {};
    for server, names in pairs(old) do
        tokens[url][server] = tokens[url][server] or {};
        for name, token in pairs(names) do
            if (type(token) == 'string' and tokens[url][server][name] == nil) then tokens[url][server][name] = token; end
        end
    end
    self:mark(true);
end

local function save_failed(self, err)
    self.save_error = tostring(err);
    self.dirty = true; -- try again later
    return false, self.save_error;
end

--[[
* Writes the save file without ever losing the previous one: the new copy goes to .tmp and is
* checked, the old file moves aside to .bak, then the new one takes its place. (Windows can't
* rename onto an existing file, hence the move aside.) If anything fails, the old file stays or
* comes back, and save_error says why. A copy of the previous save stays in .bak.
--]]
function store:save()
    local ok, text = pcall(json.encode, self.data);
    if (not ok) then return save_failed(self, 'could not encode: ' .. tostring(text)); end
    local tmp, bak = self.path .. '.tmp', self.path .. '.bak';
    -- The recovery source may be our only copy. Never truncate it on retry.
    if (self.recovering) then tmp = self.path .. '.restore'; end
    local f, oerr = io.open(tmp, 'wb');
    if (f == nil) then return save_failed(self, oerr or ('cannot write ' .. tmp)); end
    local wrote, werr = f:write(text);
    local closed, cerr = f:close();
    if (not wrote or not closed) then
        os.remove(tmp);
        return save_failed(self, werr or cerr or ('cannot write ' .. tmp));
    end
    local moved = false;
    if (not self.recovering) then
        os.remove(bak);
        moved = os.rename(self.path, bak);
    end
    if (not os.rename(tmp, self.path)) then
        if (moved) then os.rename(bak, self.path); end
        return save_failed(self, 'cannot replace ' .. self.path);
    end
    if (self.recovering) then
        os.remove(self.path .. '.tmp');
        self.recovering = nil;
    end
    self.dirty, self.save_error = false, nil;
    return true;
end

-- urgent = a change the user made (save within a couple of seconds);
-- otherwise it's a "seen" update, which is batched to once a minute.
function store:mark(urgent)
    self.dirty = true;
    if (urgent) then self.urgent = true; end
end

function store:tick(now)
    if (not self.dirty) then return; end
    if ((self.urgent and now - self.last_save >= 2) or now - self.last_save >= 60) then
        self.last_save = now;
        self.urgent = false;
        self:save();
    end
end

-- Friends -------------------------------------------------------------------

function store:is_friend(name) return name ~= nil and self.data.friends[name] ~= nil; end

function store:add(name, now)
    if (self.data.friends[name] ~= nil) then return false; end
    self.data.friends[name] = { added = now };
    self.data.blocked[name] = nil;
    self.names_cache = nil;
    self:mark(true);
    return true;
end

function store:remove(name)
    if (self.data.friends[name] == nil) then return false; end
    self.data.friends[name] = nil;
    self.names_cache = nil;
    self:mark(true);
    return true;
end

-- Sorted names. Cached because the window and relay ask for it every frame.
function store:names()
    if (self.names_cache == nil) then
        local out = {};
        for name in pairs(self.data.friends) do table.insert(out, name); end
        table.sort(out);
        self.names_cache = out;
    end
    return self.names_cache;
end

function store:entry(name) return self.data.friends[name]; end

-- Returns the cleaned note (nil when cleared), or false if they're not on your list.
function store:set_note(name, text)
    local e = self.data.friends[name];
    if (e == nil) then return false; end
    e.note = util.clean_note(text);
    self:mark(true);
    return e.note;
end

-- The group's saved spelling, matching any case, or nil.
function store:find_group(name)
    if (name == nil) then return nil; end
    local lower = name:lower();
    for _, g in ipairs(self.data.groups) do
        if (g:lower() == lower) then return g; end
    end
    return nil;
end

function store:add_group(name)
    table.insert(self.data.groups, name);
    self:mark(true);
    return name;
end

-- Returns the group and true if it's new, or the existing group and false.
function store:create_group(name)
    name = util.clean_group(name);
    if (name == nil) then return nil; end
    local existing = self:find_group(name);
    if (existing ~= nil) then return existing, false; end
    return self:add_group(name), true;
end

-- Deletes a group; its members go back to having no group. Returns the group and how many moved.
function store:delete_group(name)
    local g = self:find_group(util.clean_group(name));
    if (g == nil) then return nil; end
    for i, have in ipairs(self.data.groups) do
        if (have == g) then table.remove(self.data.groups, i); break; end
    end
    local moved = 0;
    for _, e in pairs(self.data.friends) do
        if (e.group == g) then e.group, moved = nil, moved + 1; end
    end
    self:mark(true);
    return g, moved;
end

-- Renames a group (renaming onto another group merges them). Returns the new name and the old one.
function store:rename_group(old, new)
    local g = self:find_group(util.clean_group(old));
    new = util.clean_group(new);
    if (g == nil or new == nil) then return nil; end
    local target = self:find_group(new);
    for i, have in ipairs(self.data.groups) do
        if (have == g) then
            if (target ~= nil and target ~= g) then table.remove(self.data.groups, i); else self.data.groups[i] = new; target = new; end
            break;
        end
    end
    for _, e in pairs(self.data.friends) do
        if (e.group == g) then e.group = target; end
    end
    self:mark(true);
    return target, g;
end

-- Puts a friend in a group (nil/empty clears it). A new group name creates the group.
-- Returns the group (nil when cleared), or false if they're not on your list.
function store:set_group(name, group)
    local e = self.data.friends[name];
    if (e == nil) then return false; end
    group = util.clean_group(group);
    if (group ~= nil) then group = self:find_group(group) or self:add_group(group); end
    e.group = group;
    self:mark(true);
    return group;
end

-- Your groups, sorted, with how many friends are in each.
function store:groups()
    local counts, out = {}, {};
    for _, g in ipairs(self.data.groups) do
        counts[g] = 0;
        table.insert(out, g);
    end
    for _, e in pairs(self.data.friends) do
        if (e.group ~= nil and counts[e.group] ~= nil) then counts[e.group] = counts[e.group] + 1; end
    end
    table.sort(out, function (a, b) return a:lower() < b:lower(); end);
    return out, counts;
end

function store:set_pinned(name, value)
    local e = self.data.friends[name];
    if (e == nil) then return false; end
    e.pinned = value and true or nil;
    self:mark(true);
    return true;
end

-- Blocking --------------------------------------------------------------------

function store:is_blocked(name) return name ~= nil and self.data.blocked[name] ~= nil; end

-- Blocks someone: they come off your list, and their link codes are ignored.
function store:block(name, now)
    local was_friend = self:remove(name);
    self.data.blocked[name] = now;
    self:mark(true);
    return was_friend;
end

function store:unblock(name)
    if (self.data.blocked[name] == nil) then return false; end
    self.data.blocked[name] = nil;
    self:mark(true);
    return true;
end

function store:blocked_names()
    local out = {};
    for name in pairs(self.data.blocked) do table.insert(out, name); end
    table.sort(out);
    return out;
end

-- Records that we saw a friend ourselves (chat, party, standing nearby).
function store:seen(name, info, now)
    local e = self.data.friends[name];
    if (e == nil) then return; end
    local s = e.seen or {};
    s.t = now;
    s.how = info.how;
    s.zone = info.zone; -- an old zone would be misleading next to a fresh timestamp
    if (info.job ~= nil and info.job > 0) then
        s.job, s.lvl, s.sjob, s.slvl = info.job, info.lvl, info.sjob, info.slvl;
    end
    e.seen = s;
    self:mark();
end

-- Relay settings --------------------------------------------------------------

-- Effective relay settings: your own values win, otherwise defaults.json.
function store:relay()
    local r, d = self.data.relay, self.shipped;
    local enabled = r.enabled;
    if (enabled == nil) then enabled = (d.relay_enabled == true); end
    return {
        enabled = enabled,
        url = util.clean_url((r.url ~= '' and r.url) or d.relay_url or '') or '',
        key = (r.key ~= '' and r.key) or d.relay_key or '',
        server = (r.server ~= '' and r.server) or d.server or '',
        share_zone = r.share_zone ~= false,
        share_job = r.share_job ~= false,
        share_times = r.share_times ~= false,
        hidden = r.hidden == true,
        notify = r.notify ~= false,
        notify_links = r.notify_links ~= false,
        notify_summary = r.notify_summary ~= false,
        sound = r.sound ~= false,
        notify_pinned_only = r.notify_pinned_only == true,
        sound_file = (type(r.sound_file) == 'string' and r.sound_file ~= '') and r.sound_file or 'Chime',
        admin_key = r.admin_key or '',
    };
end

-- A character's private token for one relay. `url` defaults to the relay in your settings.
-- A token is only ever sent back to the relay that issued it.
function store:token(server, name, url)
    url = url or self:relay().url;
    local servers = self.data.relay.tokens[url];
    local t = servers and servers[server];
    return t and t[name] or nil;
end

local function install_key(url, server, name) return url .. ' ' .. server .. ' ' .. name; end

function store:set_token(server, name, token, url)
    url = url or self:relay().url;
    if (url == '') then return; end
    local tokens = self.data.relay.tokens;
    tokens[url] = tokens[url] or {};
    tokens[url][server] = tokens[url][server] or {};
    tokens[url][server][name] = token;
    if (token == nil) then
        -- That sign-up is gone, and its links with it: nothing left to unlink.
        self.data.relay.unlinks[install_key(url, server, name)] = nil;
    end
    self:mark(true);
    self:save(); -- tokens can't be recovered, so write them right away
end

--[[
* After a block, each of your characters' sign-ups asks the relay to remove its link with
* that person. A sign-up can only do that while its character is logged in with live status
* on, so the request waits here until then.
--]]
function store:queue_unlink(friend)
    local list = self.data.relay.unlinks;
    for url, servers in pairs(self.data.relay.tokens) do
        for server, names in pairs(servers) do
            for me, token in pairs(names) do
                if (type(token) == 'string') then
                    local key = install_key(url, server, me);
                    list[key] = list[key] or {};
                    list[key][friend] = true;
                end
            end
        end
    end
    self:mark(true);
end

-- Unblocked before a sign-up got to it: that link stays.
function store:cancel_unlink(friend)
    local list = self.data.relay.unlinks;
    for key, names in pairs(list) do
        names[friend] = nil;
        if (next(names) == nil) then list[key] = nil; end
    end
    self:mark(true);
end

function store:pending_unlinks(url, server, me)
    local out = {};
    for name in pairs(self.data.relay.unlinks[install_key(url, server, me)] or {}) do table.insert(out, name); end
    table.sort(out);
    return out;
end

function store:unlink_done(url, server, me, friend)
    local key = install_key(url, server, me);
    local names = self.data.relay.unlinks[key];
    if (names == nil) then return; end
    names[friend] = nil;
    if (next(names) == nil) then self.data.relay.unlinks[key] = nil; end
    self:mark(true);
end

return store;
