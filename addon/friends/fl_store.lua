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
            tokens = {},    -- server -> { character -> token }
            admin_key = '',
        },
        -- theme: 'xi' (game style) or 'plain'; color: a preset name from fl_theme, or 'custom' (custom_color)
        ui = { visible = true, theme = 'xi', color = 'navy', custom_color = { 0.30, 0.45, 0.80 }, opacity = 0.92, locked = false, overlay = false, overlay_min = false,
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
        os.rename(path, path .. '.bad');
    end
    self.data = fill(data or {}, fresh());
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
    self.data.dismissed = nil; -- 1.x friend requests; links now start with a tell
    self.data.version = 2;
    return self;
end

function store:save()
    local ok, text = pcall(json.encode, self.data);
    if (not ok) then return false, text; end
    local tmp = self.path .. '.tmp';
    local f = io.open(tmp, 'wb');
    if (f == nil) then return false, 'cannot write ' .. tmp; end
    f:write(text);
    f:close();
    os.remove(self.path);
    if (not os.rename(tmp, self.path)) then
        local g = io.open(self.path, 'wb');
        if (g ~= nil) then g:write(text); g:close(); end
        os.remove(tmp);
    end
    self.dirty = false;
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

function store:token(server, name)
    local t = self.data.relay.tokens[server];
    return t and t[name] or nil;
end

function store:set_token(server, name, token)
    local tokens = self.data.relay.tokens;
    tokens[server] = tokens[server] or {};
    tokens[server][name] = token;
    self:mark(true);
    self:save(); -- tokens can't be recovered, so write them right away
end

return store;
