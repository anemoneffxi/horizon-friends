--[[
* friends - shared helpers (no Ashita dependencies, so they can be unit tested).
--]]

local util = {};

local JOBS = {
    [0] = 'NON', 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG',
    'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN',
};

--[[
* Normalizes a character name the way FFXI displays it (Anemone, not aNEMONE).
* Returns nil when the text can't be a character name (3-15 letters).
--]]
function util.norm_name(s)
    if (type(s) ~= 'string') then return nil; end
    s = s:gsub('^%s+', ''):gsub('%s+$', '');
    if (#s < 3 or #s > 15 or s:find('[^%a]')) then return nil; end
    return s:sub(1, 1):upper() .. s:sub(2):lower();
end

--[[
* The first `max` characters of a UTF-8 string. Counts characters, not bytes, so a
* multi-byte character (Japanese, accented letters) is never cut in half.
--]]
function util.cut_chars(s, max)
    local n, stop = 0, 0;
    -- A character is one byte that isn't a continuation byte, plus its continuation bytes.
    for _, last in s:gmatch('()[^\128-\191][\128-\191]*()') do
        n = n + 1;
        if (n > max) then break; end
        stop = last - 1;
    end
    return s:sub(1, stop);
end

local function one_line(s)
    return (s:gsub('[%c]', ' '):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', ''));
end

--[[
* Tidies a friend note: one line, no control characters, at most 100 characters.
--]]
function util.clean_note(s)
    if (type(s) ~= 'string') then return nil; end
    s = util.cut_chars(one_line(s), 100);
    if (#s == 0) then return nil; end
    return s;
end

--[[
* Tidies a status message: one line, at most 40 characters.
--]]
function util.clean_status(s)
    if (type(s) ~= 'string') then return nil; end
    s = util.cut_chars(one_line(s), 40);
    if (#s == 0) then return nil; end
    return s;
end

--[[
* How long someone has been on: "<1m", "35m", "2h 15m", "14h".
--]]
function util.duration(secs)
    secs = math.max(0, math.floor(tonumber(secs) or 0));
    if (secs < 60) then return '<1m'; end
    local m = math.floor(secs / 60);
    if (m < 60) then return m .. 'm'; end
    local h, rest = math.floor(m / 60), m % 60;
    if (h < 10 and rest > 0) then return ('%dh %dm'):format(h, rest); end
    return h .. 'h';
end

--[[
* Tidies a group name: one line, at most 20 characters.
--]]
function util.clean_group(s)
    if (type(s) ~= 'string') then return nil; end
    s = util.cut_chars(one_line(s), 20);
    if (#s == 0) then return nil; end
    return s;
end

--[[
* True when a friend matches the search box (part of the name, note or group, any case).
--]]
function util.matches(name, note, query, group, zone, job)
    query = (query or ''):gsub('^%s+', ''):gsub('%s+$', ''):lower();
    if (query == '') then return true; end
    if (name:lower():find(query, 1, true)) then return true; end
    if (note ~= nil and note:lower():find(query, 1, true) ~= nil) then return true; end
    if (group and group:lower():find(query, 1, true)) then return true; end
    if (zone and zone:lower():find(query, 1, true)) then return true; end
    return job ~= nil and job:lower():find(query, 1, true) ~= nil;
end

-- The main job's short name (WHM), or nil.
function util.job_abbr(job)
    if (job == nil or job == 0) then return nil; end
    return JOBS[job];
end

--[[
* Formats a job like WHM75/BLM37. Missing parts are left out.
--]]
function util.job_string(job, lvl, sjob, slvl)
    if (job == nil or job == 0 or JOBS[job] == nil) then return ''; end
    local s = JOBS[job] .. ((lvl and lvl > 0) and tostring(lvl) or '');
    if (sjob ~= nil and sjob ~= 0 and JOBS[sjob] ~= nil) then
        s = s .. '/' .. JOBS[sjob] .. ((slvl and slvl > 0) and tostring(slvl) or '');
    end
    return s;
end

--[[
* "just now", "4m ago", "3h ago", "2d ago".
--]]
function util.ago(t, now)
    if (t == nil or t <= 0) then return 'never'; end
    local d = math.max(0, now - t);
    if (d < 60) then return 'just now'; end
    if (d < 3600) then return ('%dm ago'):format(math.floor(d / 60)); end
    if (d < 86400) then return ('%dh ago'):format(math.floor(d / 3600)); end
    return ('%dd ago'):format(math.floor(d / 86400));
end

--[[
* Pulls the game server host out of Ashita's boot command line,
* e.g. "--server play.example.com --user x" -> "play.example.com".
--]]
function util.parse_server(cmdline)
    if (type(cmdline) ~= 'string') then return nil; end
    local host = cmdline:match('%-%-server[%s=]+"?([%w%.%-:]+)');
    if (host == nil or #host == 0 or #host > 64) then return nil; end
    return host:lower();
end

--[[
* Validates a relay base URL and strips any trailing slash.
--]]
function util.clean_url(s)
    if (type(s) ~= 'string') then return nil; end
    s = s:gsub('^%s+', ''):gsub('%s+$', ''):gsub('/+$', '');
    if (not s:match('^https?://[%w%.%-]+[:%d]*$') and not s:match('^https?://[%w%.%-]+[:%d]*/[%w%._~%-/]*$')) then
        return nil;
    end
    return s;
end

--[[
* Splits a command into words, honoring "quoted words".
--]]
function util.args(s)
    local out = {};
    local i = 1;
    while (i <= #s) do
        local c = s:sub(i, i);
        if (c:match('%s')) then
            i = i + 1;
        elseif (c == '"') then
            local j = s:find('"', i + 1, true) or (#s + 1);
            table.insert(out, s:sub(i + 1, j - 1));
            i = j + 1;
        else
            local j = s:find('%s', i) or (#s + 1);
            table.insert(out, s:sub(i, j - 1));
            i = j;
        end
    end
    return out;
end

--[[
* Parses an incoming chat packet (0x0017). Returns kind, zone, sender, message or nil.
* Layout (LandSandBoat GP_SERV_COMMAND_CHAT_STD):
*   0x04 u8 Kind, 0x05 u8 Attr, 0x06 u16 Data (sender's zone on most kinds),
*   0x08 char[15] name, 0x17 char[] message.
--]]
local function cstring(s)
    local nul = s:find('\0', 1, true);
    return nul and s:sub(1, nul - 1) or s;
end

function util.parse_chat(data)
    if (type(data) ~= 'string' or #data < 0x17) then return nil; end
    local kind = data:byte(0x04 + 1);
    local zone = data:byte(0x06 + 1) + data:byte(0x07 + 1) * 256;
    local name = cstring(data:sub(0x08 + 1, 0x08 + 15));
    local message = cstring(data:sub(0x17 + 1));
    return kind, zone, name, message;
end

--[[
* Link codes. One player's addon gets a code from the relay and the player sends it
* by /tell; the other player's addon spots it in the tell and confirms it.
--]]
local CODE_CHARS = '^[0-9A-HJKMNP-TV-Z]+$'; -- Crockford base32, no I/L/O/U

function util.verify_message(code)
    return '[friends] verify ' .. code;
end

-- Returns the code in a tell like "[friends] verify 7K2M9Q", or nil.
function util.parse_verify(message)
    if (type(message) ~= 'string') then return nil; end
    local code = message:lower():match('%[friends%]%s*verify%s+(%w+)');
    if (code == nil) then return nil; end
    code = code:upper();
    if (#code ~= 6 or not code:match(CODE_CHARS)) then return nil; end
    return code;
end

--[[
* True when version a is older than version b ("1.2.3" style). Unparseable means older.
--]]
function util.version_lt(a, b)
    local function parse(v)
        local x, y, z = tostring(v or ''):match('^(%d+)%.(%d+)%.(%d+)$');
        if (x == nil) then return nil; end
        return { tonumber(x), tonumber(y), tonumber(z) };
    end
    local va, vb = parse(a), parse(b);
    if (vb == nil) then return false; end
    if (va == nil) then return true; end
    for i = 1, 3 do
        if (va[i] ~= vb[i]) then return va[i] < vb[i]; end
    end
    return false;
end

-- Chat kinds that mean "a real player sent this, so they're online right now".
util.CHAT_KINDS = {
    [0]  = { how = 'say',       local_zone = true },
    [1]  = { how = 'shout',     local_zone = true },
    [3]  = { how = 'tell' },
    [4]  = { how = 'party' },
    [5]  = { how = 'linkshell' },
    [8]  = { how = 'emote',     local_zone = true },
    [26] = { how = 'yell' },
    [27] = { how = 'linkshell' },
    [30] = { how = 'linkshell' },
    [33] = { how = 'unity' },
    [34] = { how = 'assist',    no_zone = true },
    [35] = { how = 'assist',    no_zone = true },
};

--[[
* Decides what to show for one friend, merging live relay status and what
* this client has seen on its own. `live` is the relay's entry for them:
*   { linked, sharing, online, last_seen, zone, job, lvl, sjob, slvl } or nil.
* Returns a table:
*   kind   = 'online' | 'nearby' | 'seen' | 'offline' | 'unknown'
*   t      = timestamp the info is from (if any)
*   recent = for 'seen': within the last 10 minutes (so probably still online)
*   since, msg = for live 'online': when they came on, and their status message (if they share them)
*   live   = true when it comes from the relay (always wins for friends who share it)
*   linked = true once your installs confirmed each other with a tell
*   unshared = linked, but they don't have you on their list (anymore)
*   zone, job, lvl, sjob, slvl, how
--]]
function util.status_for(live, seen, nearby_t, now, my_zone)
    local linked = live ~= nil and live.linked == true;
    local shared = linked and live.sharing == true;
    local function mark(st)
        st.linked = linked;
        st.unshared = linked and not shared;
        return st;
    end
    -- Friends who share live status with you: the relay's answer wins over anything
    -- seen here, online or offline (so "appear offline" and logging out show right away).
    if (shared) then
        if (live.online) then
            return mark({ kind = 'online', live = true, zone = live.zone, job = live.job, lvl = live.lvl, sjob = live.sjob, slvl = live.slvl,
                since = live.since, msg = live.msg });
        end
        return mark({ kind = 'offline', live = true, t = live.last_seen or 0, zone = live.zone, job = live.job, lvl = live.lvl, sjob = live.sjob, slvl = live.slvl });
    end
    -- Everyone else: what this client saw itself.
    if (nearby_t ~= nil and now - nearby_t <= 6) then
        return mark({ kind = 'nearby', zone = my_zone, t = nearby_t });
    end
    if (seen ~= nil and seen.t ~= nil) then
        return mark({ kind = 'seen', recent = (now - seen.t <= 600), t = seen.t, how = seen.how, zone = seen.zone, job = seen.job, lvl = seen.lvl, sjob = seen.sjob, slvl = seen.slvl });
    end
    return mark({ kind = 'unknown' });
end

-- Sort order: pinned friends first; then online, nearby, seen in the last 10 minutes,
-- then everyone else by how recently you (or the relay) last saw them, then the rest.
local RANK = { online = 0, nearby = 1, seen = 2, offline = 2, unknown = 5 };

local function smart_less(a, b)
    local ra = RANK[a.status.kind] or 9;
    local rb = RANK[b.status.kind] or 9;
    if (a.status.kind == 'seen' and a.status.recent) then ra = 1.5; end
    if (b.status.kind == 'seen' and b.status.recent) then rb = 1.5; end
    if (ra ~= rb) then return ra < rb; end
    if (ra >= 2 and ra ~= 1.5) then
        local ta, tb = a.status.t or 0, b.status.t or 0;
        if (ta ~= tb) then return ta > tb; end
    end
    return a.name < b.name;
end

-- What a row sorts by for a clicked column header (nil = empty, always listed last).
local function sort_value(row, key)
    if (key == 'name') then return row.name:lower(); end
    if (key == 'where') then return (row.where ~= nil and row.where ~= '') and row.where:lower() or nil; end
    if (key == 'job') then return row.job_name; end
    if (key == 'note') then return row.note and row.note:lower() or nil; end
    return nil;
end

--[[
* Sorts rows in place. spec = nil for the normal order, or { key = 'name' | 'status' |
* 'where' | 'job' | 'note', desc = true/false } after clicking a column header.
* Pinned friends always come first; empty values always go last.
--]]
function util.sort_rows(rows, spec)
    local key, desc = spec and spec.key or nil, spec and spec.desc == true;
    table.sort(rows, function (a, b)
        local pa, pb = a.pinned == true, b.pinned == true;
        if (pa ~= pb) then return pa; end
        if (key == nil or key == 'status') then
            if (desc) then return smart_less(b, a); end
            return smart_less(a, b);
        end
        local va, vb = sort_value(a, key), sort_value(b, key);
        if ((va == nil) ~= (vb == nil)) then return va ~= nil; end
        if (va ~= nil and va ~= vb) then
            if (desc) then return va > vb; end
            return va < vb;
        end
        if (key == 'job' and (a.job_lvl or 0) ~= (b.job_lvl or 0)) then return (a.job_lvl or 0) > (b.job_lvl or 0); end
        local la, lb = a.name:lower(), b.name:lower();
        if (la ~= lb) then return la < lb; end
        return a.name < b.name;
    end);
    return rows;
end

return util;
