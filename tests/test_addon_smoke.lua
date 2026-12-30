-- Smoke test for the whole addon (friends.lua) inside a fake Ashita:
-- stubs for AshitaCore, events, chat and a strict ImGui recorder that fails on
-- unbalanced Begin/End, Push/Pop pairs or wrong argument types.
-- Run: luajit tests/test_addon_smoke.lua <relay_port>
local here = arg[0]:gsub('[^/]+$', '');
local ADDON_DIR = here .. '../addon/friends';
package.path = ADDON_DIR .. '/?.lua;' .. here .. 'shim/?.lua;' .. package.path;
local socket = require('socket');
local PORT = tonumber(arg[1]);

local passed, failed = 0, 0;
local function check(name, cond, detail)
    if (cond) then passed = passed + 1; print('ok   ' .. name);
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (' :: ' .. tostring(detail)) or '')); end
end

-- Ashita's 'common' extras the addon relies on.
T = function (t) return t; end
string.fmt = string.format;
package.preload['common'] = function () return true; end
bit = require('bit');

-- chat lib: chainable text pieces; print() collects what the player would see.
local chatlog = {};
local Piece = {};
Piece.__index = Piece;
local function piece(s) return setmetatable({ s = s }, Piece); end
function Piece:append(o) return piece(self.s .. (type(o) == 'table' and o.s or tostring(o))); end
package.preload['chat'] = function ()
    return {
        header = function (s) return piece('[' .. s .. '] '); end,
        message = piece, success = piece, error = piece, warning = piece,
        color1 = function (_, s) return piece(s); end,
    };
end
print = (function (orig)
    return function (x) table.insert(chatlog, type(x) == 'table' and x.s or tostring(x)); end;
end)(print);
local real_print = io.write;
local function log(s) real_print(s .. '\n'); end
check = function (name, cond, detail)
    if (cond) then passed = passed + 1; log('ok   ' .. name);
    else failed = failed + 1; log('FAIL ' .. name .. (detail ~= nil and (' :: ' .. tostring(detail)) or '')); end
end
local function said(pattern, from)
    for i = from or 1, #chatlog do if (chatlog[i]:find(pattern)) then return true; end end
    return false;
end

-- Strict ImGui recorder.
local ui = { stack = {}, texts = {}, tab = 'Friends', clicks = {}, inputs = {}, checks = {}, sliders = {}, ids = {}, windows = {}, colors = {}, folded = {}, open_popups = {} };
local function push(k) table.insert(ui.stack, k); end
local function pop(k)
    local top = table.remove(ui.stack);
    if (top ~= k) then error(('imgui: closing %s but %s is open'):format(k, tostring(top)), 2); end
end
local function rec(t)
    assert(type(t) == 'string', 'imgui text must be a string, got ' .. type(t));
    table.insert(ui.texts, t);
end
local function color(c) assert(type(c) == 'table' and #c == 4, 'bad color'); end
local drawlist = {
    AddRectFilledMultiColor = function (self, a, b, c1, c2, c3, c4) assert(type(a) == 'table' and type(b) == 'table' and type(c1) == 'number' and type(c4) == 'number'); end,
    AddRect = function (self, a, b, col, rounding, flags, thickness) assert(type(a) == 'table' and type(b) == 'table' and type(col) == 'number'); end,
    AddText = function (self, pos, col, text) assert(type(pos) == 'table' and type(col) == 'number' and type(text) == 'string'); ui.shadows = (ui.shadows or 0) + 1; end,
};
local imgui = {
    Begin = function (name, open, flags)
        assert(type(name) == 'string' and type(open) == 'table' and type(open[1]) == 'boolean');
        assert(flags == nil or type(flags) == 'number');
        if (name:find('fl_main', 1, true)) then ui.flags = flags or 0; end
        ui.windows[name] = true;
        push('Begin');
        return true;
    end,
    SetNextWindowPos = function (pos, cond) assert(type(pos) == 'table' and #pos == 2); end,
    CloseCurrentPopup = function () ui.closed_popup = true; ui.open_popups = {}; end,
    OpenPopup = function (id) assert(type(id) == 'string'); ui.open_popups[id] = true; end,
    BeginPopup = function (id) if (ui.open_popups[id]) then push('Popup'); return true; end return false; end,
    PushStyleVar = function (idx, v) assert(type(idx) == 'number' and (type(v) == 'number' or (type(v) == 'table' and #v == 2))); push('Var'); end,
    PopStyleVar = function (n) for _ = 1, (n or 1) do pop('Var'); end end,
    GetWindowPos = function () return 100, 100; end,
    GetWindowSize = function () return ui.width or 820, 390; end,
    GetCursorScreenPos = function () return 110, 120; end,
    GetWindowDrawList = function () return drawlist; end,
    ColorConvertFloat4ToU32 = function (c) color(c); ui.last_color = c; return 0xFF000000; end,
    GetTime = function () return ui.time or socket.gettime(); end,
    SetScrollY = function (y) assert(type(y) == 'number'); rec('scrolly:' .. y); end,
    -- Overlay size: text is scaled by pushing the current font at a bigger or smaller size.
    GetStyle = function () return { FontSizeBase = 13 }; end,
    GetFont = function () return { font = true }; end,
    GetFontSize = function () return 13; end,
    PushFont = function (font, size) assert(type(font) == 'table' and type(size) == 'number'); rec(('font:%.1f'):format(size)); push('Font'); end,
    PopFont = function () pop('Font'); end,
    CalcTextSize = function (s) assert(type(s) == 'string'); return #s * 7, 13; end,
    GetCursorPosX = function () return 8; end,
    -- ui.popup = '##fl_ov_menu' opens the overlay's right-click menu.
    BeginPopupContextWindow = function (id) if (ui.popup ~= nil and ui.popup == id) then push('Popup'); return true; end return false; end,
    SliderInt = function (label, t, lo, hi, fmt)
        assert(type(t) == 'table' and type(t[1]) == 'number' and lo < hi and type(fmt) == 'string');
        rec('slider:' .. label);
        if (ui.sliders[label] ~= nil) then t[1] = ui.sliders[label]; return true; end
        return false;
    end,
    -- The highlighted box for questions: records the row background's alpha.
    TableSetBgColor = function (target, c, col) assert(type(target) == 'number' and type(c) == 'number'); rec(('rowbg:%.2f'):format(ui.last_color[4])); end,
    TableSetColumnIndex = function (i) assert(type(i) == 'number'); return true; end,
    SetCursorPosX = function (x) assert(type(x) == 'number'); end,
    SliderFloat = function (label, t, lo, hi, fmt)
        assert(type(t) == 'table' and type(t[1]) == 'number' and lo < hi and type(fmt) == 'string');
        rec('slider:' .. label);
        if (ui.sliders[label] ~= nil) then t[1] = ui.sliders[label]; return true; end
        return false;
    end,
    End = function () pop('Begin'); end,
    BeginTabBar = function () push('TabBar'); return true; end,
    EndTabBar = function () pop('TabBar'); end,
    BeginTabItem = function (label) if (label == ui.tab) then push('TabItem'); return true; end return false; end,
    EndTabItem = function () pop('TabItem'); end,
    BeginTable = function (id, cols, flags)
        assert(type(id) == 'string' and type(cols) == 'number' and type(flags) == 'number');
        if (id == '##fl_table') then assert(cols == 6); ui.table_flags = flags;
        elseif (id == '##fl_compact') then assert(cols == 3); rec('compact table');
        else assert(cols == 1); rec('table:' .. id); end
        push('Table');
        return true;
    end,
    TableSetupColumn = function (label, flags, w, id)
        assert(type(label) == 'string' and type(flags) == 'number' and type(w) == 'number');
        ui.columns = ui.columns or {};
        ui.columns[label] = flags;
    end,
    SmallButton = function (label) rec('[' .. label .. ']'); return ui.clicks[label] == true; end,
    EndTable = function () pop('Table'); end,
    -- ui.popup = true opens every row's menu; ui.popup = 'Name' opens just that row's.
    -- ui.popup = '##grpctx_Name' opens one group header's menu.
    BeginPopupContextItem = function (id)
        if (ui.popup == true or (ui.popup ~= nil and (ui.popup == ui.ids[#ui.ids] or ui.popup == id))) then push('Popup'); return true; end
        return false;
    end,
    EndPopup = function () pop('Popup'); end,
    PushID = function (id) assert(type(id) == 'string' or type(id) == 'number'); push('ID'); table.insert(ui.ids, id); end,
    PopID = function () pop('ID'); table.remove(ui.ids); end,
    PushStyleColor = function (idx, c)
        assert(type(idx) == 'number');
        color(c);
        if (idx == ImGuiCol_WindowBg) then ui.window_bg = c; end
        push('Color');
    end,
    BeginCombo = function (label, preview, flags)
        assert(type(label) == 'string' and type(preview) == 'string');
        rec('combo:' .. label .. '=' .. preview);
        if (ui.combo == label) then push('Combo'); return true; end
        return false;
    end,
    EndCombo = function () pop('Combo'); end,
    CollapsingHeader = function (label, flags)
        assert(type(label) == 'string' and type(flags) == 'number');
        rec('hdr:' .. label);
        return not ui.folded[label];
    end,
    Indent = function (w) assert(type(w) == 'number'); end,
    Unindent = function (w) assert(type(w) == 'number'); end,
    Spacing = function () end,
    TableGetSortSpecs = function () return ui.sort_specs; end,
    BeginMenu = function (label) rec('submenu:' .. label); if (ui.menu == label) then push('Menu'); return true; end return false; end,
    EndMenu = function () pop('Menu'); end,
    ColorEdit3 = function (label, col, flags)
        assert(type(col) == 'table' and type(col[1]) == 'number' and type(col[2]) == 'number' and type(col[3]) == 'number');
        rec('color:' .. label);
        local c = ui.colors[label];
        if (c ~= nil) then col[1], col[2], col[3] = c[1], c[2], c[3]; ui.colors[label] = nil; return true; end
        return false;
    end,
    PopStyleColor = function (n) for _ = 1, (n or 1) do pop('Color'); end end,
    PushItemWidth = function (w) assert(type(w) == 'number'); push('Width'); end,
    PopItemWidth = function () pop('Width'); end,
    PushTextWrapPos = function () push('Wrap'); end,
    PopTextWrapPos = function () pop('Wrap'); end,
    Text = rec, TextDisabled = rec,
    TextColored = function (c, t) color(c); rec(t); end,
    Button = function (label) rec('[' .. label .. ']'); return ui.clicks[label] == true; end,
    InputText = function (label, buf, size, flags)
        assert(type(buf) == 'table' and type(buf[1]) == 'string' and type(size) == 'number');
        rec('input:' .. label);
        if (ui.inputs[label] ~= nil) then buf[1] = ui.inputs[label]; return true; end
        return false;
    end,
    IsItemActive = function () return ui.active == true; end,
    SetKeyboardFocusHere = function () ui.focused = true; end,
    InputTextWithHint = function (label, hint, buf, size, flags)
        assert(type(hint) == 'string' and type(buf) == 'table' and type(buf[1]) == 'string' and type(size) == 'number');
        rec('input:' .. label);
        if (ui.inputs[label] ~= nil) then buf[1] = ui.inputs[label]; return true; end
        return false;
    end,
    Checkbox = function (label, t)
        assert(type(t) == 'table' and type(t[1]) == 'boolean', 'checkbox ' .. label);
        rec('cb:' .. label);
        if (ui.checks[label] ~= nil) then t[1] = ui.checks[label]; ui.checks[label] = nil; return true; end
        return false;
    end,
    -- ui.select = { label, id } clicks that selectable in the row with that ID.
    Selectable = function (label, sel, flags, size)
        assert(type(label) == 'string' and type(sel) == 'boolean' and type(flags) == 'number' and type(size) == 'table');
        rec('row:' .. label);
        return ui.select ~= nil and ui.select.label == label and ui.select.id == ui.ids[#ui.ids];
    end,
    MenuItem = function (label, shortcut, selected) rec('menu:' .. label .. (selected and ' (checked)' or '')); return ui.clicks['menu:' .. label] == true; end,
    Separator = function () end, SameLine = function () end, TableHeadersRow = function () end,
    TableNextRow = function () end, TableNextColumn = function () end,
    IsItemHovered = function () return ui.hover == true; end,
    SetTooltip = function (t) rec('tip:' .. t); end,
    SetNextWindowSize = function (sz, cond) assert(type(sz) == 'table'); end,
    SetNextWindowSizeConstraints = function (a, b) assert(type(a) == 'table' and type(b) == 'table'); end,
};
package.preload['imgui'] = function () return imgui; end
ImGuiWindowFlags_NoNav, ImGuiWindowFlags_NoTitleBar, ImGuiWindowFlags_NoMove = 1, 2, 4;
local next_const = 1000;
setmetatable(_G, { __index = function (t, k)
    if (type(k) == 'string' and k:match('^ImGui')) then
        next_const = next_const + 1;
        rawset(t, k, next_const);
        return next_const;
    end
end });
FLT_MAX = 3.4e38;

-- Fake game state.
local game = {
    login = 0, members = {}, entities = {}, distance = {}, zoning = 0,
    job = { 3, 75, 5, 37 },
    zones = { [245] = 'Lower Jeuno', [230] = "Southern San d'Oria", [100] = 'West Ronfaure' },
    queued = {}, input = nil, chat_open = false, sounds = {}, status = 0,
};
local function member(i) return game.members[i] or {}; end
local party = {
    GetMemberIsActive = function (_, i) return member(i).active or 0; end,
    GetMemberName = function (_, i) return member(i).name or ''; end,
    GetMemberZone = function (_, i) return member(i).zone or 0; end,
    GetMemberServerId = function (_, i) return member(i).id or 0; end,
    GetMemberTargetIndex = function (_, i) return 0x100 + i; end,
    GetMemberMainJob = function (_, i) return member(i).job or 0; end,
    GetMemberMainJobLevel = function (_, i) return member(i).lvl or 0; end,
    GetMemberSubJob = function (_, i) return member(i).sjob or 0; end,
    GetMemberSubJobLevel = function (_, i) return member(i).slvl or 0; end,
};
local player = {
    GetLoginStatus = function () return game.login; end,
    GetIsZoning = function () return game.zoning; end,
    GetMainJob = function () return game.job[1]; end,
    GetMainJobLevel = function () return game.job[2]; end,
    GetSubJob = function () return game.job[3]; end,
    GetSubJobLevel = function () return game.job[4]; end,
};
local entity = {
    GetStatus = function (_, i) return (i == 0x100) and game.status or 0; end,
    GetStatusServer = function (_, i) return (i == 0x100) and game.status or 0; end,
    GetActorPointer = function (_, i) return game.entities[i] and 0x1000 or 0; end,
    GetName = function (_, i) return game.entities[i] or ''; end,
    GetDistance = function (_, i) return game.distance[i] or 25; end, -- squared, like the game (25 = 5 yalms)
};
local INSTALL = os.tmpname();
os.remove(INSTALL);
os.execute('mkdir -p ' .. INSTALL);
AshitaCore = {
    GetInstallPath = function () return INSTALL; end,
    GetMemoryManager = function () return { GetParty = function () return party; end, GetPlayer = function () return player; end, GetEntity = function () return entity; end }; end,
    GetResourceManager = function () return { GetString = function (_, tbl, id) return tbl == 'zones.names' and game.zones[id] or nil; end }; end,
    GetChatManager = function () return {
        QueueCommand = function (_, mode, cmd) table.insert(game.queued, cmd); end,
        -- Like the real game: the chat line only takes text while it's open.
        SetInputText = function (_, t) if (game.chat_open) then game.input = t; end end,
        GetInputTextRaw = function () return game.chat_open and (game.input or '') or ''; end,
        IsInputOpen = function () return game.chat_open and 0x11 or 0x00; end,
    }; end,
    GetConfigurationManager = function () return {
        GetString = function (_, alias, section, key)
            if (alias == 'boot' and section == 'ashita.boot' and key == 'command') then return '--server Play.HorizonXI.test --user x'; end
        end,
    }; end,
};

local handlers = {};
ashita = {
    events = { register = function (name, alias, fn) handlers[name] = handlers[name] or {}; handlers[name][alias] = fn; end },
    fs = {
        create_directory = function () return true; end,
        -- Lists a folder like Ashita does (the addon passes Windows-style paths).
        get_directory = function (path)
            local real = path:gsub('\\', '/');
            local out, pipe = {}, io.popen('ls -1 "' .. real .. '" 2>/dev/null');
            for line in pipe:lines() do table.insert(out, line); end
            pipe:close();
            return out;
        end,
    },
    misc = { play_sound = function (path) table.insert(game.sounds, path); end },
};
addon = { path = ADDON_DIR };
-- The addon builds Windows paths (addon.path .. '\\online.wav'); let files in its own folder resolve here.
local real_open = io.open;
io.open = function (path, mode)
    -- game.fail_saves: the save file can't be written (disk full, no permission...).
    if (game.fail_saves and type(path) == 'string' and path:find('%.tmp$') and tostring(mode):find('w')) then
        return nil, 'Permission denied';
    end
    if (type(path) == 'string' and path:sub(1, #ADDON_DIR + 1) == ADDON_DIR .. '\\') then
        path = ADDON_DIR .. '/' .. path:sub(#ADDON_DIR + 2):gsub('\\', '/');
    end
    return real_open(path, mode);
end
local function fire(name, e) for _, fn in pairs(handlers[name] or {}) do fn(e); end end
local function command(text) local e = { command = text, blocked = false }; fire('command', e); return e.blocked; end
local function frames(n, sleep)
    for _ = 1, n do
        ui.texts, ui.windows = {}, {};
        fire('d3d_present');
        assert(#ui.stack == 0, 'imgui stack left open: ' .. table.concat(ui.stack, ','));
        if (sleep) then socket.sleep(sleep); end
    end
end
local function shows(pattern)
    for _, t in ipairs(ui.texts) do if (t:find(pattern)) then return true; end end
    return false;
end
local function fl_data_all()
    socket.sleep(2.1);
    fire('d3d_present');
    local f = io.open(INSTALL .. '\\config\\addons\\friends\\friends.json', 'rb');
    if (f == nil) then return {}; end
    local data = require('json').decode(f:read('*a'));
    f:close();
    return data;
end
local function fl_data_ui()
    -- The addon saves user changes within ~2s; read what's on disk.
    socket.sleep(2.1);
    fire('d3d_present');
    local f = io.open(INSTALL .. '\\config\\addons\\friends\\friends.json', 'rb');
    if (f == nil) then return {}; end
    local data = require('json').decode(f:read('*a'));
    f:close();
    return data.ui or {};
end
local function chat_packet(kind, zone, name)
    local data = string.char(0x17, 0x00, 0x00, 0x00, kind, 0, zone % 256, math.floor(zone / 256)) .. name .. string.rep('\0', 15 - #name) .. 'hello\0';
    fire('packet_in', { id = 0x0017, data = data, size = #data });
end

-- 1. Load while on the title screen.
dofile(ADDON_DIR .. '/friends.lua');
check('addon metadata', addon.name == 'friends' and addon.version ~= nil);
fire('load');
local ok, err = pcall(frames, 3);
check('renders with no character logged in', ok, err);
check('empty list hint', shows('No friends yet'));
check('relay off by default', shows('Live status is off'));

-- 2. Commands.
check('/fl is handled', command('/fl add Selene bob "Carl"'));
check('add feedback', said('Added Selene') and said('Added Bob') and said('Added Carl'), table.concat(chatlog, ' | '));
command('/fl add x1');
check('rejects bad names', said('3 to 15 letters'));
command('/fl add selene');
check('duplicate add', said('already on your list'));
check('unrelated commands pass through', command('/sea all') == false);

-- 3. Log in and play.
game.login = 1;
frames(1);
game.login = 2;
do
    local track = require('fl_tracker');
    check('incomplete party slot is not a confirmed logout', track.me().uncertain == true);
    game.login, game.zoning = 1, 1;
    local first = track.me();
    check('login status during zoning is inconclusive', first.uncertain and first.zoning and not first.logged_in);
    game.login = 2;
    local missing = track.me();
    check('missing self slot keeps the loading flag', missing.zoning and not missing.logged_in);
    game.members[0] = { active = 1, name = '' };
    local unnamed = track.me();
    check('missing character name keeps the loading flag', unnamed.zoning and not unnamed.logged_in);
    local read = party.GetMemberIsActive;
    party.GetMemberIsActive = function () error('missing party table'); end
    local failed_read = track.me();
    party.GetMemberIsActive = read;
    check('party read exception during a load preserves zoning', failed_read.zoning and failed_read.uncertain and not failed_read.logged_in);
    game.members[0], game.login = nil, 1;
    game.zoning = 0;
    local before = track.me({ logged_in = true });
    local after = track.me(missing);
    check('one login gap on either side of zoning is inconclusive', before.uncertain and after.uncertain);
    check('a second logged-out sample confirms logout', not track.me(after).uncertain);
    check('a clear logout is definitive', not track.me().logged_in and not track.me().uncertain);
    game.login = 2;
end
game.members[0] = { active = 1, name = 'Anemone', zone = 245, id = 1234 };
frames(2, 0.3);
command('/fl add anemone');
check("can't add yourself", said("That's you"));

chat_packet(5, 230, 'Selene'); -- linkshell message, sender's zone in the packet
chat_packet(6, 0, 'Carl');     -- system message kind: ignored
chat_packet(0, 0, 'Dave');     -- not a friend: ignored
game.entities[0x450] = 'Bob';  -- Bob standing nearby
game.entities[0x451], game.distance[0x451] = 'Carl', 60 * 60; -- Carl drawn, but 60 yalms away
game.members[1] = { active = 1, name = 'Carl', zone = 100, job = 1, lvl = 50, sjob = 2, slvl = 25 };
game.members[1] = nil;
frames(1);
socket.sleep(2.1);
frames(2);
check('players over 50 yalms away are not "nearby"', shows('No sightings yet'), table.concat(ui.texts, ' | '));
game.entities[0x451], game.distance[0x451] = nil, nil;
check('friends render as rows', shows('row:Selene') and shows('row:Bob') and shows('row:Carl'));
local function has(flags, f) return bit.band(flags or 0, f) == f; end
check('columns can be resized and hidden', has(ui.table_flags, ImGuiTableFlags_Resizable) and has(ui.table_flags, ImGuiTableFlags_Hideable));
check('name and button columns stay put', has(ui.columns.Name, ImGuiTableColumnFlags_NoHide)
    and has(ui.columns['##actions'], ImGuiTableColumnFlags_NoHide) and has(ui.columns['##actions'], ImGuiTableColumnFlags_NoResize)
    and not has(ui.columns.Note, ImGuiTableColumnFlags_NoHide));
check('chat sighting shown', shows('Seen just now %(linkshell%)'));
check('chat zone resolved', shows("Southern San d'Oria"));
check('nearby shown', shows('^Nearby$') and shows('Lower Jeuno'));
check('no sighting for Carl', shows('No sightings yet'));

-- Filters combine with search without changing the saved list.
do
    local function click(label)
        ui.clicks[label] = true;
        frames(1);
        ui.clicks[label] = nil;
    end
    click('Online 1###fl_view_Online');
    check('online includes nearby, not recent', shows('row:Bob') and not shows('row:Selene') and not shows('row:Carl'));
    click('Recent 1###fl_view_Recent');
    check('recent excludes confirmed online', shows('row:Selene') and not shows('row:Bob'));
    ui.inputs['##fl_search'] = 'bob';
    frames(1);
    ui.inputs['##fl_search'] = nil;
    check('search respects the active filter', shows('No friends match') and not shows('row:Bob'));
    click('x##fl_clear_search');
    check('clear search keeps filter', shows('row:Selene') and not shows('row:Bob'));
    click('Pinned 0###fl_view_Pinned');
    check('empty view has reset', shows('No friends in Pinned') and shows('Show all friends'));
    click('Show all friends');
    ui.width = 400;
    frames(1);
    check('compact list keeps details and actions', shows('compact table') and shows('row:Bob') and shows('row:Carl')
        and shows("Southern San d'Oria") and shows('%[Tell%]') and shows('%[Sea%]'));
    ui.width = nil;
    frames(1);
    check('wide list returns after resize', not shows('compact table') and shows('row:Bob'));
end

-- Party member with job info.
game.members[1] = { active = 1, name = 'Carl', zone = 100, job = 1, lvl = 50, sjob = 2, slvl = 25 };
socket.sleep(2.1);
frames(2);
check('party sighting with job', shows('WAR50/MNK25') and shows('West Ronfaure'));

ui.inputs['##fl_search'] = 'ronfaure';
frames(1);
check('search by zone', shows('row:Carl') and not shows('row:Bob'));
ui.inputs['##fl_search'] = 'mnk';
frames(1);
check('search by job', shows('row:Carl') and not shows('row:Selene'));
ui.inputs['##fl_search'] = '';
frames(1);
ui.inputs['##fl_search'] = nil;
ui.tab = 'Settings';
ui.checks['Always use compact list'] = true;
frames(1);
ui.tab = 'Friends';
frames(1);
check('compact override keeps job at full width', shows('compact table') and shows('WAR50/MNK25'));
ui.tab = 'Settings';
ui.checks['Always use compact list'] = false;
frames(1);
ui.tab = 'Friends';
frames(1);
check('automatic layout restored', not shows('compact table'));

-- Buttons and menu actions.
ui.clicks['Sea'] = true;
frames(1);
ui.clicks['Sea'] = nil;
check('search button queues /sea', game.queued[1] ~= nil and game.queued[1]:find('^/sea all ') ~= nil, game.queued[1]);
command('/fl sea selene');
check('/fl sea', game.queued[#game.queued] == '/sea all Selene', game.queued[#game.queued]);
command('/fl tell selene');
check('tell with the chat line closed says to press Space', said('Press Space to open your chat line and write to Selene') and game.input == nil, game.input);
game.chat_open = true;
frames(4);
check('tell goes in once the chat line opens', game.input == '/tell Selene ', game.input);
game.input = nil;
command('/fl tell bob');
check('tell goes in right away when the chat line is open', game.input == '/tell Bob ', game.input);
command('/fl tell selene');
check('a bare /tell from an earlier click is replaced', game.input == '/tell Selene ', game.input);
game.input = 'on my way to Jeuno';
command('/fl tell bob');
check('something you were typing is never replaced', game.input == 'on my way to Jeuno' and said('left it alone%. Type: /tell Bob'), game.input);
game.chat_open, game.input = false, nil;
ui.popup = true;
ui.hover = true;
ok, err = pcall(frames, 1);
check('context menu + tooltips render balanced', ok and shows('menu:Remove Selene') and shows('tip:'), err);
ui.popup, ui.hover = nil, nil;

-- Enter with an empty add box (e.g. sending game chat) must do nothing.
local before = #chatlog;
ui.inputs['##fl_add'] = '';
frames(1);
ui.inputs['##fl_add'] = '   ';
frames(1);
ui.inputs['##fl_add'] = nil;
check('empty add box is ignored', #chatlog == before, table.concat(chatlog, ' | ', before + 1));

-- Add through the window's input box.
ui.inputs['##fl_add'] = 'zed';
frames(1);
ui.inputs['##fl_add'] = nil;
check('add from window', said('Added Zed'));
command('/fl remove zed');
check('remove', said('Removed Zed'));

-- Settings tab.
ui.tab = 'Settings';
ok, err = pcall(frames, 2);
check('settings tab renders balanced', ok and shows('cb:Turn on live status') and shows('Server in use: play.horizonxi.test'), err);
ui.tab = 'Friends';

-- Game-style window (default): own title row, themed, balanced pushes/pops.
frames(1);
check('game style is the default', bit.band(ui.flags, ImGuiWindowFlags_NoTitleBar) ~= 0 and shows('^Friends$') and shows('%[ x ##fl_close%]'));
check('game style draws shadowed text', (ui.shadows or 0) > 0);
ui.clicks[' x ##fl_close'] = true;
frames(1);
ui.clicks[' x ##fl_close'] = nil;
frames(1); -- the click's own frame finishes drawing; the next one is empty
check('close button hides the window', not shows('row:Selene') and #ui.texts == 0);
command('/fl');
frames(1);
check('/fl brings it back', shows('row:Selene'));

-- Settings: opacity slider, lock, switch to plain and back.
ui.tab = 'Settings';
ui.sliders['Opacity'] = 0.5;
frames(1);
ui.sliders['Opacity'] = nil;
ui.checks['Lock window position'] = true;
frames(1);
frames(1);
check('opacity saved', fl_data_ui().opacity == 0.5);
check('lock sets NoMove', bit.band(ui.flags, ImGuiWindowFlags_NoMove) ~= 0);
ui.checks['Game-style look'] = false;
frames(1);
frames(1);
check('plain look has the normal title bar', bit.band(ui.flags, ImGuiWindowFlags_NoTitleBar) == 0 and fl_data_ui().theme == 'plain');
ui.checks['Game-style look'] = true;
frames(1);
check('switch back to game style', fl_data_ui().theme == 'xi');

-- Window colors: a dropdown of presets, plus a custom tint.
frames(1);
check('color dropdown shows the current color', shows('^combo:Color=Navy %(default%)$'));
local navy_bg = ui.window_bg;
ui.combo, ui.select = 'Color', { label = 'Crimson' };
frames(1);
ui.combo, ui.select = nil, nil;
frames(1);
check('picking a preset changes the window', fl_data_ui().color == 'crimson' and ui.window_bg[1] > ui.window_bg[3] and ui.window_bg[1] ~= navy_bg[1],
    table.concat(ui.window_bg or {}, ','));
ui.combo, ui.select = 'Color', { label = 'Custom' };
frames(1);
ui.combo, ui.select = nil, nil;
frames(1);
check('custom shows a color picker', shows('^color:Tint$'));
ui.colors['Tint'] = { 0.2, 0.9, 0.3 };
frames(2);
local tinted = fl_data_ui();
check('custom tint is saved and used', tinted.color == 'custom' and math.abs(((tinted.custom_color or {})[2] or 0) - 0.9) < 1e-6
    and ui.window_bg[2] > ui.window_bg[1] and ui.window_bg[2] > ui.window_bg[3], table.concat(ui.window_bg or {}, ','));
command('/fl color forest');
check('/fl color', said('Window color: Forest'));
command('/fl color plaid');
check('/fl color with a bad name', said('Usage: /fl color navy|'));
command('/fl color navy');

-- Online sounds: a dropdown of the .wav files in the addon's sounds folder, with a preview button.
frames(1);
check('sound dropdown shows the current sound', shows('^combo:##fl_sound=Chime$') and shows('^%[Play##fl_sound_test%]$'));
local played = #game.sounds;
ui.combo, ui.select = '##fl_sound', { label = 'Bell' };
frames(1);
ui.combo, ui.select = nil, nil;
check('picking a sound previews it', said('Online sound: Bell') and #game.sounds == played + 1 and game.sounds[#game.sounds]:find('\\sounds\\Bell%.wav$') ~= nil,
    game.sounds[#game.sounds]);
check('the choice is saved', (fl_data_all().relay or {}).sound_file == 'Bell');
ui.clicks['Play##fl_sound_test'] = true;
frames(1);
ui.clicks['Play##fl_sound_test'] = nil;
check('play button previews the current sound', game.sounds[#game.sounds]:find('Bell%.wav$') ~= nil and #game.sounds == played + 2);
command('/fl sound');
check('/fl sound lists them', said('Sounds: Bell, Chime, Harp, Message, Notification, Ping, Pop %(now: Bell%)'), table.concat(chatlog, ' | '));
command('/fl sound ping');
check('/fl sound <name>', said('Online sound: Ping') and game.sounds[#game.sounds]:find('Ping%.wav$') ~= nil);
command('/fl sound kazoo');
check('/fl sound with an unknown name', said('No sound called kazoo%. Sounds: Bell, Chime'));
command('/fl sound off');
check('/fl sound off', said('Online sound: off'));
command('/fl sound on');
-- Without folder listing (older Ashita), the sounds that ship with the addon are still found.
local listing = ashita.fs.get_directory;
ashita.fs.get_directory = nil;
command('/fl sound');
check('shipped sounds found without folder listing', said('Sounds: Bell, Chime, Harp, Message, Notification, Ping, Pop %(now: Ping%)'), table.concat(chatlog, ' | '));
ashita.fs.get_directory = listing;
command('/fl sound chime');
ui.tab = 'Friends';

command('/fl list');
check('/fl list prints rows', said('Selene %- seen') and said('Bob %- nearby'), table.concat(chatlog, ' | '));
command('/fl help');
check('/fl help', said('/fl relay forget'));

-- Overlay stays independent of the main list's view.
command('/fl overlay');
ui.clicks['Pinned 0###fl_view_Pinned'] = true;
frames(1);
ui.clicks['Pinned 0###fl_view_Pinned'] = nil;
check('main filter leaves overlay intact', shows('No friends in Pinned') and shows('^Bob$') and shows('^Friends online$'));
check('no overlay status controls when live status is off', not shows('^%[Set status%]$'));
ui.clicks['Show all friends'] = true;
frames(1);
ui.clicks['Show all friends'] = nil;
command('/fl overlay');
frames(1);
check('all rows restored', shows('row:Bob') and shows('row:Selene') and not shows('^Friends online$'));

-- 4. Turn on live status against the local relay.
local server = ('smoke%d.test'):format(os.time());
command(('/fl relay url http://127.0.0.1:%d'):format(PORT));
command('/fl relay key test-relay-key');
command('/fl relay server ' .. server);
command('/fl relay on');
check('relay commands', said('Relay address set') and said('Relay key set') and said('Game server: ' .. server));
for _ = 1, 300 do
    frames(1, 0.01);
    if (shows('Live status on')) then break; end
end
check('registers and syncs in-game', shows('Live status on'), table.concat(ui.texts, ' | '));
local f = io.open(INSTALL .. '\\config\\addons\\friends\\friends.json', 'rb');
local saved = f and f:read('*a') or '';
if (f) then f:close(); end
check('settings + token saved to friends.json', saved:find('"Selene"') ~= nil and saved:find(server, 1, true) ~= nil);

-- 5. Linking. Other players act straight against the relay, as their own addon would.
local http = require('fl_http');
local json = require('json');
local util = require('fl_util');
local function relay_post(path, body)
    body.relay_key, body.v, body.server = 'test-relay-key', '2.0.0', server;
    local r = http.run_blocking({ url = ('http://127.0.0.1:%d%s'):format(PORT, path), method = 'POST', body = json.encode(body), timeout = 5 }, 5);
    local okj, b = pcall(json.decode, r.body or '');
    return r.status, okj and b or {};
end
local function other(name)
    local _, b = relay_post('/v2/register', { name = name });
    return { name = name, token = b.token };
end
local function code_for(who, target)
    local _, b = relay_post('/v2/code', { name = who.name, token = who.token, target = target });
    return b.code;
end
local function tell(from, text)
    local data = string.char(0x17, 0x00, 0x00, 0x00, 3, 0, 0, 0) .. from .. string.rep('\0', 15 - #from) .. text .. '\0';
    fire('packet_in', { id = 0x0017, data = data, size = #data });
end
local function wait_for(pred, seconds)
    local stop = socket.gettime() + seconds;
    while (socket.gettime() < stop) do
        frames(1, 0.05);
        if (pred()) then return true; end
    end
    return false;
end

check('verify buttons for unlinked friends', shows('%[Verify%]'), table.concat(ui.texts, ' | '));
check('update notice in the window', shows('Update available: 9%.0%.0'));
local installed_version = addon.version:gsub('%.', '%%.');
check('update notice in chat', said('newer version of the friends addon is out %(9%.0%.0, you have ' .. installed_version .. '%)'));
command('/fl verify anemone');
check("can't verify yourself", said("That's you"));

-- Anemone presses Verify for Selene with the chat line closed: the code goes in once
-- the chat line opens, and nothing is sent until Enter.
local queued_before = #game.queued;
command('/fl verify selene');
check('verify asks to open the chat line', wait_for(function () return said('Press Space to open your chat line and your link code for Selene') end, 10), table.concat(chatlog, ' | '));
check('row says press space while the chat line is closed', shows('^Press Space$') and not shows('^Press Enter$'));
game.chat_open = true;
frames(4);
local code = (game.input or ''):match('^/tell Selene %[friends%] verify (%w+)$');
check('chat line holds the tell once open', code ~= nil and #code == 6, game.input);
check('row says press enter once it is in', shows('^Press Enter$') and not shows('^Press Space$'));
check('nothing sent to the game', #game.queued == queued_before, table.concat(game.queued, ' | '));

-- Closing the chat line without sending brings Verify back.
local function count(pattern)
    local n = 0;
    for _, t in ipairs(ui.texts) do if (t:find(pattern)) then n = n + 1; end end
    return n;
end
local verify_before = count('^%[Verify%]$');
game.chat_open, game.input = false, nil;
frames(1);
check('closing the chat line brings Verify back', count('^%[Verify%]$') == verify_before + 1 and not shows('^Press '), verify_before);

-- Pressing Verify again reuses the same code instead of asking for a new one.
game.chat_open = true;
command('/fl verify selene');
check('verify again reuses the code', said('Press Enter to send Selene your link code') and game.input == ('/tell Selene [friends] verify ' .. tostring(code)), game.input);

-- The player presses Enter: the tell goes through the game untouched, and the row starts waiting.
check('sending the tell is not blocked', command(game.input) == false);
game.chat_open, game.input = false, nil;
frames(1);
check('row shows waiting once sent', shows('^Waiting$'));

-- Text already in the chat line is never overwritten.
command('/fl tell carl');
game.chat_open, game.input = true, 'half a sentence';
frames(4);
check('existing chat text left alone', game.input == 'half a sentence' and said('left it alone'), game.input);
game.chat_open, game.input = false, nil;

-- Selene's addon receives the tell and confirms; she has Anemone on her list.
local sel = other('Selene');
local st1 = relay_post('/v2/confirm', { name = 'Selene', token = sel.token, code = code or '', sender = 'Anemone' });
check('selene confirms the code', st1 == 200);
relay_post('/v2/sync', { name = 'Selene', token = sel.token, friends = { 'Anemone' }, presence = { zone = 230, job = 6, lvl = 70, msg = 'LFG Kuftal' } });

-- Someone not on the list sends a code: an offer shows up, Add back links you.
local zara = other('Zara');
tell('Zara', util.verify_message(code_for(zara, 'Anemone')));
frames(1);
check('offer shown', shows('Zara wants to share live status') and said('Zara wants to share live status'));
ui.clicks['Add back'] = true;
frames(1);
ui.clicks['Add back'] = nil;
check('add back adds them', said('Added Zara'));
check('add back confirms the code', wait_for(function () return said('Linked with Zara') end, 10), table.concat(chatlog, ' | '));

-- A friend already on your list sends a code: confirmed without asking.
local bobp = other('Bob');
tell('Bob', 'here you go: ' .. util.verify_message(code_for(bobp, 'Anemone')));
check('code from a friend confirms itself', wait_for(function () return said('Linked with Bob') end, 10), table.concat(chatlog, ' | '));

-- Blocked players' codes are ignored.
command('/fl block yan');
check('block', said('Blocked Yan'));
local yan = other('Yan');
local before_yan = #chatlog;
tell('Yan', util.verify_message(code_for(yan, 'Anemone')));
frames(2);
check('blocked code ignored', not shows('Yan wants') and #chatlog == before_yan, table.concat(chatlog, ' | ', before_yan + 1));
command('/fl blocked');
check('/fl blocked lists them', said('Blocked: Yan'));
command('/fl unblock yan');
check('unblock', said('Unblocked Yan'));

-- Blocking someone you're linked with removes the link on the relay too.
local tia = other('Tia');
command('/fl add tia');
tell('Tia', util.verify_message(code_for(tia, 'Anemone')));
check('linked with tia', wait_for(function () return said('Linked with Tia') end, 10), table.concat(chatlog, ' | ', #chatlog - 3));
local function tia_sees_anemone()
    socket.sleep(0.6); -- the test relay takes one sync per 500ms
    local _, b = relay_post('/v2/sync', { name = 'Tia', token = tia.token, friends = { 'Anemone' } });
    for _, fr in ipairs(b.friends or {}) do if (fr.name == 'Anemone') then return fr; end end
    return {};
end
check('tia sees the link', tia_sees_anemone().linked == true);
command('/fl block tia');
check('blocking says the link goes too', said('Blocked Tia%. Removed from your list%. Their link codes will be ignored, and any live%-status link with them is removed'),
    table.concat(chatlog, ' | ', #chatlog - 2));
check('...and the relay drops it', wait_for(function () return tia_sees_anemone().linked == false; end, 10));
check('nothing left waiting to unlink', next((fl_data_all().relay or {}).unlinks or {}) == nil);
command('/fl unblock tia');

-- Blocking asks whether to add them to the game's own blacklist; yes runs /blacklist add.
local function last_queued() return game.queued[#game.queued] or ''; end
command('/fl block vex');
check('block asks about the game blacklist', said('Blocked Vex') and said('Also add Vex to your game blacklist%? Click Add to blacklist'));
frames(1);
check('the question shows in the window', shows('^Blocked Vex%. Add them to your game blacklist too%?$')
    and shows('^%[Add to blacklist%]$') and shows('^%[No thanks%]$'), table.concat(ui.texts, ' | '));
ui.clicks['Add to blacklist'] = true;
frames(1);
ui.clicks['Add to blacklist'] = nil;
check('yes runs /blacklist add', last_queued() == '/blacklist add Vex' and said('Sent /blacklist add Vex'), last_queued());
frames(1);
check('...and the question goes away', not shows('^Blocked Vex%.'));
command('/fl block wren');
frames(1);
local queued_wren = #game.queued;
ui.clicks['No thanks'] = true;
frames(1);
ui.clicks['No thanks'] = nil;
frames(1);
check('no thanks just closes it', not shows('^Blocked Wren%.') and #game.queued == queued_wren);
command('/fl verify wren');
check('no link codes for blocked players', said('Wren is blocked, so no link codes'));

-- Unblocking asks the opposite question; yes runs /blacklist delete.
command('/fl unblock vex');
check('unblock asks about the game blacklist', said('Unblocked Vex%.') and said('If Vex is on your game blacklist, click Remove from blacklist'));
frames(1);
check('the unblock question shows', shows("^Unblocked Vex%. If they're on your game blacklist, take them off too%?$") and shows('^%[Remove from blacklist%]$'),
    table.concat(ui.texts, ' | '));
ui.clicks['Remove from blacklist'] = true;
frames(1);
ui.clicks['Remove from blacklist'] = nil;
check('yes runs /blacklist delete', last_queued() == '/blacklist delete Vex' and said('Sent /blacklist delete Vex'), last_queued());
frames(1);
check('...and the question goes away', not shows('^Unblocked Vex%.'));
command('/fl unblock wren');
frames(1);
queued_wren = #game.queued;
ui.clicks['No thanks'] = true;
frames(1);
ui.clicks['No thanks'] = nil;
frames(1);
check('no thanks leaves the game blacklist alone', not shows('^Unblocked Wren%.') and #game.queued == queued_wren);
command('/fl block yara');
command('/fl unblock yara');
frames(1);
check('unblocking before answering the block question asks nothing', not shows('Yara') and not said('If Yara is on your game blacklist'));
command('/fl block xyl');
command('/fl add xyl');
frames(1);
check('adding back before answering drops the question', not shows('Xyl%.') and said('Added Xyl%. This also unblocks them'));
command('/fl remove xyl');
command('/fl block zoe');
frames(1);
ui.clicks['Add to blacklist'] = true;
frames(1);
ui.clicks['Add to blacklist'] = nil;
command('/fl add zoe');
frames(1);
check('adding back someone you blacklisted asks the unblock question', shows("^Unblocked Zoe%. If they're on your game blacklist, take them off too%?$"));
ui.clicks['Remove from blacklist'] = true;
frames(1);
ui.clicks['Remove from blacklist'] = nil;
check('...and removes them', last_queued() == '/blacklist delete Zoe');
command('/fl remove zoe');

-- Questions sit in a highlighted box that pulses when one first shows up, then settles.
ui.time = 100;
command('/fl block una');
frames(1);
local function rowbg(pattern) -- the background alpha of the box row whose text matches
    local last;
    for _, t in ipairs(ui.texts) do
        local a = t:match('^rowbg:([%d.]+)$');
        if (a) then last = tonumber(a); elseif (t:find(pattern)) then return last; end
    end
end
local bright = rowbg('^Blocked Una%.');
check('questions go in the highlighted box', shows('^table:##fl_asks$') and bright ~= nil, table.concat(ui.texts, ' | '));
check('a new question scrolls the window up to it', shows('^scrolly:0$'));
ui.time = 106;
frames(1);
check('...only once, so you can scroll away', not shows('^scrolly:0$'));
local settled = rowbg('^Blocked Una%.');
check('a new question starts bright, then settles', bright ~= nil and settled ~= nil and bright > settled + 0.2, ('%s -> %s'):format(tostring(bright), tostring(settled)));
ui.time = nil;
ui.clicks['No thanks'] = true;
frames(1);
ui.clicks['No thanks'] = nil;
frames(1);
check('no box when nothing is waiting', not shows('^table:##fl_asks$'));
command('/fl unblock una');
frames(1);
ui.clicks['No thanks'] = true;
frames(1);
ui.clicks['No thanks'] = nil;
frames(1);

-- Questions show on every tab: unblocking from Settings asks right there.
command('/fl block vix');
frames(1);
ui.clicks['Add to blacklist'] = true;
frames(1);
ui.clicks['Add to blacklist'] = nil;
ui.tab = 'Settings';
frames(1);
ui.clicks['Unblock'] = true;
frames(1);
ui.clicks['Unblock'] = nil;
frames(1);
check('unblocking in Settings asks right there', said('Unblocked Vix') and shows('^hdr:Live status$')
    and shows("^Unblocked Vix%. If they're on your game blacklist, take them off too%?$"), table.concat(ui.texts, ' | '));
check('...and scrolls up to it there too', shows('^scrolly:0$'));
ui.clicks['Remove from blacklist'] = true;
frames(1);
ui.clicks['Remove from blacklist'] = nil;
check('...and Remove from blacklist works there', last_queued() == '/blacklist delete Vix', last_queued());
ui.tab = 'Friends';
frames(1);

-- Blocking someone cancels a link code you were about to send them.
command('/fl verify quin');
check('verify got a code', wait_for(function () return said('Press Space to open your chat line and your link code for Quin') end, 10),
    table.concat(chatlog, ' | ', #chatlog - 3));
command('/fl block quin');
game.chat_open = true;
frames(3);
check('...so it never goes in the chat line', not (game.input or ''):find('verify'), game.input);
game.chat_open, game.input = false, nil;
command('/fl unblock quin');
frames(1);

-- Muted link alerts: the offer still shows in the window, just no chat line.
command('/fl notify links off');
check('mute link alerts', said('Alerts for link codes: off'));
local xia = other('Xia');
tell('Xia', util.verify_message(code_for(xia, 'Anemone')));
frames(1);
check('muted offer still in the window', shows('Xia wants to share live status') and not said('Xia wants'));
ui.clicks['Dismiss'] = true;
frames(1);
ui.clicks['Dismiss'] = nil;
frames(1);
check('dismiss hides the offer', not shows('Xia wants'));

-- Within a sync or two Anemone's addon sees the link: Selene shows live.
check('selene shows online once linked', wait_for(function () return shows('^Online for ') end, 30), table.concat(ui.texts, ' | '));
check("her status message shows next to it", shows('^LFG Kuftal$'));
check('linked alert for the code anemone sent', said('Selene confirmed your link code'));
command('/fl list');
check('/fl list shows the live friend', said('Selene %- online'), table.concat(chatlog, ' | '));
check('/fl list shows online time and status', said('Selene %- online, for [^,]+, .*"LFG Kuftal"'), table.concat(chatlog, ' | '));

-- Your own status: /fl status, the Set status button with presets, and your own text.
command('/fl status');
check('no status yet', said('No status set'));
command('/fl status LFG Kuftal');
check('status set', said('Status set: LFG Kuftal'));
frames(1);
check('your status shows in the window', shows('^%[Your status: LFG Kuftal##fl_status_btn%]$'), table.concat(ui.texts, ' | '));
ui.clicks['x##fl_status_clear'] = true;
frames(1);
ui.clicks['x##fl_status_clear'] = nil;
check('clear button', said('Status cleared'));
frames(1);
ui.clicks['Set status'] = true;
frames(1);
ui.clicks['Set status'] = nil;
frames(1);
check('set status opens the presets', shows('^%[LFG%]$') and shows('^%[AFK%]$') and shows('^%[Busy%]$') and shows('^%[Invisible%]$')
    and not shows('^%[Crafting%]$') and not shows('^%[Back soon%]$'));
ui.clicks['AFK'] = true;
frames(1);
ui.clicks['AFK'] = nil;
check('a preset sets it', said('Status set: AFK'));
local cleared_at = #chatlog;
command('/fl status off');
check('/fl status off', said('Status cleared', cleared_at + 1));
ui.clicks['Set status'] = true;
frames(1);
ui.clicks['Set status'] = nil;
frames(1);
ui.inputs['##fl_status_text'] = 'Selling crystals';
frames(1);
ui.inputs['##fl_status_text'] = nil;
check('your own text', said('Status set: Selling crystals'));

-- Invisible: a status that's the same switch as Appear offline.
command('/fl status invisible');
check('/fl status invisible', said('Status set: Invisible%. You appear offline'));
frames(1);
check('Invisible shows as your status', shows('^%[Your status: Invisible##fl_status_btn%]$'), table.concat(ui.texts, ' | '));
local asked_at = #chatlog;
command('/fl status');
check('going invisible replaces your status message', said('Your status: Invisible', asked_at + 1) and not said('Selling crystals', asked_at + 1));
ui.clicks['Your status: Invisible##fl_status_btn'] = true;
frames(1);
ui.clicks['Your status: Invisible##fl_status_btn'] = nil;
frames(1);
check('clicking your status opens the choices', shows('^%[LFG%]$') and shows('^%[Invisible%]$'));
ui.clicks['LFG'] = true;
frames(1);
ui.clicks['LFG'] = nil;
check('picking another status makes you visible again', said('Status set: LFG%. You appear online again'));
frames(1);
check('...and shows it', shows('^%[Your status: LFG##fl_status_btn%]$'));
ui.clicks['Your status: LFG##fl_status_btn'] = true;
frames(1);
ui.clicks['Your status: LFG##fl_status_btn'] = nil;
ui.clicks['Invisible'] = true;
frames(1);
ui.clicks['Invisible'] = nil;
frames(1);
check('the Invisible button', said('Status set: Invisible', asked_at + 1) and shows('^%[Your status: Invisible##fl_status_btn%]$'));
ui.clicks['x##fl_status_clear'] = true;
frames(1);
ui.clicks['x##fl_status_clear'] = nil;
frames(1);
check('the x makes you visible again', said('Status cleared%. You appear online again') and shows('^%[Set status%]$'));
command('/fl status LFG');
command('/fl hide on');
frames(1);
check('/fl hide on shows Invisible', said('You now appear offline %(status: Invisible%)') and shows('^%[Your status: Invisible##fl_status_btn%]$'));
command('/fl hide off');
frames(1);
check('/fl hide off', said('You now appear online') and shows('^%[Set status%]$'), table.concat(ui.texts, ' | '));
ui.tab = 'Settings';
frames(1);
check('the Settings checkbox says it is the same thing', shows('^cb:Appear offline %(the Invisible status%)$'));
ui.checks['Appear offline (the Invisible status)'] = true;
frames(1);
ui.tab = 'Friends';
frames(1);
check('the Settings checkbox is the same switch', shows('^%[Your status: Invisible##fl_status_btn%]$'), table.concat(ui.texts, ' | '));
command('/fl relay');
check('/fl relay shows it', said('Your status: Invisible'));
do
    local start = #chatlog + 1;
    command('/fl diagnose');
    local report = table.concat(chatlog, ' ', start);
    check('diagnostics show sync and save state', report:find('last sync:') and report:find('save:'));
    check('diagnostics show the installed version', report:find('Friends ' .. addon.version .. ' |', 1, true) ~= nil);
    check('diagnostics show aggregate reply and timing data', report:find('Sync 1') and report:find('parse/apply'));
    check('diagnostics include transport and TLS timing together', report:find('HTTP peak', 1, true) and report:find('TLS setup', 1, true));
    for _, private in ipairs({ server, '127.0.0.1', 'test-relay-key', 'Selene', 'Invisible' }) do
        check('diagnostics omit ' .. private, not report:find(private, 1, true));
    end
end
command('/fl status off');
frames(1);
check('/fl status off makes you visible', shows('^%[Set status%]$'));
command('/fl status Selling crystals');

check('chime when a friend came online', #game.sounds >= 1 and game.sounds[#game.sounds]:find('\\sounds\\Chime%.wav$') ~= nil, table.concat(game.sounds, ' | '));

ui.tab = 'Settings';
frames(1);
check('settings: link alert toggle and block list', shows('cb:Chat message when someone sends you a link code') and shows('^Nobody%.'));
check('settings: sound, login summary and overlay toggles', shows('cb:Play a sound when a friend comes online')
    and shows('cb:List online friends when you log in') and shows('cb:Show the small overlay of online friends'));
ui.tab = 'Friends';

-- 6. Notes, pins, search and the overlay.
local function first_row()
    for _, t in ipairs(ui.texts) do
        local n = t:match('^row:(.+)$');
        if (n) then return n; end
    end
end
command('/fl note selene PLD main, met in Kuftal');
check('note saved', said('Note saved for Selene: PLD main, met in Kuftal'));
frames(1);
check('note shows in the Note column', shows('^row:PLD main, met in Kuftal##note$'));
ui.hover = true;
frames(1);
ui.hover = nil;
check('hovering a note offers to edit it', shows('^tip:PLD main, met in Kuftal\n%(click to edit%)$') and shows('^tip:Click to add a note$'));
command('/fl list');
check('/fl list shows the note', said('Selene %- .*%(PLD main, met in Kuftal%)'), table.concat(chatlog, ' | '));
command('/fl note zed hi');
check('note for someone not on the list', said('Zed is not on your list'));

-- Clicking an empty note cell (Carl's) opens a box right there; Enter saves.
ui.select = { label = '##note', id = 'Carl' };
frames(1);
ui.select, ui.focused = nil, nil;
frames(1);
check('clicking the note cell opens a text box with focus', shows('^input:##edit_note$') and ui.focused == true);
ui.inputs['##edit_note'] = 'Crafter, goldsmith';
frames(1);
ui.inputs['##edit_note'] = nil;
frames(1);
check('enter saves the note', said('Note saved for Carl: Crafter, goldsmith') and shows('^row:Crafter, goldsmith##note$') and not shows('^input:##edit_note$'));

-- Clicking away (the box stops being active) cancels and keeps the old note.
local saved_before = #chatlog;
ui.select = { label = 'Crafter, goldsmith##note', id = 'Carl' };
frames(1);
ui.select, ui.active = nil, true;
frames(1);
ui.active = false;
frames(1); -- this frame notices the box lost focus...
frames(1); -- ...and this one shows the note again
check('clicking away cancels', not shows('^input:##edit_note$') and #chatlog == saved_before and shows('^row:Crafter, goldsmith##note$'),
    table.concat(chatlog, ' | ', saved_before + 1));

-- "Edit note" in the right-click menu goes to the same box (just Bob's menu open).
ui.popup, ui.clicks['menu:Edit note'] = 'Bob', true;
frames(1);
ui.popup, ui.clicks['menu:Edit note'] = nil, nil;
frames(1);
check('edit note from the right-click menu', shows('^input:##edit_note$'));
ui.inputs['##edit_note'] = '';
frames(1);
ui.inputs['##edit_note'] = nil;
check('saving an empty note clears it', said('Note cleared for Bob'));
command('/fl note carl');
check('note cleared', said('Note cleared for Carl'));

command('/fl pin carl');
check('pin', said('Pinned Carl to the top'));
frames(1);
check('pinned friend sorts first', first_row() == 'Carl' and shows('^%*$'), first_row());
command('/fl unpin carl');
frames(1);
check('unpin', said('Unpinned Carl') and first_row() ~= 'Carl', first_row());

ui.inputs['##fl_search'] = 'pld';
frames(1);
check('search matches notes', shows('row:Selene') and not shows('row:Bob') and not shows('row:Carl'));
ui.inputs['##fl_search'] = 'zz';
frames(1);
check('search with no matches', shows('No friends match "zz"') and not shows('row:'));
ui.inputs['##fl_search'] = '';
frames(1);
ui.inputs['##fl_search'] = nil;
check('clearing the search shows everyone', shows('row:Bob') and shows('row:Selene'));

-- 7. Sorting by clicking headers (the fake hands the addon ImGui's sort state).
local function row_order()
    local out = {};
    for _, t in ipairs(ui.texts) do
        local n = t:match('^row:(%a+)$'); -- names only: notes end in ##note, group headers in ##grp_...
        if (n) then table.insert(out, n); end
    end
    return table.concat(out, ',');
end
frames(1);
check('normal order', row_order() == 'Selene,Bob,Carl,Zara', row_order());
check('headers are sortable, buttons are not', has(ui.table_flags, ImGuiTableFlags_Sortable) and has(ui.table_flags, ImGuiTableFlags_SortTristate)
    and has(ui.columns['##actions'], ImGuiTableColumnFlags_NoSort));
ui.sort_specs = { SpecsCount = 1, Specs = { ColumnUserID = 1, ColumnIndex = 0, SortDirection = ImGuiSortDirection_Descending } };
frames(1);
check('sort by name, reversed', row_order() == 'Zara,Selene,Carl,Bob', row_order());
ui.sort_specs = { SpecsCount = 1, Specs = { ColumnUserID = 3, ColumnIndex = 2, SortDirection = ImGuiSortDirection_Ascending } };
frames(1);
check('sort by where, unknown last', row_order() == 'Bob,Selene,Carl,Zara', row_order());
ui.sort_specs = { SpecsCount = 1, Specs = { { ColumnUserID = 1, ColumnIndex = 0, SortDirection = ImGuiSortDirection_Ascending } } };
frames(1);
check('sort state given as a list also works', row_order() == 'Bob,Carl,Selene,Zara', row_order());
ui.sort_specs = { SpecsCount = 1, Specs = { ColumnUserID = 0, ColumnIndex = 0, SortDirection = ImGuiSortDirection_Descending } };
frames(1);
check('sort by column position when there is no column id', row_order() == 'Zara,Selene,Carl,Bob', row_order());
ui.sort_specs = { SpecsCount = 0 };
frames(1);
check('third click: back to the normal order', row_order() == 'Selene,Bob,Carl,Zara', row_order());
ui.sort_specs = nil;

-- Groups: sections with counts, folding, the right-click menu, and /fl group.
command('/fl group selene Linkshell');
check('group set', said('Moved Selene to Linkshell'));
command('/fl group zara linkshell');
check('group reuses the existing spelling', said('Moved Zara to Linkshell'));
frames(1);
local function header(pattern)
    for _, t in ipairs(ui.texts) do
        local h = t:match('^row:(.-##grp_.+)$');
        if (h and h:find(pattern)) then return h; end
    end
end
check('group sections with counts', header('^%- Linkshell %(2%), 1 online##grp_Linkshell$') ~= nil
    and header('^%- Other %(2%), 1 online##grp_Other$') ~= nil and row_order() == 'Selene,Zara,Bob,Carl', table.concat(ui.texts, ' | '));
ui.select = { label = header('##grp_Linkshell$') };
frames(1);
ui.select = nil;
frames(1);
check('clicking a group header folds it', header('^%+ Linkshell') ~= nil and row_order() == 'Bob,Carl' and fl_data_ui().collapsed.Linkshell == true, row_order());
ui.inputs['##fl_search'] = 'sel';
frames(1);
check('search shows matches inside folded groups', row_order() == 'Selene', row_order());
ui.inputs['##fl_search'] = '';
frames(1);
ui.inputs['##fl_search'] = nil;
ui.select = { label = header('##grp_Linkshell$') };
frames(1);
ui.select = nil;
frames(1);
check('clicking again unfolds it', row_order() == 'Selene,Zara,Bob,Carl', row_order());
ui.popup, ui.menu, ui.clicks['menu:Linkshell'] = 'Bob', 'Group', true;
frames(1);
ui.popup, ui.menu, ui.clicks['menu:Linkshell'] = nil, nil, nil;
check('group from the right-click menu', said('Moved Bob to Linkshell'));
ui.popup, ui.menu, ui.inputs['##newgroup'] = 'Carl', 'Group', 'Crafters';
frames(1);
ui.popup, ui.menu, ui.inputs['##newgroup'] = nil, nil, nil;
check('new group from the right-click menu', said('Moved Carl to Crafters'));
command('/fl groups');
check('/fl groups', said('Groups: Crafters %(1%), Linkshell %(3%)'), table.concat(chatlog, ' | '));
command('/fl list');
check('/fl list shows groups', said('Bob %- .*%[Linkshell%]'));
command('/fl group bob');
check('taking someone out of a group', said('Removed Bob from Linkshell'));
command('/fl group selene');
command('/fl group zara');
command('/fl group carl');
frames(1);
check('empty groups stay until deleted', header('^%- Linkshell %(empty%)##grp_Linkshell$') ~= nil
    and header('^%- Crafters %(empty%)##grp_Crafters$') ~= nil and row_order() == 'Selene,Bob,Carl,Zara', table.concat(ui.texts, ' | '));

-- Making groups: /fl groups add, the Groups panel next to the search box, and a group header's right-click menu.
command('/fl groups add Static');
check('create an empty group', said('Created the group Static'));
command('/fl groups add static');
check('no duplicate groups', said('You already have a group called Static'));
command('/fl groups add other');
check('"Other" is reserved', said('where friends without a group go'));
command('/fl groups');
check('/fl groups lists empty ones', said('Groups: Crafters %(empty%), Linkshell %(empty%), Static %(empty%)'), table.concat(chatlog, ' | '));
ui.clicks['Groups'] = true;
frames(1);
ui.clicks['Groups'] = nil;
frames(1);
check('Groups button opens the group panel', shows('^input:##fl_new_group$') and shows('^Static %(empty%)$') and shows('^%[Rename##Static%]$'));
ui.inputs['##fl_new_group'] = 'Party';
frames(1);
ui.inputs['##fl_new_group'] = nil;
check('create from the panel', said('Created the group Party'));
ui.clicks['Rename##Static'] = true;
frames(1);
ui.clicks['Rename##Static'] = nil;
frames(1);
check('rename opens a box', shows('^input:##fl_rename$'));
ui.inputs['##fl_rename'] = 'Static Party';
frames(1);
ui.inputs['##fl_rename'] = nil;
check('rename from the panel', said('Renamed Static to Static Party'));
ui.clicks['Delete##Party'] = true;
frames(1);
ui.clicks['Delete##Party'] = nil;
check('delete from the panel', said('Deleted the group Party'));
ui.open_popups = {};
frames(1);
ui.popup, ui.inputs['##grp_rename'] = '##grpctx_Linkshell', 'LS';
frames(1);
ui.popup, ui.inputs['##grp_rename'] = nil, nil;
check('rename from a group header', said('Renamed Linkshell to LS'));
ui.popup, ui.clicks['menu:Delete group'] = '##grpctx_LS', true;
frames(1);
ui.popup, ui.clicks['menu:Delete group'] = nil, nil;
check('delete from a group header', said('Deleted the group LS'));
command('/fl groups rename "Static Party" Statics');
check('rename by command', said('Renamed Static Party to Statics'));
command('/fl group bob statics');
frames(1);
check('a new group name puts them in it', header('^%- Statics %(1%)') ~= nil, table.concat(ui.texts, ' | '));
ui.clicks['Groups'] = true;
frames(1);
ui.clicks['Groups'] = nil;
ui.clicks['Delete##Statics'] = true;
frames(1);
ui.clicks['Delete##Statics'] = nil;
frames(1);
check('a group with people asks before deleting', shows('^%[Sure%?##Statics%]$') and not said('Deleted the group Statics'));
ui.clicks['Sure?##Statics'] = true;
frames(1);
ui.clicks['Sure?##Statics'] = nil;
check('deleting a group moves its members to Other', said('Deleted the group Statics%. 1 moved to Other'));
ui.open_popups = {};
command('/fl group bob crafters');
ui.popup, ui.clicks['menu:Delete group (1 to Other)'] = '##grpctx_Crafters', true;
frames(1);
ui.popup, ui.clicks['menu:Delete group (1 to Other)'] = nil, nil;
check('the header menu says who moves', said('Deleted the group Crafters%. 1 moved to Other'));
frames(1);
check('no groups: back to one list', row_order() == 'Selene,Bob,Carl,Zara' and header('') == nil, row_order());

-- Online alerts for pinned friends only (calls the addon's alert function directly).
local function upvalue(fn, name)
    local i = 1;
    while (true) do
        local n, v = debug.getupvalue(fn, i);
        if (n == nil) then return nil; end
        if (n == name) then return v; end
        i = i + 1;
    end
end
local addon_notify = upvalue(handlers['load']['fl_load'], 'notify');
check('found the alert function', type(addon_notify) == 'function');
command('/fl notify pinned on');
check('pinned-only toggle', said('Online alerts only for pinned friends: on'));
local lines_before = #chatlog;
addon_notify('online', 'Carl', { zone = 100 });
check('no alert for an unpinned friend', #chatlog == lines_before, table.concat(chatlog, ' | ', lines_before + 1));
command('/fl pin carl');
socket.sleep(3.1); -- one sound per 3 seconds
local sounds_before = #game.sounds;
addon_notify('online', 'Carl', { zone = 100 });
check('alert and sound for a pinned friend', said('Carl is online in West Ronfaure') and #game.sounds == sounds_before + 1);
command('/fl unpin carl');
command('/fl notify pinned off');

-- Stepping aside during cutscenes and zoning.
game.status = 4;
socket.sleep(0.6); -- the addon checks your character twice a second
frames(1);
check('hidden during a cutscene', not ui.windows['Friends##fl_main']);
game.status = 0;
socket.sleep(0.6);
frames(1);
check('back after the cutscene', ui.windows['Friends##fl_main'] == true);
game.zoning = 1;
socket.sleep(0.6);
frames(1);
check('hidden while zoning', not ui.windows['Friends##fl_main']);
game.zoning = 0;
socket.sleep(0.6);
frames(1);
ui.tab = 'Settings';
ui.checks['Hide during cutscenes and zoning'] = false;
frames(1);
game.status = 4;
socket.sleep(0.6);
frames(1);
check('can be turned off', ui.windows['Friends##fl_main'] == true and fl_data_ui().hide_busy == false);
game.status = 0;
ui.checks['Hide during cutscenes and zoning'] = true;
socket.sleep(0.6); -- let the addon notice the cutscene ended
frames(1);

-- Settings are grouped into foldable sections.
frames(1);
check('settings sections', shows('^hdr:Live status$') and shows('^hdr:Alerts$') and shows('^hdr:Window$')
    and shows('^hdr:Blocked players %(0%)###fl_blocked$') and shows('^hdr:Relay connection$'));
check('pinned-only setting in Alerts', shows('^cb:Only for pinned friends$'));
check('online times setting in Live status', shows("^cb:Share how long I've been on and when I was last on$"));
command('/fl relay share times off');
check('/fl relay share times', said('Sharing times: off'));
command('/fl relay share times on');
ui.folded['Alerts'] = true;
frames(1);
check('folding a section hides its settings', not shows('^cb:Play a sound when a friend comes online$') and shows('^cb:Share my zone$'));
ui.folded['Alerts'] = nil;
ui.tab = 'Friends';
frames(1);

command('/fl overlay');
check('overlay on', said('Overlay on'));
command('/fl');  -- close the main window: the overlay stays
frames(1);
check('overlay shows online friends without the main window', ui.windows['Friends online##fl_overlay'] and not ui.windows['Friends##fl_main']
    and shows('^Friends online$') and shows('^Selene$') and shows("^Southern San d'Oria$"), table.concat(ui.texts, ' | '));
check('overlay shows a friend standing nearby', shows('^Bob$') and shows('^Nearby$'), table.concat(ui.texts, ' | '));
check("overlay shows a friend's status message", shows('^LFG Kuftal$'));
do
    local function click(label)
        ui.clicks[label] = true;
        frames(1);
        ui.clicks[label] = nil;
        frames(1);
    end
    check('overlay shows my current status', shows('^%[Me: Selling crystals##fl_status_btn%]$'));
    click('x##fl_status_clear');
    check('clear from the overlay', shows('^%[Set status%]$'));
    click('Set status');
    check('overlay opens status picker', shows('^%[AFK%]$') and shows('^%[Invisible%]$'));
    click('AFK');
    check('overlay sets a preset', shows('^%[Me: AFK##fl_status_btn%]$'));
    click('Me: AFK##fl_status_btn');
    click('Invisible');
    check('overlay shows Invisible', shows('^%[Me: Invisible##fl_status_btn%]$'));
    click('x##fl_status_clear');
    check('overlay can leave Invisible', shows('^%[Set status%]$'));
    click('Set status');
    ui.inputs['##fl_status_text'] = 'Selling crystals in Bastok';
    frames(1);
    ui.inputs['##fl_status_text'] = nil;
    ui.hover = true;
    frames(1);
    ui.hover = nil;
    check('overlay previews custom text with the full status on hover',
        shows('^%[Me: Selling crystals in Ba%.%.%.##fl_status_btn%]$') and shows('^tip:Selling crystals in Bastok$'));
end
check('overlay shows a recently seen friend as probably online', shows('^Carl$') and shows('^seen just now %(party%)$'), table.concat(ui.texts, ' | '));
local function at(pattern) for i, t in ipairs(ui.texts) do if (t:find(pattern)) then return i; end end return math.huge; end
check('no group labels without groups', not shows('^Other$'));
command('/fl group selene Static');
frames(1);
check('overlay splits into groups like the list', at('^Static$') < at('^Selene$') and at('^Selene$') < at('^Other$')
    and at('^Other$') < at('^Bob$') and at('^Other$') < at('^Carl$'), table.concat(ui.texts, ' | '));
command('/fl groups add Empty');
frames(1);
check('groups with nobody on get no label', not shows('^Empty$'));
command('/fl group selene');
frames(1);
check('no labels when nobody shown is in a group', not shows('^Static$') and not shows('^Other$'), table.concat(ui.texts, ' | '));
command('/fl groups delete static');
command('/fl groups delete empty');
frames(1);

-- Overlay options: size, the compact styles, and friends seen recently.
command('/fl overlay size 120');
check('/fl overlay size', said('Overlay size: 120%%'));
frames(1);
check('a bigger overlay pushes a bigger font', shows('^font:15%.6$'), table.concat(ui.texts, ' | '));
command('/fl overlay size 300');
check('size stops at 150%', said('Overlay size: 150%%'));
command('/fl overlay size');
check('/fl overlay size shows it', said('Overlay size: 150%%%. /fl overlay size'));
command('/fl overlay size 100');
frames(1);
check('normal size pushes no font', not shows('^font:'));
command('/fl overlay style names');
check('/fl overlay style', said('Overlay style: Names only'));
frames(1);
check('names only: no zones or jobs', shows('^Selene$') and shows('^Bob$') and shows('^Carl$')
    and not shows("^Southern San d'Oria$") and not shows('^Nearby$'), table.concat(ui.texts, ' | '));
check('...and a shorter header', shows('^2 online$') and shows('^, 1 seen$') and not shows('^Friends online$'), table.concat(ui.texts, ' | '));
command('/fl overlay style row');
frames(1);
check('names in a row', shows('^Selene$') and shows('^Bob$') and not shows("^Southern San d'Oria$"), table.concat(ui.texts, ' | '));
command('/fl group selene Static');
frames(1);
check('names in a row: a line per group', shows('^Static:$') and shows('^Other:$') and at('^Static:$') < at('^Selene$') and at('^Other:$') < at('^Bob$'),
    table.concat(ui.texts, ' | '));
command('/fl groups delete static');
command('/fl overlay style bogus');
check('an unknown style shows the current one', said('Overlay style: Names in a row%. /fl overlay style full'));
command('/fl overlay seen off');
check('/fl overlay seen off', said('only friends who are confirmed online'));
frames(1);
check('seen off hides friends only seen recently', not shows('^Carl$') and shows('^Selene$') and not shows('^, 1 seen$'), table.concat(ui.texts, ' | '));
command('/fl overlay seen on');
ui.popup = '##fl_ov_menu';
frames(1);
check('right-click the overlay for options', shows('^menu:Names in a row %(checked%)$') and shows('^menu:Larger$') and shows('^menu:Smaller$')
    and shows('^menu:Show friends seen recently %(checked%)$') and shows('^menu:Hide overlay$') and shows('^Size: 100%%$'), table.concat(ui.texts, ' | '));
ui.clicks['menu:Full'] = true;
frames(1);
ui.clicks['menu:Full'] = nil;
ui.clicks['menu:Larger'] = true;
frames(1);
ui.clicks['menu:Larger'] = nil;
ui.popup = nil;
frames(1);
local ov = fl_data_ui();
check('the menu changes style and size', ov.overlay_style == 'full' and math.abs((ov.overlay_scale or 0) - 1.1) < 0.001, tostring(ov.overlay_scale));
command('/fl overlay size 100');
frames(1);

-- Minimize to one line and back.
ui.clicks['-##fl_ov_size'] = true;
frames(1);
ui.clicks['-##fl_ov_size'] = nil;
frames(1);
check('minimized overlay is one line', shows('^Friends online: 2$') and shows('^, 1 seen$') and not shows('^Selene$')
    and shows('^%[%+##fl_ov_size%]$'), table.concat(ui.texts, ' | '));
check('minimized state is saved', fl_data_ui().overlay_min == true);
check('minimized overlay keeps a short status', shows('^%[Me: Selling cr%.%.%.##fl_status_btn%]$'));
ui.clicks['x##fl_status_clear'] = true;
frames(1);
ui.clicks['x##fl_status_clear'] = nil;
frames(1);
check('clear status while minimized', shows('^%[Set status%]$') and not shows('^Selene$'));
ui.clicks['+##fl_ov_size'] = true;
frames(1);
ui.clicks['+##fl_ov_size'] = nil;
frames(1);
check('expanded again', shows('^Selene$') and shows('^%[%-##fl_ov_size%]$'));
command('/fl overlay min');
frames(1);
check('/fl overlay min', said('Overlay minimized to one line') and shows('^Friends online: 2$'));
command('/fl overlay min');
frames(1);
check('/fl overlay min again expands', said('Overlay expanded') and shows('^Selene$'));
command('/fl');
ui.tab = 'Settings';
frames(1);
check('settings: an Overlay section', shows('^hdr:Overlay$') and shows('^cb:Show the small overlay of online friends$')
    and shows('^combo:Style##fl_ov_style=Full$') and shows('^slider:Size##fl_ov_size_slider$') and shows('^cb:Include friends seen in the last 10 minutes$'),
    table.concat(ui.texts, ' | '));
ui.sliders['Size##fl_ov_size_slider'] = 80;
frames(1);
ui.sliders['Size##fl_ov_size_slider'] = nil;
frames(1);
check('the size slider', shows('^font:10%.4$'), table.concat(ui.texts, ' | '));
command('/fl overlay size 100');
ui.tab = 'Friends';
frames(1);
command('/fl overlay off');
frames(1);
check('overlay off', said('Overlay off') and not ui.windows['Friends online##fl_overlay']);

-- Logging back in (here: live status off and on) lists who's online once.
relay_post('/v2/sync', { name = 'Selene', token = sel.token, friends = { 'Anemone' }, presence = { zone = 230, job = 6, lvl = 70 } });
command('/fl relay off');
frames(5, 0.05);
command('/fl diagnose');
check('diagnostics retain the offline reason after disabling', said('Last offline report: .*live status disabled'));
command('/fl relay on');
check('login summary', wait_for(function () return said("Friends online: Selene %(Southern San d'Oria%)") end, 30), table.concat(chatlog, ' | '));
command('/fl notify summary off');
check('summary toggle', said('Login summary: off'));
command('/fl notify sound off');
check('sound toggle', said('Online sound: off'));

-- A status lasts one session: switching characters clears it.
command('/fl status Back soon');
check('status before switching', said('Status set: Back soon'));
game.members[0] = { active = 1, name = 'Meraki', zone = 245, id = 999 };
socket.sleep(0.6);
frames(1);
local switched_at = #chatlog;
command('/fl status');
check('switching characters clears your status', said('No status set', switched_at + 1), table.concat(chatlog, ' | ', switched_at + 1));
game.members[0] = { active = 1, name = 'Anemone', zone = 245, id = 1234 };
socket.sleep(0.6);
frames(1);

command('/fl relay share zone off');
command('/fl hide on');
check('share/hide commands', said('Sharing zone: off') and said('You now appear offline'));
command('/fl relay');
check('/fl relay status', said('Live status: on'));

-- A save that can't be written says so once, keeps the last save, and works again later.
local SAVE_PATH = INSTALL .. '\\config\\addons\\friends\\friends.json';
local function read_save() local h = io.open(SAVE_PATH, 'rb'); local t = h and h:read('*a'); if (h) then h:close(); end return t; end
local saved_before = read_save();
game.fail_saves = true;
local fail_at = #chatlog;
command('/fl note bob saving test');
socket.sleep(2.1);
frames(2);
check('a failed save says so', said("Couldn't save your friends list %(Permission denied%)", fail_at + 1), table.concat(chatlog, ' | ', fail_at + 1));
command('/fl note bob saving test 2');
socket.sleep(2.1);
frames(2);
local save_errors = 0;
for i = fail_at + 1, #chatlog do if (chatlog[i]:find("Couldn't save")) then save_errors = save_errors + 1; end end
check('...only once per problem', save_errors == 1, save_errors);
check('...and the last save is kept as it was', read_save() == saved_before);
game.fail_saves = false;
command('/fl note bob saving test 3');
check('saving works again once the problem is gone', ((fl_data_all().friends or {}).Bob or {}).note == 'saving test 3');

-- 6. Unload: saves and says goodbye to the relay without erroring.
ok, err = pcall(fire, 'unload');
check('unload', ok, err);

os.execute('rm -rf ' .. INSTALL .. ' ' .. INSTALL .. '*');
log(('\n%d passed, %d failed'):format(passed, failed));
os.exit(failed == 0 and 0 or 1);
