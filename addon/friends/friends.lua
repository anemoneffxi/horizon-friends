--[[
* friends - a friends list for FFXI private servers (Ashita v4).
*
*   1. Last seen: notices friends in your chat, party, or standing near you.
*   2. One-click /sea and /tell for anyone on your list.
*   3. Optional live status through a relay: once you and a friend have both
*      added each other and confirmed it with one /tell, you see each other
*      online/offline, zone and job.
*
* Parts 1 and 2 only read what your client already receives. Part 3 is off
* unless you turn it on (or the copy you were given has it pre-configured).
* Nothing is ever sent to the game server unless you click or press Enter.
--]]

addon.name    = 'friends';
addon.author  = 'Anemone';
addon.version = '2.2.1';
addon.desc    = 'Friends list with last-seen, one-click search, and optional mutual live status.';
addon.link    = '';

require('common');
local chat = require('chat');
local socket = require('socket');
local util = require('fl_util');
local Store = require('fl_store');
local tracker = require('fl_tracker');
local Relay = require('fl_relay');
local ui = require('fl_ui');
local theme = require('fl_theme');

local fl = {
    store = nil,
    relay = nil,
    me = { logged_in = false },
    window = { true },
    server_detected = nil,
    next_me = 0,
    next_scan = 0,
    last_zone = nil,
    ui_error = nil,
    offers = {},   -- name -> { code, t }: link codes from people not on your list yet
    blist_prompts = {}, -- name -> 'add' after you block them, 'remove' after you unblock them (questions about the game blacklist)
    hinted = {},   -- names we already told you about while live status was off
    prefill = nil, -- { text, name, t, open_frames }: text to put in the chat line once you open it
    status_msg = nil,   -- your status message (this session only)
    status_owner = nil, -- the character it was set on
    logged_out_at = nil,
    sounds = {},      -- names of the .wav files in the addon's sounds folder
    sound_dir = nil,
    last_sound = 0,
    save_error_told = nil, -- the save problem we last told you about
};

local SHIPPED_SOUNDS = { 'Bell', 'Chime', 'Harp', 'Message', 'Notification', 'Ping', 'Pop' };

local OFFER_TTL = 3600; -- matches the relay's default link code lifetime

local function say(text) print(chat.header(addon.name):append(chat.message(text))); end
local function good(text) print(chat.header(addon.name):append(chat.success(text))); end
local function bad(text) print(chat.header(addon.name):append(chat.error(text))); end

-- The chat line --------------------------------------------------------------------

-- True while the game's chat line is open (not other text boxes like a bazaar comment).
local function chat_is_open()
    local ok, status = pcall(function () return AshitaCore:GetChatManager():IsInputOpen(); end);
    return ok and type(status) == 'number' and bit.band(status, 0x10) ~= 0;
end

local function chat_text()
    local ok, raw = pcall(function () return AshitaCore:GetChatManager():GetInputTextRaw(); end);
    return (ok and type(raw) == 'string') and raw or '';
end

local function strip(s) return (s:gsub('%s+', '')); end

-- True when the chat line holds something you typed, which must never be replaced. An empty
-- line, the same text, or just "/tell Name" (from an earlier click) can be.
local function has_draft(text)
    local current = chat_text();
    if (strip(current) == '' or strip(current) == strip(text)) then return false; end
    local cmd = current:match('^%s*(/%a+)%s+%a+%s*$');
    return not (cmd ~= nil and (cmd:lower() == '/tell' or cmd:lower() == '/t'));
end

-- Puts text in your chat line for you to send with Enter. The game only takes it while
-- the chat line is open, so if it's closed this waits for you to open it (Space).
-- Returns 'filled' (it went in), 'waiting' (it goes in when you open the chat line) or
-- 'kept' (you'd started typing something, so it was left alone).
-- `link_name` marks a link code for that friend.
local function fill_chat(text, link_name)
    if (chat_is_open()) then
        fl.prefill = nil;
        if (has_draft(text)) then return 'kept'; end
        AshitaCore:GetChatManager():SetInputText(text);
        return 'filled';
    end
    fl.prefill = { text = text, name = link_name, t = os.time(), open_frames = 0 };
    return 'waiting';
end

local function left_alone(text, link_name)
    if (link_name ~= nil) then
        say(('Your chat line already had text in it, so I left it alone. To send the code, type: %s'):format(text));
    else
        say(('Your chat line already had text in it, so I left it alone. Type: %s'):format(text));
    end
end

-- Called every frame while something is waiting to go in the chat line.
local function tick_prefill(now)
    local pf = fl.prefill;
    if (now - pf.t > 60) then fl.prefill = nil; return; end
    if (not chat_is_open()) then pf.open_frames = 0; return; end
    pf.open_frames = pf.open_frames + 1;
    if (pf.open_frames < 3) then return; end -- let the game finish opening the line first
    fl.prefill = nil;
    if (has_draft(pf.text)) then return left_alone(pf.text, pf.name); end
    AshitaCore:GetChatManager():SetInputText(pf.text);
end

local function file_exists(path)
    local f = io.open(path, 'rb');
    if (f == nil) then return false; end
    f:close();
    return true;
end

-- Finds the .wav files in the addon's sounds folder (so players can add their own).
local function scan_sounds()
    local dir = addon.path .. '\\sounds';
    local found, seen = {}, {};
    local ok, list = pcall(function () return ashita.fs.get_directory(dir); end);
    if (ok and type(list) == 'table') then
        for _, entry in pairs(list) do
            local file = (type(entry) == 'string') and entry:match('([^\\/]+)$') or nil;
            local name = file and file:match('^(.+)%.[Ww][Aa][Vv]$');
            if (name ~= nil and not seen[name:lower()]) then
                seen[name:lower()] = true;
                table.insert(found, name);
            end
        end
    end
    if (#found == 0) then -- listing not available: look for the ones that ship with the addon
        for _, name in ipairs(SHIPPED_SOUNDS) do
            if (file_exists(dir .. '\\' .. name .. '.wav')) then table.insert(found, name); end
        end
    end
    table.sort(found, function (a, b) return a:lower() < b:lower(); end);
    fl.sounds, fl.sound_dir = found, dir;
end

-- The sound to play for a setting: that file if it's there, else Chime, else whatever exists.
local function resolve_sound(name)
    local want, fallback = tostring(name or ''):lower(), nil;
    for _, n in ipairs(fl.sounds) do
        if (n:lower() == want) then return n; end
        if (n:lower() == 'chime') then fallback = n; end
    end
    return fallback or fl.sounds[1];
end

local function current_server(cfg)
    local s = ((cfg.server ~= '' and cfg.server) or fl.server_detected or 'unknown'):lower();
    if (#s > 64 or not s:match('^[a-z0-9][a-z0-9.:%-]*$')) then s = 'unknown'; end
    return s;
end

local function ctx()
    local cfg = fl.store:relay();
    return { now = os.time(), cfg = cfg, me = fl.me, server = current_server(cfg), friends = fl.store:names(), store = fl.store,
        status_msg = fl.status_msg };
end

-- Actions (shared by commands and the window) ------------------------------

local actions = {};

local ask_unblacklist; -- defined below, with the blocking actions

function actions.add(raw)
    local name = util.norm_name(raw);
    if (name == nil) then return bad('Character names are 3 to 15 letters: ' .. tostring(raw)); end
    local ok, me = pcall(tracker.me);
    if (ok and me.logged_in and name == me.name) then return bad("That's you!"); end
    local was_blocked = fl.store:is_blocked(name);
    if (fl.store:add(name, os.time())) then
        good(('Added %s.%s'):format(name, was_blocked and ' This also unblocks them.' or ''));
        if (was_blocked) then
            fl.store:cancel_unlink(name);
            ask_unblacklist(name);
        end
        fl.relay:poke(os.time());
        local offer = fl.offers[name];
        if (offer ~= nil) then
            fl.offers[name] = nil;
            actions.confirm(name, offer.code);
        end
    else
        say(('%s is already on your list.'):format(name));
    end
end

function actions.remove(raw)
    local name = util.norm_name(raw);
    if (name ~= nil and fl.store:remove(name)) then
        good(('Removed %s.'):format(name));
        fl.relay:poke(os.time());
    else
        bad(('%s is not on your list.'):format(tostring(raw)));
    end
end

-- Ignore a link offer for now (they can send another).
function actions.dismiss(name)
    fl.offers[name] = nil;
end

function actions.block(raw)
    local name = util.norm_name(raw);
    if (name == nil) then return bad('Character names are 3 to 15 letters: ' .. tostring(raw)); end
    if (fl.me.logged_in and name == fl.me.name) then return bad("That's you!"); end
    fl.offers[name] = nil;
    -- No link codes either way: forget any code you were about to send them.
    fl.relay:drop(name);
    if (fl.prefill ~= nil and fl.prefill.name == name) then fl.prefill = nil; end
    local was_friend = fl.store:block(name, os.time());
    -- Cut the live-status link too, so it can't come back without a new tell. Each of your
    -- characters' sign-ups does this the next time it's on with live status.
    fl.store:queue_unlink(name);
    fl.relay.unlink_check = true;
    fl.relay:poke(os.time());
    fl.blist_prompts[name] = 'add';
    good(('Blocked %s.%s Their link codes will be ignored, and any live-status link with them is removed. /fl unblock %s undoes the block.'):format(
        name, was_friend and ' Removed from your list.' or '', name));
    say(('Also add %s to your game blacklist? Click Add to blacklist at the top of /fl, or type /blist add %s.'):format(name, name));
end

-- The questions after you block or unblock someone, about the game's own blacklist.
-- (It hides their chat and actions in game; the addon's block doesn't.)
function actions.blacklist_add(name)
    fl.blist_prompts[name] = nil;
    AshitaCore:GetChatManager():QueueCommand(1, '/blacklist add ' .. name);
    say(('Sent /blacklist add %s.'):format(name));
end

function actions.blacklist_remove(name)
    fl.blist_prompts[name] = nil;
    AshitaCore:GetChatManager():QueueCommand(1, '/blacklist delete ' .. name);
    say(('Sent /blacklist delete %s.'):format(name));
end

function actions.blacklist_skip(name)
    fl.blist_prompts[name] = nil;
end

-- After an unblock: offer to take them off the game blacklist too. If you never answered
-- the question from blocking them, you didn't add them, so there's nothing to ask.
ask_unblacklist = function (name)
    if (fl.blist_prompts[name] == 'add') then
        fl.blist_prompts[name] = nil;
        return;
    end
    fl.blist_prompts[name] = 'remove';
    say(('If %s is on your game blacklist, click Remove from blacklist at the top of /fl, or type /blist delete %s.'):format(name, name));
end

function actions.unblock(raw)
    local name = util.norm_name(raw);
    if (name ~= nil and fl.store:unblock(name)) then
        fl.store:cancel_unlink(name);
        good(('Unblocked %s.'):format(name));
        ask_unblacklist(name);
    else
        bad(('%s is not blocked.'):format(tostring(raw)));
    end
end

function actions.note(raw, text)
    local name = util.norm_name(raw);
    local result = name and fl.store:set_note(name, text);
    if (result == false or result == nil and not fl.store:is_friend(name)) then
        return bad(('%s is not on your list.'):format(name or tostring(raw)));
    end
    if (result) then good(('Note saved for %s: %s'):format(name, result)); else good(('Note cleared for %s.'):format(name)); end
end

function actions.pin(raw, value)
    local name = util.norm_name(raw);
    if (name == nil or not fl.store:set_pinned(name, value)) then
        return bad(('%s is not on your list.'):format(name or tostring(raw)));
    end
    good(value and ('Pinned %s to the top.'):format(name) or ('Unpinned %s.'):format(name));
end

local RESERVED_GROUP = 'Other'; -- the list's section for friends without a group

local function reserved(group)
    local g = util.clean_group(group);
    if (g ~= nil and g:lower() == RESERVED_GROUP:lower()) then
        bad('"Other" is where friends without a group go. Pick another name.');
        return true;
    end
    return false;
end

function actions.create_group(raw)
    if (util.clean_group(raw) == nil) then return bad('Usage: /fl groups add <name>'); end
    if (reserved(raw)) then return; end
    local g, created = fl.store:create_group(raw);
    if (created) then
        good(('Created the group %s. Right-click a name and choose Group to add people.'):format(g));
    else
        say(('You already have a group called %s.'):format(g));
    end
end

function actions.delete_group(raw)
    local g, moved = fl.store:delete_group(raw);
    if (g == nil) then return bad(('You have no group called %s.'):format(tostring(raw))); end
    fl.store.data.ui.collapsed[g] = nil;
    good(('Deleted the group %s.%s'):format(g, moved > 0 and (' %d moved to Other.'):format(moved) or ''));
end

function actions.rename_group(old, raw)
    if (util.clean_group(raw) == nil) then return bad('A group name needs at least one letter or number.'); end
    if (reserved(raw)) then return; end
    local new, was = fl.store:rename_group(old, raw);
    if (new == nil) then return bad(('You have no group called %s.'):format(tostring(old))); end
    local collapsed = fl.store.data.ui.collapsed;
    if (collapsed[was] and was ~= new) then collapsed[new], collapsed[was] = true, nil; end
    good(('Renamed %s to %s.'):format(was, new));
end

function actions.group(raw, group)
    if (reserved(group)) then return; end
    local name = util.norm_name(raw);
    local before = name and fl.store:entry(name) and fl.store:entry(name).group;
    local result = name and fl.store:set_group(name, group);
    if (result == false or (result == nil and not fl.store:is_friend(name))) then
        return bad(('%s is not on your list.'):format(name or tostring(raw)));
    end
    if (result) then
        good(('Moved %s to %s.'):format(name, result));
    elseif (before) then
        good(('Removed %s from %s.'):format(name, before));
    else
        say(('%s is not in a group.'):format(name));
    end
end

-- Folds or unfolds a group's section in the list (remembered).
function actions.toggle_group(group)
    local c = fl.store.data.ui.collapsed;
    c[group] = (not c[group]) or nil;
    fl.store:mark(true);
end

-- Your status message: friends who share live status see it next to your name.
-- It lasts until you change it or log out.
-- Appear offline. It shows as the Invisible status, so going invisible replaces any status message.
function actions.set_hidden(v)
    fl.store.data.relay.hidden = v == true;
    fl.store:mark(true);
    if (v) then fl.status_msg, fl.status_owner = nil, nil; end
    fl.relay:poke(os.time());
end

function actions.set_status(text)
    if (tostring(text or ''):gsub('%s', ''):lower() == 'invisible') then
        actions.set_hidden(true);
        return good('Status set: Invisible. You appear offline to friends until you change it, even after you log out.');
    end
    if (not fl.me.logged_in) then return bad('Log in first.'); end
    local msg = util.clean_status(text);
    if (msg == nil) then return actions.clear_status(); end
    local was_hidden = fl.store:relay().hidden;
    if (was_hidden) then actions.set_hidden(false); end
    fl.status_msg, fl.status_owner = msg, fl.me.name;
    fl.relay:poke(os.time());
    good(('Status set: %s.%s Friends who share live status see it until you change it or log out.'):format(
        msg, was_hidden and ' You appear online again.' or ''));
end

function actions.clear_status()
    if (fl.store:relay().hidden) then
        actions.set_hidden(false);
        return good('Status cleared. You appear online again.');
    end
    if (fl.status_msg == nil) then return say('You have no status set.'); end
    fl.status_msg, fl.status_owner = nil, nil;
    fl.relay:poke(os.time());
    good('Status cleared.');
end

function actions.play_sound(name)
    local n = resolve_sound(name);
    if (n == nil) then return false; end
    pcall(function () ashita.misc.play_sound(fl.sound_dir .. '\\' .. n .. '.wav'); end);
    return true;
end

function actions.set_sound(raw)
    local want = tostring(raw or ''):lower();
    for _, n in ipairs(fl.sounds) do
        if (n:lower() == want) then
            actions.set('sound_file', n);
            actions.play_sound(n);
            return good(('Online sound: %s.'):format(n));
        end
    end
    bad(('No sound called %s. Sounds: %s'):format(tostring(raw), table.concat(fl.sounds, ', ')));
end

function actions.rescan_sounds() scan_sounds(); end

-- Reports a link code that arrived in a tell from `name`.
function actions.confirm(name, code)
    fl.relay:confirm(ctx(), name, code, function (body, err, ecode)
        if (body ~= nil) then
            good(('Linked with %s. You\'ll see each other live in a moment.'):format(name));
        elseif (ecode == 'code_expired' or ecode == 'bad_code') then
            bad(('Could not link with %s: %s Click Verify next to their name to send them a new code.'):format(name, tostring(err)));
        else
            bad(('Could not link with %s: %s'):format(name, tostring(err)));
        end
    end);
end

-- Gets a one-time code from the relay and puts "/tell <name> [friends] verify CODE"
-- in your chat line. You press Enter to send it; nothing is sent for you.
function actions.verify(raw)
    local name = util.norm_name(raw);
    if (name == nil) then return bad('Character names are 3 to 15 letters: ' .. tostring(raw)); end
    if (fl.me.logged_in and name == fl.me.name) then return bad("That's you!"); end
    if (fl.store:is_blocked(name)) then return bad(('%s is blocked, so no link codes. /fl unblock %s first.'):format(name, name)); end
    if (not fl.store:is_friend(name)) then actions.add(name); end
    if (not fl.store:is_friend(name)) then return; end
    local function offer(code)
        local line = ('/tell %s %s'):format(name, util.verify_message(code));
        local result = fill_chat(line, name);
        if (result == 'filled') then
            good(('Press Enter to send %s your link code (it only works while they\'re online): %s'):format(name, line));
        elseif (result == 'waiting') then
            good(('Press Space to open your chat line and your link code for %s goes in. Then press Enter. Or type: %s'):format(name, line));
        else
            left_alone(line, name);
        end
    end
    local code = fl.relay:ready_code(name, os.time());
    if (code ~= nil) then return offer(code); end -- still good: don't use up a new one
    fl.relay:request_code(ctx(), name, function (body, err)
        if (body == nil) then return bad('Could not get a link code: ' .. tostring(err)); end
        if (fl.store:is_blocked(name)) then return fl.relay:drop(name); end -- blocked while the code was on its way
        offer(body.code);
    end);
end

function actions.search(name)
    local e = fl.store:entry(name);
    if (e ~= nil) then e.searched = os.time(); fl.store:mark(); end
    AshitaCore:GetChatManager():QueueCommand(1, '/sea all ' .. name);
end

function actions.tell(name)
    local line = '/tell ' .. name .. ' ';
    local result = fill_chat(line);
    if (result == 'waiting') then
        say(('Press Space to open your chat line and write to %s.'):format(name));
    elseif (result == 'kept') then
        left_alone(line);
    end
end

function actions.set(key, value)
    fl.store.data.relay[key] = value;
    fl.store:mark(true);
    fl.relay:poke(os.time());
end

-- Overlay options: 'scale' (0.7 to 1.5, in 5% steps), 'style' ('full', 'names', 'row'), 'seen' (true/false).
function actions.set_overlay(key, value)
    local u = fl.store.data.ui;
    if (key == 'scale') then
        value = math.max(0.7, math.min(1.5, tonumber(value) or 1.0));
        u.overlay_scale = math.floor(value * 20 + 0.5) / 20;
        value = u.overlay_scale;
    elseif (key == 'style') then
        u.overlay_style = (value == 'names' or value == 'row') and value or 'full';
        value = u.overlay_style;
    elseif (key == 'seen') then
        u.overlay_seen = value == true;
        value = u.overlay_seen;
    end
    fl.store:mark(true);
    return value;
end

function actions.set_ui(key, value)
    fl.store.data.ui[key] = value;
    fl.store:mark(true);
end

function actions.set_enabled(value)
    fl.store.data.relay.enabled = value;
    fl.store:mark(true);
    fl.relay:retry();
    if (value and fl.store:relay().url == '') then
        bad('Set your relay address first: /fl relay url <address>');
    end
end

function actions.retry()
    fl.relay:retry();
    say(fl.relay.cooldown and 'Retry queued until the relay cooldown ends.' or 'Retrying the relay now.');
end

function actions.save_relay(url, key, server)
    local r = fl.store.data.relay;
    url = (url or ''):gsub('^%s+', ''):gsub('%s+$', '');
    if (url ~= '' and util.clean_url(url) == nil) then return bad('That relay address does not look like https://...'); end
    r.url = (url ~= '' and util.clean_url(url)) or '';
    r.key = (key or ''):gsub('^%s+', ''):gsub('%s+$', '');
    r.server = (server or ''):gsub('^%s+', ''):gsub('%s+$', ''):lower();
    fl.store:mark(true);
    fl.relay:retry();
    good('Relay settings saved.');
end

local function zone_name(id) return tracker.zone_name(id); end

-- Chat notifications from the relay.
local function notify(kind, name, info)
    local cfg = fl.store:relay();
    if (kind == 'online') then
        if (not fl.store:is_friend(name)) then return; end
        if (cfg.notify_pinned_only and not fl.store:entry(name).pinned) then return; end
        if (cfg.notify) then
            local where = (info and zone_name(info.zone)) and (' in ' .. zone_name(info.zone)) or '';
            local msg = (info and info.msg) and (' (' .. info.msg .. ')') or '';
            good(('%s is online%s%s.'):format(name, where, msg));
        end
        local clock = socket.gettime();
        if (cfg.sound and clock - fl.last_sound >= 3) then -- one sound per batch of friends
            fl.last_sound = clock;
            actions.play_sound(cfg.sound_file);
        end
    elseif (kind == 'summary') then
        if (not cfg.notify_summary) then return; end
        if (#info.online == 0) then return say('None of your linked friends are online right now.'); end
        local parts = {};
        for _, f in ipairs(info.online) do
            local z = zone_name(f.zone);
            table.insert(parts, z and ('%s (%s)'):format(f.name, z) or f.name);
        end
        good('Friends online: ' .. table.concat(parts, ', ') .. '.');
    elseif (kind == 'linked') then
        good(('%s confirmed your link code. You\'ll see each other live once you\'ve both added each other.'):format(name));
    elseif (kind == 'update') then
        say(('A newer version of the friends addon is out (%s, you have %s).%s'):format(
            name, addon.version, (info and info.url) and (' Get it at ' .. info.url) or ''));
    elseif (kind == 'capped') then
        say(('Your list has %d names, more than the relay takes. Live status covers %d of them: linked friends first, then pinned ones.'):format(
            info.total, info.sent));
    end
end

-- A tell like "[friends] verify 7K2M9Q" arrived from `name`.
local function on_verify_tell(name, code)
    if (name == nil or name == fl.me.name or fl.store:is_blocked(name)) then return; end
    local cfg = fl.store:relay();
    if (not cfg.enabled or cfg.url == '') then
        if (cfg.url ~= '' and not fl.hinted[name]) then
            fl.hinted[name] = true;
            say(('%s sent you a link code for live status, but yours is off. Turn it on with /fl relay on, then ask them to send it again.'):format(name));
        end
        return;
    end
    if (fl.store:is_friend(name)) then return actions.confirm(name, code); end
    fl.offers[name] = { code = code, t = os.time() };
    if (cfg.notify_links) then
        say(('%s wants to share live status with you. Click Add back in /fl, or type /fl add %s.'):format(name, name));
    end
end

-- Commands -------------------------------------------------------------------

local function on_off(v)
    if (v == 'on' or v == 'true' or v == '1' or v == 'yes') then return true; end
    if (v == 'off' or v == 'false' or v == '0' or v == 'no') then return false; end
    return nil;
end

local function print_help()
    local lines = {
        { '/fl', 'Show or hide the friends window.' },
        { '/fl add <name> [name...]', 'Add friends.' },
        { '/fl remove <name>', 'Remove a friend.' },
        { '/fl list', 'Print your list with status.' },
        { '/fl sea <name>', 'Search for a friend (/sea all).' },
        { '/fl verify <name>', 'Put a /tell with a one-time link code in your chat line.' },
        { '/fl block <name>', 'Remove someone and ignore their link codes.' },
        { '/fl unblock <name>', 'Undo a block. /fl blocked lists them.' },
        { '/fl status <text | invisible | off>', 'A short status friends see, like LFG or AFK (clears when you log out). Invisible appears offline.' },
        { '/fl note <name> [text]', 'Set a note for a friend (no text clears it).' },
        { '/fl pin <name>', 'Keep a friend at the top of the list. /fl unpin undoes it.' },
        { '/fl group <name> [group]', 'Put a friend in a group (no group takes them out).' },
        { '/fl groups [add | delete | rename]', 'List your groups, or add, delete or rename one.' },
        { '/fl diagnose', 'Print a troubleshooting summary without names, addresses or keys.' },
        { '/fl overlay [min]', 'Show or hide the small overlay of online friends. "min" folds it to one line.' },
        { '/fl overlay size <70-150> | style <full | names | row> | seen <on | off>', 'Overlay text size, how compact it is, and whether friends seen recently show. Or right-click the overlay.' },
        { '/fl color <name>', 'Window color: navy, midnight, crimson, forest, bronze, violet, teal, slate, custom.' },
        { '/fl sound [name | on | off]', 'List the online sounds, pick one, or turn the sound on or off.' },
        { '/fl notify online | links | summary | sound | pinned on | off', 'Alerts: friends coming online, link codes, login summary, sound, pinned friends only.' },
        { '/fl relay', 'Show live-status (relay) settings and state.' },
        { '/fl relay on | off', 'Turn live status on or off.' },
        { '/fl relay url <address>', 'Set your relay address.' },
        { '/fl relay key <key | none>', 'Set the relay key, if your relay uses one.' },
        { '/fl relay server <name | auto>', 'Override the detected game server.' },
        { '/fl relay share zone | job | times on | off', 'Choose what you share (times: how long you have been on, when you were last on).' },
        { '/fl hide on | off', 'Appear offline to friends (the same as the Invisible status).' },
        { '/fl relay retry', 'Try again after fixing a relay problem.' },
        { '/fl relay forget', 'Delete this character from the relay and turn live status off.' },
        { '/fl admin key <key>', 'Relay owner only: set your admin key.' },
        { '/fl admin purge <name>', "Relay owner only: delete a character's relay data." },
        { '/fl admin info', 'Relay owner only: install, character and online counts.' },
    };
    for _, l in ipairs(lines) do
        print(chat.header(addon.name):append(chat.success(l[1])):append(' - '):append(chat.color1(6, l[2])));
    end
end

local function print_list()
    local now = os.time();
    local names = fl.store:names();
    if (#names == 0) then return say('Your list is empty. /fl add <name>'); end
    local rows = {};
    for _, name in ipairs(names) do
        local e = fl.store:entry(name);
        table.insert(rows, { name = name, pinned = e.pinned, status = util.status_for(fl.relay.statuses[name], e.seen, tracker.nearby[name], now, fl.me.zone) });
    end
    util.sort_rows(rows);
    for _, row in ipairs(rows) do
        local st = row.status;
        local parts = { st.kind };
        if (st.since ~= nil) then table.insert(parts, 'for ' .. util.duration(now - st.since)); end
        if (st.t ~= nil and st.t > 0) then table.insert(parts, util.ago(st.t, now)); end
        if (zone_name(st.zone)) then table.insert(parts, zone_name(st.zone)); end
        local job = util.job_string(st.job, st.lvl, st.sjob, st.slvl);
        if (job ~= '') then table.insert(parts, job); end
        if (st.unshared) then table.insert(parts, 'not sharing with you'); end
        if (st.msg ~= nil) then table.insert(parts, '"' .. st.msg .. '"'); end
        local e2 = fl.store:entry(row.name);
        local tags = {};
        if (e2.pinned) then table.insert(tags, 'pinned'); end
        if (e2.group) then table.insert(tags, e2.group); end
        local extra = (#tags > 0 and (' [' .. table.concat(tags, ', ') .. ']') or '') .. (e2.note and (' (' .. e2.note .. ')') or '');
        say(('%s - %s%s'):format(row.name, table.concat(parts, ', '), extra));
    end
end

-- Only fixed labels and local counters: relay replies and error strings may contain private data.
local function diagnose()
    local r, cfg = fl.relay, fl.store:relay();
    local age = r.last_ok > 0 and util.ago(r.last_ok, os.time()) or 'never';
    local transport = cfg.url == '' and 'unset' or (cfg.url:match('^https://') and 'HTTPS' or 'HTTP');
    say(('Friends %s | live: %s | state: %s | last sync: %s'):format(
        addon.version, cfg.enabled and 'on' or 'off', r.stale and 'stale' or r.state, age));
    say(('Transport: %s | CA bundle: %s | sync failures: %d | save: %s'):format(
        transport, r.opts.cafile and 'present' or 'missing', r.failures,
        fl.store.save_error and 'failed' or (fl.store.dirty and 'pending' or 'ok')));
    for i, s in ipairs(r.history) do
        say(('Sync %d (%ds ago) | gap %s | online %d/%d sharing | under 1m %d/%d timed | newest drop last seen %s'):format(
            i, math.max(0, os.time() - s.at), s.gap and (s.gap .. 's') or '-',
            s.online, s.shared, s.recent, s.timed, s.youngest and (s.youngest .. 's ago at sync') or '-'));
    end
    if (r.last_zone_gap) then
        say(('Last incomplete character read during zoning: %ds ago (offline report suppressed).'):format(
            math.max(0, os.time() - r.last_zone_gap)));
    end
    local offline = r.last_offline;
    if (offline) then
        say(('Last offline report: %ds ago | %s | %s | zoning: %s'):format(
            math.max(0, os.time() - offline.at), offline.reason, offline.result, offline.zoning and 'yes' or 'no'));
    end
    local s = r.history[1];
    if (s and s.peak_ms) then
        say(('Last sync (ms) | HTTP peak %.2f | DNS %.2f | TLS setup %.2f (%s) | parse/apply %.2f'):format(
            s.peak_ms, s.dns_ms, s.tls_ms, s.reused_tls == nil and '-' or (s.reused_tls and 'reused' or 'new'), s.apply_ms));
    elseif (s) then
        say(('Last sync (ms) | parse/apply %.2f'):format(s.apply_ms));
    end
end

local function print_relay()
    local c = ctx();
    local cfg = c.cfg;
    say(('Live status: %s | relay: %s | key: %s | server: %s'):format(
        cfg.enabled and 'on' or 'off', cfg.url ~= '' and cfg.url or '(not set)',
        cfg.key ~= '' and 'set' or 'none', c.server));
    say(('Sharing: zone %s, job %s, online times %s%s'):format(cfg.share_zone and 'on' or 'off', cfg.share_job and 'on' or 'off',
        cfg.share_times and 'on' or 'off', cfg.hidden and ' (appearing offline)' or ''));
    if (cfg.hidden) then say('Your status: Invisible'); elseif (fl.status_msg) then say('Your status: ' .. fl.status_msg); end
    say(('Alerts: friends online %s, link codes %s, login summary %s, sound %s'):format(cfg.notify and 'on' or 'off',
        cfg.notify_links and 'on' or 'off', cfg.notify_summary and 'on' or 'off', cfg.sound and 'on' or 'off'));
    if (fl.relay.message) then say('State: ' .. fl.relay:status_message(c.now)); end
    if (fl.relay.stale) then say("The relay hasn't answered for a while, so friends show their last known status."); end
    if (fl.relay.capped) then say(('Live status covers %d of your %d friends (linked and pinned ones first).'):format(fl.relay.capped.sent, fl.relay.capped.total)); end
    if (fl.relay.update) then say(('Update available: %s (you have %s)'):format(fl.relay.update.latest, addon.version)); end
end

local NOTIFY = {
    online  = { key = 'notify',         label = 'Alerts for friends coming online' },
    links   = { key = 'notify_links',   label = 'Alerts for link codes' },
    summary = { key = 'notify_summary', label = 'Login summary' },
    sound   = { key = 'sound',          label = 'Online sound' },
    pinned  = { key = 'notify_pinned_only', label = 'Online alerts only for pinned friends' },
};

local function notify_command(what, value)
    local v = on_off((value or ''):lower());
    local n = NOTIFY[(what or ''):lower()];
    if (n == nil or v == nil) then return bad('Usage: /fl notify online|links|summary|sound|pinned on|off'); end
    actions.set(n.key, v);
    good(('%s: %s'):format(n.label, v and 'on' or 'off'));
end

local function relay_command(args)
    local sub = (args[3] or ''):lower();
    local r = fl.store.data.relay;
    if (sub == '' or sub == 'status') then return print_relay(); end
    if (on_off(sub) ~= nil) then return actions.set_enabled(on_off(sub)); end
    if (sub == 'url') then
        local url = util.clean_url(args[4] or '');
        if (url == nil) then return bad('Usage: /fl relay url https://your-relay.example.workers.dev'); end
        r.url = url;
        fl.store:mark(true);
        fl.relay:retry();
        return good('Relay address set.');
    end
    if (sub == 'key') then
        r.key = ((args[4] or ''):lower() == 'none') and '' or (args[4] or '');
        fl.store:mark(true);
        fl.relay:retry();
        return good(r.key == '' and 'Relay key cleared.' or 'Relay key set.');
    end
    if (sub == 'server') then
        local s = (args[4] or ''):lower();
        r.server = (s == 'auto') and '' or s;
        fl.store:mark(true);
        fl.relay:retry();
        return good('Game server: ' .. current_server(fl.store:relay()));
    end
    if (sub == 'share') then
        local what, v = (args[4] or ''):lower(), on_off((args[5] or ''):lower());
        local keys = { zone = 'share_zone', job = 'share_job', times = 'share_times' };
        if (keys[what] == nil or v == nil) then return bad('Usage: /fl relay share zone|job|times on|off'); end
        actions.set(keys[what], v);
        return good(('Sharing %s: %s'):format(what, v and 'on' or 'off'));
    end
    if (sub == 'notify') then
        if (args[5] ~= nil) then return notify_command(args[4], args[5]); end
        return notify_command('online', args[4]);
    end
    if (sub == 'hide') then
        local v = on_off((args[4] or ''):lower());
        if (v == nil) then return bad('Usage: /fl hide on|off'); end
        actions.set_hidden(v);
        return good(v and 'You now appear offline (status: Invisible).' or 'You now appear online.');
    end
    if (sub == 'retry') then return actions.retry(); end
    if (sub == 'forget') then
        return fl.relay:forget(ctx(), function (body, err)
            if (body == nil) then return bad('Could not remove you from the relay: ' .. tostring(err)); end
            r.enabled = false;
            fl.store:mark(true);
            good('Removed this character from the relay and turned live status off.');
        end);
    end
    bad('Unknown relay command. /fl help');
end

local function admin_command(args)
    local sub = (args[3] or ''):lower();
    if (sub == 'key') then
        fl.store.data.relay.admin_key = args[4] or '';
        fl.store:mark(true);
        return good('Admin key saved.');
    end
    if (sub == 'purge' or sub == 'release') then
        local name = util.norm_name(args[4]);
        if (name == nil) then return bad('Usage: /fl admin purge <name>'); end
        return fl.relay:admin(ctx(), 'purge', name, function (body, err)
            if (body == nil) then return bad('Purge failed: ' .. tostring(err)); end
            good(('Deleted %d relay install(s) for %s.'):format(body.purged or 0, name));
        end);
    end
    if (sub == 'info') then
        return fl.relay:admin(ctx(), 'info', nil, function (body, err)
            if (body == nil) then return bad('Info failed: ' .. tostring(err)); end
            say(('Relay (%s): %d installs, %d characters, %d online, %d links.'):format(
                current_server(fl.store:relay()), body.installs or 0, body.characters or 0, body.online or 0, body.links or 0));
        end);
    end
    bad('Usage: /fl admin key <key> | purge <name> | info');
end

local OVERLAY_STYLES = { full = 'Full', names = 'Names only', row = 'Names in a row' };

local function overlay_command(args)
    local what = (args[3] or ''):lower();
    local u = fl.store.data.ui;
    if (what == 'min') then
        local v = not u.overlay_min;
        actions.set_ui('overlay_min', v);
        if (v and not u.overlay) then actions.set_ui('overlay', true); end
        return good(v and 'Overlay minimized to one line.' or 'Overlay expanded.');
    end
    if (what == 'size') then
        local pct = tonumber((args[4] or ''):match('^(%d+)%%?$'));
        if (pct == nil) then
            return say(('Overlay size: %d%%. /fl overlay size <70-150>'):format(math.floor(u.overlay_scale * 100 + 0.5)));
        end
        local v = actions.set_overlay('scale', pct / 100);
        return good(('Overlay size: %d%%.'):format(math.floor(v * 100 + 0.5)));
    end
    if (what == 'style') then
        local style = (args[4] or ''):lower();
        if (OVERLAY_STYLES[style] == nil) then
            return say(('Overlay style: %s. /fl overlay style full | names | row'):format(OVERLAY_STYLES[u.overlay_style] or 'Full'));
        end
        actions.set_overlay('style', style);
        return good(('Overlay style: %s.'):format(OVERLAY_STYLES[style]));
    end
    if (what == 'seen') then
        local v = on_off((args[4] or ''):lower());
        if (v == nil) then return bad('Usage: /fl overlay seen on | off'); end
        actions.set_overlay('seen', v);
        return good(v and 'The overlay shows friends seen in the last 10 minutes too.' or 'The overlay shows only friends who are confirmed online.');
    end
    local v = on_off(what);
    if (v == nil) then v = not u.overlay; end
    actions.set_ui('overlay', v);
    good(v and 'Overlay on: your online friends show in a small box. Right-click it for options.' or 'Overlay off.');
end

ashita.events.register('command', 'fl_command', function (e)
    local args = util.args(e.command);
    if (#args == 0) then return; end
    local cmd = args[1]:lower();
    if (cmd == '/tell' or cmd == '/t') then
        -- You sending a link code (never blocked or changed): watch for your friend to confirm it.
        local name, code = util.norm_name(args[2]), util.parse_verify(e.command);
        if (name ~= nil and code ~= nil and fl.relay ~= nil and fl.relay:mark_sent(name, code, os.time())) then
            fl.prefill = nil;
        end
        return;
    end
    if (cmd ~= '/fl' and cmd ~= '/friends') then return; end
    e.blocked = true;

    local sub = (args[2] or ''):lower();
    if (sub == '') then
        fl.window[1] = not fl.window[1];
        fl.store.data.ui.visible = fl.window[1];
        fl.store:mark(true);
    elseif (sub == 'help') then print_help();
    elseif (sub == 'add') then
        if (#args < 3) then return bad('Usage: /fl add <name> [name...]'); end
        for i = 3, #args do actions.add(args[i]); end
    elseif (sub == 'remove' or sub == 'rm' or sub == 'del') then
        if (#args < 3) then return bad('Usage: /fl remove <name>'); end
        actions.remove(args[3]);
    elseif (sub == 'diagnose') then diagnose();
    elseif (sub == 'list') then print_list();
    elseif (sub == 'sea' or sub == 'search') then
        local name = util.norm_name(args[3]);
        if (name == nil) then return bad('Usage: /fl sea <name>'); end
        actions.search(name);
    elseif (sub == 'tell') then
        local name = util.norm_name(args[3]);
        if (name ~= nil) then actions.tell(name); end
    elseif (sub == 'verify' or sub == 'link') then
        if (#args < 3) then return bad('Usage: /fl verify <name>'); end
        actions.verify(args[3]);
    elseif (sub == 'block') then
        if (#args < 3) then return bad('Usage: /fl block <name>'); end
        actions.block(args[3]);
    elseif (sub == 'unblock') then
        if (#args < 3) then return bad('Usage: /fl unblock <name>'); end
        actions.unblock(args[3]);
    elseif (sub == 'blocked') then
        local names = fl.store:blocked_names();
        say(#names == 0 and 'Nobody is blocked.' or ('Blocked: ' .. table.concat(names, ', ')));
    elseif (sub == 'notify') then notify_command(args[3], args[4]);
    elseif (sub == 'note') then
        if (#args < 3) then return bad('Usage: /fl note <name> [text]'); end
        actions.note(args[3], table.concat(args, ' ', 4));
    elseif (sub == 'status') then
        local rest = table.concat(args, ' ', 3);
        local word = rest:lower();
        if (rest == '') then
            if (fl.store:relay().hidden) then return say('Your status: Invisible (you appear offline). /fl status off clears it.'); end
            return say(fl.status_msg and ('Your status: %s. /fl status off clears it.'):format(fl.status_msg)
                or 'No status set. /fl status <text> sets one, like /fl status LFG Kuftal.');
        end
        if (word == 'off' or word == 'clear' or word == 'none') then return actions.clear_status(); end
        actions.set_status(rest);
    elseif (sub == 'group') then
        if (#args < 3) then return bad('Usage: /fl group <name> [group]'); end
        actions.group(args[3], table.concat(args, ' ', 4));
    elseif (sub == 'groups') then
        local verb = (args[3] or ''):lower();
        if (verb == 'add' or verb == 'new' or verb == 'create') then return actions.create_group(table.concat(args, ' ', 4)); end
        if (verb == 'delete' or verb == 'remove' or verb == 'del') then return actions.delete_group(table.concat(args, ' ', 4)); end
        if (verb == 'rename') then
            if (#args < 5) then return bad('Usage: /fl groups rename "Old name" "New name"'); end
            return actions.rename_group(args[4], table.concat(args, ' ', 5));
        end
        local groups, counts = fl.store:groups();
        if (#groups == 0) then return say('No groups yet. /fl groups add <name> creates one.'); end
        local parts = {};
        for _, g in ipairs(groups) do
            table.insert(parts, counts[g] > 0 and ('%s (%d)'):format(g, counts[g]) or ('%s (empty)'):format(g));
        end
        say('Groups: ' .. table.concat(parts, ', '));
    elseif (sub == 'pin' or sub == 'unpin') then
        if (#args < 3) then return bad(('Usage: /fl %s <name>'):format(sub)); end
        actions.pin(args[3], sub == 'pin');
    elseif (sub == 'sound' or sub == 'sounds') then
        scan_sounds();
        if (on_off((args[3] or ''):lower()) ~= nil) then return notify_command('sound', args[3]); end
        if (args[3] ~= nil) then return actions.set_sound(args[3]); end
        if (#fl.sounds == 0) then return bad('No sounds found in the addon\'s sounds folder.'); end
        local cfg = fl.store:relay();
        say(('Sounds: %s (now: %s%s). /fl sound <name> picks one.'):format(table.concat(fl.sounds, ', '),
            tostring(resolve_sound(cfg.sound_file)), cfg.sound and '' or ', turned off'));
        actions.play_sound(cfg.sound_file);
    elseif (sub == 'color' or sub == 'colour') then
        local id = theme.find(args[3]);
        if (id == nil) then
            local names = {};
            for _, preset in ipairs(theme.presets) do table.insert(names, preset.id); end
            return bad('Usage: /fl color ' .. table.concat(names, '|') .. '|custom');
        end
        actions.set_ui('color', id);
        if (fl.store.data.ui.theme == 'plain') then actions.set_ui('theme', 'xi'); end
        good(('Window color: %s.%s'):format(theme.name(id), id == 'custom' and ' Pick the tint in Settings.' or ''));
    elseif (sub == 'overlay' or sub == 'mini') then
        overlay_command(args);
    elseif (sub == 'hide') then relay_command({ args[1], 'relay', 'hide', args[3] });
    elseif (sub == 'relay') then relay_command(args);
    elseif (sub == 'admin') then admin_command(args);
    else print_help(); end
end);

-- Game events ----------------------------------------------------------------

ashita.events.register('load', 'fl_load', function ()
    local dir = ('%s\\config\\addons\\%s'):fmt(AshitaCore:GetInstallPath(), addon.name);
    ashita.fs.create_directory(dir);
    fl.store = Store.new(dir .. '\\friends.json', addon.path .. '\\defaults.json');
    local cafile = addon.path .. '\\cacert.pem';
    fl.relay = Relay.new({ version = addon.version, cafile = file_exists(cafile) and cafile or nil, notify = notify });
    scan_sounds();
    local ok, cmd = pcall(function () return AshitaCore:GetConfigurationManager():GetString('boot', 'ashita.boot', 'command'); end);
    fl.server_detected = ok and util.parse_server(cmd) or nil;
    fl.window[1] = fl.store.data.ui.visible ~= false;
end);

ashita.events.register('unload', 'fl_unload', function ()
    if (fl.store == nil) then return; end
    pcall(function () fl.relay:shutdown(ctx()); end);
    fl.store.data.ui.visible = fl.window[1];
    fl.store:save();
end);

ashita.events.register('packet_in', 'fl_packet_in', function (e)
    if (e.id ~= 0x0017 or fl.store == nil) then return; end
    if (not fl.me.logged_in) then
        local ok, me = pcall(tracker.me); -- don't miss chat in the moment right after login
        if (not ok or not me.logged_in) then return; end
        fl.me = me;
    end
    local kind, _, sender, message = util.parse_chat(e.data);
    if (kind == 3) then -- a tell: maybe a link code
        local code = util.parse_verify(message);
        if (code ~= nil) then on_verify_tell(util.norm_name(sender), code); end
    end
    tracker.on_chat_packet(e.data, fl.store, fl.me, os.time());
end);

ashita.events.register('d3d_present', 'fl_present', function ()
    if (fl.store == nil) then return; end
    local clock = socket.gettime();
    local now = os.time();
    local resumed = fl.last_frame and clock - fl.last_frame >= 30;
    fl.last_frame = clock;

    if (clock >= fl.next_me) then
        fl.next_me = clock + 0.5;
        local ok, me = pcall(tracker.me, fl.me);
        fl.me = ok and me or { logged_in = false, uncertain = true };
        if (fl.me.logged_in or fl.me.zoning) then fl.logged_out_at = nil; elseif (fl.logged_out_at == nil) then fl.logged_out_at = now; end
        if (fl.status_msg ~= nil and ((fl.me.logged_in and fl.me.name ~= fl.status_owner)
                or (fl.logged_out_at ~= nil and now - fl.logged_out_at > 10))) then
            fl.status_msg, fl.status_owner = nil, nil; -- statuses last one session
        end
        if (fl.me.logged_in and not fl.me.zoning and fl.me.zone ~= fl.last_zone) then
            fl.last_zone = fl.me.zone;
            fl.relay:poke(now); -- tell friends where you went
        end
    end
    if (fl.me.logged_in and clock >= fl.next_scan) then
        fl.next_scan = clock + 2;
        pcall(tracker.scan, fl.store, fl.me, now);
    end

    local c = ctx();
    c.resumed = resumed;
    local ok, err = pcall(fl.relay.tick, fl.relay, c);
    if (not ok and fl.relay.message ~= tostring(err)) then
        fl.relay.state, fl.relay.message = 'error', tostring(err);
    end
    fl.store:tick(now);
    if (fl.store.save_error ~= fl.save_error_told) then
        -- Say so once per problem (the store keeps the old file and tries again).
        fl.save_error_told = fl.store.save_error;
        if (fl.save_error_told ~= nil) then
            bad(("Couldn't save your friends list (%s). Your last save is kept, and it'll try again in a minute."):format(fl.save_error_told));
        end
    end
    for name, offer in pairs(fl.offers) do
        if (now - offer.t > OFFER_TTL) then fl.offers[name] = nil; end
    end
    if (fl.prefill ~= nil) then tick_prefill(now); end

    -- Step aside during cutscenes, NPC conversations and zoning (unless turned off).
    local busy = fl.store.data.ui.hide_busy ~= false and (fl.me.zoning or (fl.me.logged_in and fl.me.event));
    if (not busy and (fl.window[1] or fl.store.data.ui.overlay)) then
        local groups, group_counts = fl.store:groups();
        local model = {
            store = fl.store, relay = fl.relay, cfg = c.cfg, me = fl.me, nearby = tracker.nearby,
            server = c.server, server_detected = fl.server_detected, window = fl.window,
            zone_name = zone_name, actions = actions, offers = fl.offers, blist_prompts = fl.blist_prompts, version = addon.version,
            chat_open = chat_is_open(), prefill_for = fl.prefill and fl.prefill.name or nil,
            sounds = fl.sounds, sound_name = resolve_sound(c.cfg.sound_file), groups = groups, group_counts = group_counts,
            status_msg = fl.status_msg,
        };
        local rok, rerr = pcall(ui.render, model, now);
        if (rok) then rok, rerr = pcall(ui.render_overlay, model, now); end
        if (not rok and fl.ui_error ~= tostring(rerr)) then
            fl.ui_error = tostring(rerr);
            bad('Window error: ' .. fl.ui_error);
        end
    end
end);
