--[[
* friends - the in-game window (ImGui).
*
* Two looks: "game style" (default, see fl_theme.lua) and "plain" ImGui.
--]]

local imgui = require('imgui');
local util = require('fl_util');
local theme = require('fl_theme');

-- Text box sizes in bytes. Limits are in characters (notes 100, statuses 40, groups 20), and a
-- character can take up to 4 bytes, so these fit the full length in any language.
local NOTE_BYTES, STATUS_BYTES, GROUP_BYTES = 401, 161, 81;

local ui = {
    add_buf = { '' },
    search_buf = { '' },
    filter = 'All', -- temporary view, never changes the saved list or overlay
    edit_note = nil,         -- whose note is being typed in the Note column
    edit_buf = { '' },
    edit_focus = false,
    edit_started = false,
    edit_t = 0,
    tint_buf = nil,          -- the custom color while the Settings tab is open
    group_buf = { '' },      -- the "new group" box in the right-click menu
    status_buf = { '' },     -- the custom status box
    new_group_buf = { '' },  -- Settings > Groups: the new group box
    renaming = nil,          -- the group being renamed in Settings
    rename_buf = { '' },
    rename_focus = false,
    rename_started = false,
    rename_t = 0,
    ask_seen = {},           -- question key -> when it first showed (it pulses for a few seconds)
    confirm_delete = nil,    -- Groups panel: the group whose Delete was clicked once
    confirm_t = 0,
    header_rename_for = nil, -- a group header's right-click menu: rename box
    header_rename_buf = { '' },
    overlay_open = { true },
    url_buf = { '' },
    key_buf = { '' },
    server_buf = { '' },
    settings_loaded = false,
};

-- The original plain-ImGui palette.
local PLAIN = {
    text    = { 1.00, 1.00, 1.00, 1.0 },
    dim     = { 0.62, 0.62, 0.62, 1.0 },
    label   = { 1.00, 1.00, 1.00, 1.0 },
    online  = { 0.45, 0.90, 0.45, 1.0 },
    nearby  = { 0.45, 0.90, 0.45, 1.0 },
    recent  = { 0.95, 0.85, 0.40, 1.0 },
    offline = { 0.62, 0.62, 0.62, 1.0 },
    pending = { 0.62, 0.62, 0.62, 1.0 },
    error   = { 1.00, 0.45, 0.45, 1.0 },
    request = { 0.55, 0.75, 1.00, 1.0 },
};

local C = PLAIN;    -- palette for the current frame
local styled = false;

local function text(color, s)
    if (styled) then theme.text(color, s); else imgui.TextColored(color, s); end
end

local function wrapped(color, s)
    imgui.PushStyleColor(ImGuiCol_Text, color);
    imgui.PushTextWrapPos();
    imgui.Text(s);
    imgui.PopTextWrapPos();
    imgui.PopStyleColor();
end

local function status_text(st, now)
    if (st.kind == 'online') then
        return st.since and ('Online for ' .. util.duration(now - st.since)) or 'Online', C.online;
    end
    if (st.kind == 'nearby') then return 'Nearby', C.nearby; end
    if (st.kind == 'seen') then
        local how = st.how and (' (' .. st.how .. ')') or '';
        return 'Seen ' .. util.ago(st.t, now) .. how, st.recent and C.recent or C.offline;
    end
    if (st.kind == 'offline') then
        return ((st.t or 0) > 0) and ('Offline, on ' .. util.ago(st.t, now)) or 'Offline', C.offline;
    end
    if (st.unshared) then return 'Not sharing with you', C.pending; end
    return 'No sightings yet', C.pending;
end

local function relay_on(m) return m.cfg.enabled and m.cfg.url ~= ''; end

local function start_note_edit(row, now)
    ui.edit_note, ui.edit_buf[1], ui.edit_focus, ui.edit_started, ui.edit_t = row.name, row.note or '', true, false, now;
end

-- The Note column: shows the note; click it to type one (Enter saves, clicking away cancels).
local function note_cell(m, row, now)
    if (ui.edit_note == row.name) then
        imgui.PushItemWidth(-1);
        if (ui.edit_focus) then
            imgui.SetKeyboardFocusHere();
            ui.edit_focus = false;
        end
        local entered = imgui.InputText('##edit_note', ui.edit_buf, NOTE_BYTES, ImGuiInputTextFlags_EnterReturnsTrue);
        local active = imgui.IsItemActive();
        imgui.PopItemWidth();
        if (entered) then
            ui.edit_note = nil;
            m.actions.note(row.name, ui.edit_buf[1]);
        elseif (active) then
            ui.edit_started = true;
        elseif (ui.edit_started or now - ui.edit_t > 3) then
            ui.edit_note = nil; -- clicked away or pressed Escape: the old note stays
        end
        return;
    end
    imgui.PushStyleColor(ImGuiCol_Text, C.dim);
    if (imgui.Selectable((row.note or '') .. '##note', false, 0, { 0, 0 })) then start_note_edit(row, now); end
    imgui.PopStyleColor();
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip(row.note and (row.note .. '\n(click to edit)') or 'Click to add a note');
    end
end

-- 'ready' (code in your chat line, not sent yet), 'sent' (waiting on them),
-- 'confirmed' (link done, refreshing), or nil (show the Verify button).
local function link_state(m, name, now)
    local p = m.relay.pending[name];
    if (p == nil) then return nil; end
    if (p.kind == 'ready') then return (now - p.t < 60) and 'ready' or nil; end
    if (p.kind == 'sent') then return (now - p.t < 180) and 'sent' or nil; end
    return p.kind;
end

local STATUS_PRESETS = { 'LFG', 'AFK', 'Busy' };

-- Your own status message: shown next to your name for friends who share live status.
local function status_control(m, overlay_limit)
    if (not overlay_limit and imgui.GetWindowSize() >= 580 and #(m.status_msg or '') < 28) then imgui.SameLine(); end
    local popup = overlay_limit and '##fl_ov_status_popup' or '##fl_status_popup';
    -- Invisible is Appear offline; it takes the place of a status message.
    local invisible = m.cfg.hidden == true;
    local current = invisible and 'Invisible' or m.status_msg;
    if (current ~= nil) then
        imgui.PushStyleColor(ImGuiCol_Text, invisible and C.pending or C.recent);
        local preview = overlay_limit and util.cut_chars(current, overlay_limit) or current;
        if (preview ~= current) then preview = preview .. '...'; end
        -- ImGui treats ## as the start of a hidden ID, even inside user text.
        local label = (overlay_limit and 'Me: ' or 'Your status: ') .. preview:gsub('##', '# #');
        local clicked = imgui.SmallButton(label .. '##fl_status_btn');
        imgui.PopStyleColor();
        if (clicked) then imgui.OpenPopup(popup); end
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip(preview ~= current and current or invisible and 'You appear offline to friends (you still see them). Click to change.'
                or 'Friends who share live status see this. Click to change.');
        end
        imgui.SameLine();
        if (imgui.SmallButton('x##fl_status_clear')) then m.actions.clear_status(); end
        if (imgui.IsItemHovered()) then imgui.SetTooltip(invisible and 'Appear online again' or 'Clear your status'); end
    elseif (imgui.SmallButton('Set status')) then
        imgui.OpenPopup(popup);
    elseif (imgui.IsItemHovered()) then
        imgui.SetTooltip('A short line friends see next to your name, like LFG or AFK. Or go Invisible.');
    end
    if (imgui.BeginPopup(popup)) then
        imgui.TextDisabled('Friends who share live status see it. It clears when you log out.');
        for i, preset in ipairs(STATUS_PRESETS) do
            if (i > 1) then imgui.SameLine(); end
            if (imgui.SmallButton(preset)) then
                m.actions.set_status(preset);
                imgui.CloseCurrentPopup();
            end
        end
        imgui.SameLine(0, 14);
        imgui.PushStyleColor(ImGuiCol_Text, C.pending);
        local go_invisible = imgui.SmallButton('Invisible');
        imgui.PopStyleColor();
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip('Appear offline to friends. You still see them. Stays on until you change it, even after you log out.');
        end
        if (go_invisible) then
            m.actions.set_status('Invisible');
            imgui.CloseCurrentPopup();
        end
        imgui.PushItemWidth(240);
        if (imgui.InputTextWithHint('##fl_status_text', 'Or type your own and press Enter', ui.status_buf, STATUS_BYTES, ImGuiInputTextFlags_EnterReturnsTrue)) then
            m.actions.set_status(ui.status_buf[1]);
            ui.status_buf[1] = '';
            imgui.CloseCurrentPopup();
        end
        imgui.PopItemWidth();
        imgui.EndPopup();
    end
end

local function relay_line(m, now)
    local r = m.relay;
    if (r.state == 'off') then
        imgui.TextDisabled('Live status is off. You still get last-seen and search.');
    elseif (r.stale) then
        text(C.recent, 'Live status stale | Last update: ' .. util.ago(r.last_ok, now));
        if (r.message) then wrapped(C.dim, r:status_message(now)); end
    elseif (r.state == 'ok') then
        text(C.online, ('Live status on, updated %s'):format(util.ago(r.last_ok, now)));
        status_control(m); -- shows "Invisible" while you appear offline
        if (r.capped ~= nil) then
            wrapped(C.recent, ('Live status covers %d of your %d friends (linked and pinned ones first).'):format(r.capped.sent, r.capped.total));
        end
    elseif (r.state == 'waiting' or r.state == 'connecting') then
        wrapped(C.recent, 'Live status: ' .. (r.message or 'connecting...'));
    else
        wrapped(C.error, 'Live status: ' .. (r:status_message(now) or 'error'));
    end
    if (r.update ~= nil) then
        text(C.recent, ('Update available: %s (you have %s)'):format(r.update.latest, m.version or '?'));
        if (r.update.url and imgui.IsItemHovered()) then imgui.SetTooltip('Get it at ' .. r.update.url); end
    end
end

local function sorted_keys(t)
    local out = {};
    for k in pairs(t) do table.insert(out, k); end
    table.sort(out);
    return out;
end

local function build_rows(m, now)
    -- The window and overlay share one model for this frame only.
    if (m.rows) then return m.rows; end
    local rows = {};
    local counts = { Online = 0, Recent = 0, Pinned = 0 };
    for _, name in ipairs(m.store:names()) do
        local e = m.store:entry(name);
        local st = util.status_for(m.relay.statuses[name], e.seen, m.nearby[name], now, m.me.zone);
        if (st.kind == 'online' or st.kind == 'nearby') then counts.Online = counts.Online + 1;
        elseif (st.kind == 'seen' and st.recent) then counts.Recent = counts.Recent + 1; end
        if (e.pinned) then counts.Pinned = counts.Pinned + 1; end
        table.insert(rows, {
            name = name, note = e.note, pinned = e.pinned, group = e.group, status = st,
            job_text = util.job_string(st.job, st.lvl, st.sjob, st.slvl),
            where = m.zone_name(st.zone) or '', job_name = util.job_abbr(st.job), job_lvl = st.lvl,
        });
    end
    counts.All, m.counts = #rows, counts;
    m.rows = util.sort_rows(rows);
    return m.rows;
end

-- Game style has no ImGui title bar; this row replaces it.
local function title_row(m, rows)
    local online = m.counts.Online;
    text(C.label, 'Friends');
    imgui.SameLine();
    text(C.dim, ('(%d)'):format(#rows));
    imgui.SameLine();
    text(online > 0 and C.online or C.dim, ('%d online'):format(online));
    if (imgui.IsItemHovered()) then imgui.SetTooltip('Live friends and players nearby. Recent sightings are not counted.'); end
    local w = imgui.GetWindowSize();
    imgui.SameLine();
    imgui.SetCursorPosX(w - 38);
    if (imgui.Button(' x ##fl_close')) then m.window[1] = false; end
    if (imgui.IsItemHovered()) then imgui.SetTooltip('Close (/fl opens it again)'); end
end

-- Column ids (TableSetupColumn's user id) -> what a click on that header sorts by.
local SORT_KEYS = { 'name', 'status', 'where', 'job', 'note' };

-- The header the player clicked to sort by, or nil for the normal order.
local function read_sort()
    local ok, id, dir = pcall(function ()
        local specs = imgui.TableGetSortSpecs();
        if (specs == nil or (tonumber(specs.SpecsCount) or 0) < 1) then return nil; end
        local s = specs.Specs;
        if (type(s) == 'table' and s[1] ~= nil) then s = s[1]; end
        if (s == nil) then return nil; end
        local col = tonumber(s.ColumnUserID) or 0;
        if (col == 0) then col = (tonumber(s.ColumnIndex) or -1) + 1; end
        return col, tonumber(s.SortDirection);
    end);
    if (not ok or SORT_KEYS[id or 0] == nil or dir == nil or dir == ImGuiSortDirection_None) then return nil; end
    return { key = SORT_KEYS[id], desc = (dir == ImGuiSortDirection_Descending) };
end

local OTHER = 'Other'; -- the section for friends without a group

local function group_header(m, label, list, collapsed, searching)
    local online = 0;
    for _, row in ipairs(list) do
        if (row.status.kind == 'online' or row.status.kind == 'nearby') then online = online + 1; end
    end
    imgui.TableNextRow();
    imgui.TableNextColumn();
    imgui.PushStyleColor(ImGuiCol_Text, C.label);
    local count = (#list == 0) and 'empty' or tostring(#list);
    local caption = ('%s %s (%s)%s'):format(collapsed and '+' or '-', label, count, online > 0 and (', %d online'):format(online) or '');
    if (imgui.Selectable(caption .. '##grp_' .. label, false, ImGuiSelectableFlags_SpanAllColumns, { 0, 0 }) and not searching) then
        m.actions.toggle_group(label);
    end
    imgui.PopStyleColor();
    if (label ~= OTHER and imgui.BeginPopupContextItem('##grpctx_' .. label)) then
        if (ui.header_rename_for ~= label) then ui.header_rename_for, ui.header_rename_buf[1] = label, label; end
        imgui.TextDisabled('Rename (press Enter):');
        imgui.PushItemWidth(160);
        if (imgui.InputText('##grp_rename', ui.header_rename_buf, GROUP_BYTES, ImGuiInputTextFlags_EnterReturnsTrue)) then
            m.actions.rename_group(label, ui.header_rename_buf[1]);
            ui.header_rename_for = nil;
            imgui.CloseCurrentPopup();
        end
        imgui.PopItemWidth();
        imgui.Separator();
        local n = m.group_counts[label] or 0;
        if (imgui.MenuItem(n > 0 and ('Delete group (%d to Other)'):format(n) or 'Delete group')) then m.actions.delete_group(label); end
        imgui.EndPopup();
    elseif (ui.header_rename_for == label) then
        ui.header_rename_for = nil;
    end
    if (imgui.IsItemHovered()) then
        if (#list == 0) then imgui.SetTooltip('Empty. To add someone, right-click their name and choose Group. Right-click here to rename or delete it.');
        elseif (searching) then imgui.SetTooltip('Groups stay open while searching or filtering.');
        elseif (label == OTHER) then imgui.SetTooltip('Friends without a group. Click to fold or unfold.');
        else imgui.SetTooltip('Click to fold or unfold. Right-click to rename or delete the group.'); end
    end
end

-- The Groups panel (button next to the search box): create, rename and delete groups.
local function group_manager(m, now)
    imgui.PushItemWidth(180);
    local entered = imgui.InputTextWithHint('##fl_new_group', 'New group name', ui.new_group_buf, GROUP_BYTES, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.Button('Create group') or entered) then
        local name = ui.new_group_buf[1];
        ui.new_group_buf[1] = '';
        if (util.clean_group(name) ~= nil) then m.actions.create_group(name); end
    end
    if (#m.groups == 0) then
        imgui.TextDisabled('No groups yet. Create one, then right-click a name and choose Group to add people.');
        return;
    end
    for _, g in ipairs(m.groups) do
        if (ui.renaming == g) then
            imgui.PushItemWidth(180);
            if (ui.rename_focus) then
                imgui.SetKeyboardFocusHere();
                ui.rename_focus = false;
            end
            local done = imgui.InputText('##fl_rename', ui.rename_buf, GROUP_BYTES, ImGuiInputTextFlags_EnterReturnsTrue);
            local active = imgui.IsItemActive();
            imgui.PopItemWidth();
            imgui.SameLine();
            imgui.TextDisabled('Enter to save');
            if (done) then
                ui.renaming = nil;
                m.actions.rename_group(g, ui.rename_buf[1]);
            elseif (active) then
                ui.rename_started = true;
            elseif (ui.rename_started or now - ui.rename_t > 3) then
                ui.renaming = nil; -- clicked away or pressed Escape: keep the old name
            end
        else
            local n = m.group_counts[g] or 0;
            text(C.text, ('%s (%s)'):format(g, n > 0 and tostring(n) or 'empty'));
            imgui.SameLine();
            if (imgui.SmallButton('Rename##' .. g)) then
                ui.renaming, ui.rename_buf[1], ui.rename_focus, ui.rename_started, ui.rename_t = g, g, true, false, now;
            end
            imgui.SameLine();
            -- A group with people in it takes a second click, since its members would need sorting again.
            local confirming = ui.confirm_delete == g and now - ui.confirm_t < 3;
            if (confirming) then imgui.PushStyleColor(ImGuiCol_Text, C.error); end
            local clicked = imgui.SmallButton((confirming and 'Sure?##' or 'Delete##') .. g);
            if (confirming) then imgui.PopStyleColor(); end
            if (clicked) then
                if (n == 0 or confirming) then
                    ui.confirm_delete = nil;
                    m.actions.delete_group(g);
                else
                    ui.confirm_delete, ui.confirm_t = g, now;
                end
            end
            if (imgui.IsItemHovered()) then
                if (confirming) then imgui.SetTooltip(('Click again to delete %s. %d %s to Other.'):format(g, n, n == 1 and 'friend moves' or 'friends move'));
                else imgui.SetTooltip('Deletes the group. Anyone in it moves to Other.'); end
            end
        end
    end
end

local function render_row(m, row, now, can_link)
    local st = row.status;
    local label, color = status_text(st, now);
    if (m.relay.stale and st.live) then
        label, color = (st.t or 0) > 0 and ('Last known: ' .. util.ago(st.t, now)) or 'Live status stale', C.pending;
    end
    imgui.PushID(row.name);
    imgui.TableNextRow();

    imgui.TableNextColumn();
    if (row.pinned) then
        text(C.recent, '*');
        imgui.SameLine(0, 3);
    end
    imgui.PushStyleColor(ImGuiCol_Text, (st.kind == 'online' or st.kind == 'nearby') and C.online or C.text);
    imgui.Selectable(row.name, false, bit.bor(ImGuiSelectableFlags_SpanAllColumns, ImGuiSelectableFlags_AllowOverlap), { 0, 0 });
    imgui.PopStyleColor();
    if (imgui.BeginPopupContextItem('##ctx')) then
        if (imgui.MenuItem('Search (/sea)')) then m.actions.search(row.name); end
        if (imgui.MenuItem('Tell')) then m.actions.tell(row.name); end
        if (can_link and not st.linked and imgui.MenuItem('Verify (send a link code)')) then m.actions.verify(row.name); end
        imgui.Separator();
        if (imgui.MenuItem(row.pinned and 'Unpin' or 'Pin to top')) then m.actions.pin(row.name, not row.pinned); end
        if (imgui.MenuItem('Edit note')) then start_note_edit(row, now); end
        if (imgui.BeginMenu('Group')) then
            for _, g in ipairs(m.groups) do
                if (imgui.MenuItem(g, nil, row.group == g)) then m.actions.group(row.name, g); end
            end
            if (row.group ~= nil and imgui.MenuItem('Remove from ' .. row.group)) then m.actions.group(row.name, nil); end
            if (#m.groups > 0) then imgui.Separator(); end
            imgui.TextDisabled('New group (press Enter):');
            imgui.PushItemWidth(160);
            if (imgui.InputText('##newgroup', ui.group_buf, GROUP_BYTES, ImGuiInputTextFlags_EnterReturnsTrue)) then
                local g = ui.group_buf[1];
                ui.group_buf[1] = '';
                if (util.clean_group(g) ~= nil) then m.actions.group(row.name, g); end
                imgui.CloseCurrentPopup();
            end
            imgui.PopItemWidth();
            imgui.EndMenu();
        end
        imgui.Separator();
        if (imgui.MenuItem('Block ' .. row.name)) then m.actions.block(row.name); end
        if (imgui.MenuItem('Remove ' .. row.name)) then m.actions.remove(row.name); end
        imgui.EndPopup();
    end

    imgui.TableNextColumn();
    if (m.compact) then wrapped(color, label); else text(color, label); end
    local hovered = imgui.IsItemHovered();
    if (st.msg ~= nil) then
        wrapped(C.recent, st.msg);
        hovered = hovered or imgui.IsItemHovered();
    end
    if (hovered) then
        if (m.relay.stale and st.live) then imgui.SetTooltip('The relay is unavailable. This is not a current offline report.');
        elseif (st.live) then imgui.SetTooltip(label .. '\nLive status from the relay' .. (st.msg and ('\nTheir status: ' .. st.msg) or ''));
        elseif (st.unshared) then imgui.SetTooltip("You're linked, but they don't have you on their list.");
        elseif (can_link and not st.linked) then imgui.SetTooltip('No live status yet. If they use this addon, press Verify while they\'re online.'); end
    end

    local job = row.job_text;
    if (m.compact) then
        if (row.where ~= '') then wrapped(C.dim, row.where); end
        if (job ~= '') then text(C.dim, job); end
        if (row.note or ui.edit_note == row.name) then note_cell(m, row, now); end
    else
        imgui.TableNextColumn();
        text(C.text, row.where);
        if (row.where ~= '' and imgui.IsItemHovered()) then imgui.SetTooltip(row.where); end
        imgui.TableNextColumn();
        text(C.text, job);
        if (job ~= '' and imgui.IsItemHovered()) then imgui.SetTooltip(job); end
        imgui.TableNextColumn();
        note_cell(m, row, now);
    end

    imgui.TableNextColumn();
    if (imgui.Button('Sea')) then m.actions.search(row.name); end
    if (imgui.IsItemHovered()) then imgui.SetTooltip('/sea all ' .. row.name .. ' (opens the game\'s search window)'); end
    imgui.SameLine();
    if (imgui.Button('Tell')) then m.actions.tell(row.name); end
    if (imgui.IsItemHovered()) then imgui.SetTooltip('Puts /tell ' .. row.name .. ' in your chat line'); end
    if (can_link and not st.linked) then
        if (not m.compact) then imgui.SameLine(); end
        local ls = link_state(m, row.name, now);
        if (ls == 'ready' and m.prefill_for == row.name) then
            imgui.TextDisabled('Press Space');
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Press Space to open your chat line and the /tell with your code goes in. Then press Enter to send it.'); end
        elseif (ls == 'ready' and m.chat_open) then
            imgui.TextDisabled('Press Enter');
            if (imgui.IsItemHovered()) then imgui.SetTooltip('The /tell with your code is in your chat line. Press Enter to send it.'); end
        elseif (ls == 'sent') then
            imgui.TextDisabled('Waiting');
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Code sent. Waiting for ' .. row.name .. '\'s addon to confirm it.'); end
        elseif (ls == 'confirmed') then
            imgui.TextDisabled('Linking');
        elseif (imgui.Button('Verify')) then
            m.actions.verify(row.name);
        elseif (imgui.IsItemHovered()) then
            imgui.SetTooltip('Puts a /tell with a one-time code in your chat line (open it with Space if it\'s closed). Press Enter to send it.\nIf ' .. row.name .. ' uses this addon, you\'ll be linked and see each other live.');
        end
    end

    imgui.PopID();
end

-- Questions waiting on you (someone wants to link, or the game blacklist after a block or
-- unblock) go in a highlighted box at the top. A new one pulses for a few seconds.
local ASK_BG = { 0.95, 0.68, 0.12 };            -- amber
local ASK_BORDER = { 1.00, 0.80, 0.30, 1.00 };

local function ask_list(m)
    local out = {};
    for _, name in ipairs(sorted_keys(m.offers)) do
        if (not m.store:is_friend(name)) then table.insert(out, { kind = 'offer', name = name }); end
    end
    for _, name in ipairs(sorted_keys(m.blist_prompts or {})) do
        table.insert(out, { kind = m.blist_prompts[name], name = name });
    end
    return out;
end

local function ask_row(m, a)
    local name = a.name;
    if (a.kind == 'offer') then
        text(C.text, name .. ' wants to share live status.');
        imgui.SameLine();
        if (imgui.Button('Add back')) then m.actions.add(name); end
        if (imgui.IsItemHovered()) then imgui.SetTooltip('Adds ' .. name .. ' and confirms the code they sent you by /tell.'); end
        imgui.SameLine();
        if (imgui.Button('Block')) then m.actions.block(name); end
        imgui.SameLine();
        if (imgui.Button('Dismiss')) then m.actions.dismiss(name); end
        return;
    end
    if (a.kind == 'add') then
        text(C.text, ('Blocked %s. Add them to your game blacklist too?'):format(name));
        imgui.SameLine();
        if (imgui.Button('Add to blacklist')) then m.actions.blacklist_add(name); end
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip(('Runs /blacklist add %s. The game then hides their chat and actions.'):format(name));
        end
    else
        text(C.text, ("Unblocked %s. If they're on your game blacklist, take them off too?"):format(name));
        imgui.SameLine();
        if (imgui.Button('Remove from blacklist')) then m.actions.blacklist_remove(name); end
        if (imgui.IsItemHovered()) then imgui.SetTooltip(('Runs /blacklist delete %s.'):format(name)); end
    end
    imgui.SameLine();
    if (imgui.Button('No thanks')) then m.actions.blacklist_skip(name); end
end

local function render_asks(m)
    local asks = ask_list(m);
    local live = {};
    for _, a in ipairs(asks) do live[a.kind .. ':' .. a.name] = true; end
    for key in pairs(ui.ask_seen) do
        if (not live[key]) then ui.ask_seen[key] = nil; end -- answered: a later question pulses again
    end
    if (#asks == 0) then return; end
    local t = imgui.GetTime();
    local fresh = false;
    imgui.PushStyleColor(ImGuiCol_TableBorderStrong, ASK_BORDER);
    local flags = bit.bor(ImGuiTableFlags_BordersOuter, ImGuiTableFlags_PadOuterX, ImGuiTableFlags_SizingStretchSame);
    if (imgui.BeginTable('##fl_asks', 1, flags)) then
        for _, a in ipairs(asks) do
            local key = a.kind .. ':' .. a.name;
            if (ui.ask_seen[key] == nil) then ui.ask_seen[key], fresh = t, true; end
            local age = t - ui.ask_seen[key];
            local alpha = 0.32;
            if (age >= 0 and age < 4) then alpha = 0.32 + 0.28 * (0.5 + 0.5 * math.cos(age * 6)); end -- starts bright, settles
            imgui.TableNextRow();
            imgui.TableSetColumnIndex(0);
            imgui.TableSetBgColor(ImGuiTableBgTarget_RowBg0, imgui.ColorConvertFloat4ToU32({ ASK_BG[1], ASK_BG[2], ASK_BG[3], alpha }));
            imgui.PushID('ask_' .. key);
            ask_row(m, a);
            imgui.PopID();
        end
        imgui.EndTable();
    end
    imgui.PopStyleColor();
    -- A new question: scroll the window up so you see it, even if you'd scrolled down the list.
    if (fresh) then imgui.SetScrollY(0); end
end

local views = {
    { 'All', 'Everyone on your list.' },
    { 'Online', 'Confirmed by live status or standing nearby.' },
    { 'Recent', 'Seen in the last 10 minutes without a confirmed online status.' },
    { 'Pinned', 'Friends you pinned, including offline friends.' },
};

local function in_view(row, view)
    local st = row.status;
    if (view == 'Online') then return st.kind == 'online' or st.kind == 'nearby'; end
    if (view == 'Recent') then return st.kind == 'seen' and st.recent; end
    if (view == 'Pinned') then return row.pinned; end
    return true;
end

local function view_bar(counts)
    local width, used = imgui.GetWindowSize(), 0;
    for _, view in ipairs(views) do
        local name = view[1];
        local label = ('%s %d'):format(name, counts[name]);
        local size = imgui.CalcTextSize(label) + 20;
        if (used + size > width - 44) then used = 0; end
        if (used > 0) then imgui.SameLine(); end
        used = used + size;
        local selected = ui.filter == name;
        if (selected) then
            imgui.PushStyleColor(ImGuiCol_Button, C.label);
            imgui.PushStyleColor(ImGuiCol_Text, { 0.04, 0.06, 0.11, 1 });
        end
        local clicked = imgui.SmallButton(label .. '###fl_view_' .. name);
        if (selected) then imgui.PopStyleColor(2); end
        if (imgui.IsItemHovered()) then imgui.SetTooltip(view[2]); end
        if (clicked) then ui.filter = name; end
    end
end

local function render_friends(m, now, rows)
    relay_line(m, now);

    local width = imgui.GetWindowSize();
    m.compact = width < 580 or m.store.data.ui.compact == true;
    imgui.PushItemWidth(140);
    local entered = imgui.InputTextWithHint('##fl_add', 'Character name', ui.add_buf, 16, ImGuiInputTextFlags_EnterReturnsTrue);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.Button('Add friend') or entered) then
        -- Enter can reach this box while you're typing in game chat; ignore it when empty.
        local s = (ui.add_buf[1] or ''):gsub('^%s+', ''):gsub('%s+$', '');
        if (#s > 0) then m.actions.add(s); end
        ui.add_buf[1] = '';
    end
    if (width >= 580) then imgui.SameLine(); end
    imgui.PushItemWidth(math.max(135, width - (width >= 580 and 390 or 150)));
    imgui.InputTextWithHint('##fl_search', 'Name, note, group, zone or job', ui.search_buf, 32);
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.SmallButton('x##fl_clear_search')) then ui.search_buf[1] = ''; end
    if (imgui.IsItemHovered()) then imgui.SetTooltip('Clear search'); end
    imgui.SameLine();
    if (imgui.Button('Groups')) then imgui.OpenPopup('##fl_groups'); end
    if (imgui.IsItemHovered()) then imgui.SetTooltip('Create, rename or delete groups'); end
    if (imgui.BeginPopup('##fl_groups')) then
        group_manager(m, now);
        imgui.EndPopup();
    else
        ui.renaming = nil;
    end

    imgui.Separator();

    if (#rows == 0) then
        ui.filter, ui.search_buf[1] = 'All', '';
        wrapped(C.dim, 'No friends yet. Type a character name above and press Add friend. If you both use this addon, add each other and press Verify once to see each other live.');
        return;
    end
    view_bar(m.counts);
    local query = ui.search_buf[1] or '';
    local searching = ui.filter ~= 'All' or query:gsub('%s', '') ~= '';
    local shown = {};
    for _, row in ipairs(rows) do
        if (in_view(row, ui.filter) and util.matches(row.name, row.note, query, row.group, row.where, row.job_text)) then table.insert(shown, row); end
    end
    if (#shown == 0) then
        wrapped(C.dim, query ~= '' and ('No friends match "%s".'):format(query) or ('No friends in %s.'):format(ui.filter));
        if (imgui.SmallButton('Show all friends')) then ui.filter, ui.search_buf[1] = 'All', ''; end
        return;
    end
    local can_link = relay_on(m);

    -- Click a header to sort (again to reverse, a third time for the normal order). Drag column
    -- edges to resize; right-click the header row to hide columns. ImGui remembers all of it.
    local flags = bit.bor(ImGuiTableFlags_RowBg, ImGuiTableFlags_SizingFixedFit, ImGuiTableFlags_Resizable,
        ImGuiTableFlags_Hideable, ImGuiTableFlags_Sortable, ImGuiTableFlags_SortTristate);
    if (not styled) then flags = bit.bor(flags, ImGuiTableFlags_BordersH); end
    if (imgui.BeginTable(m.compact and '##fl_compact' or '##fl_table', m.compact and 3 or 6, flags)) then
        imgui.TableSetupColumn('Name', bit.bor(ImGuiTableColumnFlags_WidthFixed, ImGuiTableColumnFlags_NoHide), 100, 1);
        imgui.TableSetupColumn('Status', m.compact and bit.bor(ImGuiTableColumnFlags_WidthStretch, ImGuiTableColumnFlags_NoHide)
            or ImGuiTableColumnFlags_WidthStretch, 1.4, 2);
        if (not m.compact) then
            imgui.TableSetupColumn('Where', ImGuiTableColumnFlags_WidthStretch, 1, 3);
            imgui.TableSetupColumn('Job', ImGuiTableColumnFlags_WidthFixed, 90, 4);
            imgui.TableSetupColumn('Note', ImGuiTableColumnFlags_WidthStretch, 0.8, 5);
        end
        -- The buttons column sizes itself to fit its buttons.
        imgui.TableSetupColumn('##actions', bit.bor(ImGuiTableColumnFlags_WidthFixed, ImGuiTableColumnFlags_NoResize,
            ImGuiTableColumnFlags_NoHide, ImGuiTableColumnFlags_NoSort), 0, 6);
        util.sort_rows(shown, read_sort());
        imgui.PushStyleColor(ImGuiCol_Text, C.label);
        imgui.TableHeadersRow();
        imgui.PopStyleColor();

        if (#m.groups == 0) then
            for _, row in ipairs(shown) do render_row(m, row, now, can_link); end
        else
            -- One section per group (A to Z, empty ones too), then everyone without a group.
            -- While searching, only sections with matches show.
            local members = {};
            for _, row in ipairs(shown) do
                local g = row.group or OTHER;
                members[g] = members[g] or {};
                table.insert(members[g], row);
            end
            local order, listed = {}, {};
            for _, g in ipairs(m.groups) do
                listed[g] = true;
                if (members[g] ~= nil or not searching) then table.insert(order, g); end
            end
            -- Never lose anyone: a group missing from the saved list still gets its own section.
            local stray = {};
            for g in pairs(members) do
                if (not listed[g] and g ~= OTHER) then table.insert(stray, g); end
            end
            table.sort(stray, function (a, b) return a:lower() < b:lower(); end);
            for _, g in ipairs(stray) do table.insert(order, g); end
            if (members[OTHER] ~= nil) then table.insert(order, OTHER); end
            local collapsed_map = m.store.data.ui.collapsed or {};
            for _, g in ipairs(order) do
                local list = members[g] or {};
                local collapsed = (not searching) and collapsed_map[g] == true;
                group_header(m, g, list, collapsed, searching);
                if (not collapsed) then
                    for _, row in ipairs(list) do render_row(m, row, now, can_link); end
                end
            end
        end
        imgui.EndTable();
    end
    wrapped(C.dim, 'Click a note to edit it, or a column header to sort. Right-click a name for more (pin, group, block, remove), '
        .. 'a group to rename or delete it, or the header row to hide columns. Drag column edges to resize them.');
end

local function checkbox(label, value, on_change, tooltip)
    local box = { value };
    if (imgui.Checkbox(label, box)) then on_change(box[1]); end
    if (tooltip and imgui.IsItemHovered()) then imgui.SetTooltip(tooltip); end
end

-- A foldable section of the Settings tab. ImGui remembers which ones you folded.
local function section(label, open_by_default)
    imgui.Spacing();
    imgui.PushStyleColor(ImGuiCol_Text, C.label);
    local open = imgui.CollapsingHeader(label, open_by_default and ImGuiTreeNodeFlags_DefaultOpen or 0);
    imgui.PopStyleColor();
    return open;
end

local INDENT = 10;

local function settings_live(m, cfg)
    checkbox('Turn on live status', cfg.enabled, m.actions.set_enabled,
        'Shares your status with friends who also added you, through your relay.');
    if (cfg.enabled) then
        wrapped(C.dim, 'The relay receives friend names. Only verified friends who also added you can see your live status.');
    end
    checkbox('Share my zone', cfg.share_zone, function (v) m.actions.set('share_zone', v); end);
    checkbox('Share my job and level', cfg.share_job, function (v) m.actions.set('share_job', v); end);
    checkbox('Share how long I\'ve been on and when I was last on', cfg.share_times, function (v) m.actions.set('share_times', v); end,
        'Turn off and friends see only online or offline.');
    checkbox('Appear offline (the Invisible status)', cfg.hidden, m.actions.set_hidden,
        'You still see friends; they see you as offline. The same switch as picking Invisible as your status.');
    wrapped(C.dim, 'Sent to your relay while you\'re logged in: your character name, your friends list, whatever you share above, '
        .. 'and your status message if you set one. A friend only sees any of it after you have both added each other and confirmed it with one /tell.');
end

local function settings_alerts(m, cfg)
    checkbox('Chat message when a friend comes online', cfg.notify, function (v) m.actions.set('notify', v); end);
    checkbox('Play a sound when a friend comes online', cfg.sound, function (v) m.actions.set('sound', v); end);
    if (#m.sounds > 0) then
        imgui.SameLine();
        imgui.PushItemWidth(110);
        if (imgui.BeginCombo('##fl_sound', m.sound_name or '', ImGuiComboFlags_None)) then
            for _, name in ipairs(m.sounds) do
                if (imgui.Selectable(name, name == m.sound_name, 0, { 0, 0 })) then m.actions.set_sound(name); end
            end
            imgui.EndCombo();
        end
        imgui.PopItemWidth();
        if (imgui.IsItemHovered()) then imgui.SetTooltip('To add your own, put .wav files in the addon\'s sounds folder.'); end
        imgui.SameLine();
        if (imgui.SmallButton('Play##fl_sound_test')) then m.actions.play_sound(m.sound_name); end
    end
    checkbox('Only for pinned friends', cfg.notify_pinned_only, function (v) m.actions.set('notify_pinned_only', v); end,
        'The two above only fire for friends you pinned to the top.');
    checkbox('List online friends when you log in', cfg.notify_summary, function (v) m.actions.set('notify_summary', v); end);
    checkbox('Chat message when someone sends you a link code', cfg.notify_links, function (v) m.actions.set('notify_links', v); end,
        'Offers still show at the top of the Friends tab.');
end

local function settings_window(m, opacity)
    local prefs = m.store.data.ui;
    checkbox('Game-style look', styled, function (v) m.actions.set_ui('theme', v and 'xi' or 'plain'); end);
    if (styled) then
        local current = (prefs.color == 'custom') and 'custom' or (theme.find(prefs.color) or 'navy');
        imgui.PushItemWidth(160);
        if (imgui.BeginCombo('Color', theme.name(current), ImGuiComboFlags_None)) then
            for _, preset in ipairs(theme.presets) do
                if (imgui.Selectable(preset.name, preset.id == current, 0, { 0, 0 })) then m.actions.set_ui('color', preset.id); end
            end
            if (imgui.Selectable('Custom', current == 'custom', 0, { 0, 0 })) then m.actions.set_ui('color', 'custom'); end
            imgui.EndCombo();
        end
        imgui.PopItemWidth();
        if (current == 'custom') then
            imgui.SameLine();
            if (ui.tint_buf == nil) then
                local c = type(prefs.custom_color) == 'table' and prefs.custom_color or theme.DEFAULT_TINT;
                ui.tint_buf = { tonumber(c[1]) or 0.3, tonumber(c[2]) or 0.45, tonumber(c[3]) or 0.8 };
            end
            if (imgui.ColorEdit3('Tint', ui.tint_buf, ImGuiColorEditFlags_NoInputs)) then
                m.actions.set_ui('custom_color', { ui.tint_buf[1], ui.tint_buf[2], ui.tint_buf[3] });
            end
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Pick any color. The window uses a dark shade of it, so text stays readable.'); end
        end
    end
    local op = { opacity };
    imgui.PushItemWidth(160);
    if (imgui.SliderFloat('Opacity', op, 0.3, 1.0, '%.2f')) then m.actions.set_ui('opacity', op[1]); end
    imgui.PopItemWidth();
    checkbox('Always use compact list', prefs.compact == true, function (v) m.actions.set_ui('compact', v); end,
        'Stack zone, job and notes below status. Narrow windows use this layout automatically.');
    checkbox('Lock window position', prefs.locked == true, function (v) m.actions.set_ui('locked', v); end);
    checkbox('Hide during cutscenes and zoning', prefs.hide_busy ~= false, function (v) m.actions.set_ui('hide_busy', v); end,
        'The window and overlay step aside while the game is busy, then come back.');
end

local OVERLAY_STYLES = { { 'full', 'Full' }, { 'names', 'Names only' }, { 'row', 'Names in a row' } };

local function overlay_style_name(id)
    for _, st in ipairs(OVERLAY_STYLES) do
        if (st[1] == id) then return st[2]; end
    end
    return 'Full';
end

local function settings_overlay(m)
    local prefs = m.store.data.ui;
    checkbox('Show the small overlay of online friends', prefs.overlay == true, function (v) m.actions.set_ui('overlay', v); end,
        'A compact box with just the friends who are online now. /fl overlay toggles it too. Right-click it for these options.');
    imgui.PushItemWidth(160);
    if (imgui.BeginCombo('Style##fl_ov_style', overlay_style_name(prefs.overlay_style), ImGuiComboFlags_None)) then
        for _, st in ipairs(OVERLAY_STYLES) do
            if (imgui.Selectable(st[2], prefs.overlay_style == st[1], 0, { 0, 0 })) then m.actions.set_overlay('style', st[1]); end
        end
        imgui.EndCombo();
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Full: zone and job too. Names only: one name per line. Names in a row: one line per group. Hover a name for details.');
    end
    local size = { math.floor((tonumber(prefs.overlay_scale) or 1) * 100 + 0.5) };
    if (imgui.SliderInt('Size##fl_ov_size_slider', size, 70, 150, '%d%%')) then m.actions.set_overlay('scale', size[1] / 100); end
    imgui.PopItemWidth();
    checkbox('Include friends seen in the last 10 minutes', prefs.overlay_seen ~= false, function (v) m.actions.set_overlay('seen', v); end,
        'In yellow: people you heard from in chat or your party recently, so probably still on.');
end

local function settings_blocked(m, blocked)
    if (#blocked == 0) then
        imgui.TextDisabled('Nobody. Blocking someone removes them and ignores their link codes.');
    end
    for _, name in ipairs(blocked) do
        imgui.PushID('blk_' .. name);
        text(C.text, name);
        imgui.SameLine();
        if (imgui.Button('Unblock')) then m.actions.unblock(name); end
        imgui.PopID();
    end
end

local function settings_relay(m)
    imgui.PushItemWidth(260);
    imgui.InputText('Relay address', ui.url_buf, 200);
    imgui.InputText('Relay key', ui.key_buf, 100, ImGuiInputTextFlags_Password);
    imgui.InputText('Game server', ui.server_buf, 64);
    imgui.PopItemWidth();
    if (imgui.IsItemHovered()) then imgui.SetTooltip('Leave empty to use the server from your launcher settings.'); end
    imgui.TextDisabled(('Server in use: %s (detected: %s)'):format(m.server, m.server_detected or 'none'));
    if (imgui.Button('Save relay settings')) then
        m.actions.save_relay(ui.url_buf[1], ui.key_buf[1], ui.server_buf[1]);
    end
    imgui.SameLine();
    if (imgui.Button('Retry now')) then m.actions.retry(); end
end

local function render_settings(m, opacity)
    local cfg = m.cfg;
    if (not ui.settings_loaded) then
        m.actions.rescan_sounds(); -- picks up .wav files added since
        ui.url_buf[1] = cfg.url;
        ui.key_buf[1] = cfg.key;
        ui.server_buf[1] = m.store.data.relay.server or '';
        ui.settings_loaded = true;
    end
    local blocked = m.store:blocked_names();
    local sections = {
        { 'Live status', true, function () settings_live(m, cfg); end },
        { 'Alerts', true, function () settings_alerts(m, cfg); end },
        { 'Window', true, function () settings_window(m, opacity); end },
        { 'Overlay', true, function () settings_overlay(m); end },
        { ('Blocked players (%d)###fl_blocked'):format(#blocked), #blocked > 0, function () settings_blocked(m, blocked); end },
        { 'Relay connection', cfg.url == '', function () settings_relay(m); end },
    };
    for _, s in ipairs(sections) do
        if (section(s[1], s[2])) then
            imgui.Indent(INDENT);
            s[3]();
            imgui.Unindent(INDENT);
        end
    end
end

function ui.render(m, now)
    if (not m.window[1]) then return; end
    local prefs = m.store.data.ui;
    styled = prefs.theme ~= 'plain';
    local look = theme.resolve(prefs);
    C = styled and theme.palette(look) or PLAIN;
    local opacity = math.max(0.3, math.min(1.0, tonumber(prefs.opacity) or 0.92));
    local rows = build_rows(m, now);

    imgui.SetNextWindowSize({ 820, 390 }, ImGuiCond_FirstUseEver);
    imgui.SetNextWindowSizeConstraints({ 400, 180 }, { FLT_MAX, FLT_MAX });
    -- NoNav: keys like Enter (used for game chat) shouldn't drive this window.
    local flags = ImGuiWindowFlags_NoNav;
    if (styled) then flags = bit.bor(flags, ImGuiWindowFlags_NoTitleBar); end
    if (prefs.locked) then flags = bit.bor(flags, ImGuiWindowFlags_NoMove); end

    local pushed = styled and theme.push(opacity, look) or nil;
    local ok, err = true, nil;
    if (imgui.Begin('Friends##fl_main', m.window, flags)) then
        ok, err = pcall(function ()
            if (styled) then
                theme.decorate(opacity, look);
                title_row(m, rows);
            end
            render_asks(m); -- above the tabs, so a question shows whichever tab you're on
            if (imgui.BeginTabBar('##fl_tabs')) then
                if (imgui.BeginTabItem('Friends', nil)) then
                    render_friends(m, now, rows);
                    imgui.EndTabItem();
                end
                if (imgui.BeginTabItem('Settings', nil)) then
                    render_settings(m, opacity);
                    imgui.EndTabItem();
                else
                    ui.settings_loaded = false;
                    ui.tint_buf = nil;
                end
                imgui.EndTabBar();
            end
        end);
    end
    imgui.End();
    if (pushed ~= nil) then theme.pop(pushed); end
    if (not ok) then error(err, 0); end
end

-- A small always-on box with just the friends online right now (/fl overlay).
-- The overlay's rows with group labels between them, like the list: a label for each group
-- with someone on (A to Z), then Other. No labels when nobody shown is in a group.
local function overlay_sections(m, online)
    local members, any = {}, false;
    for _, row in ipairs(online) do
        local g = row.group or OTHER;
        if (g ~= OTHER) then any = true; end
        members[g] = members[g] or {};
        table.insert(members[g], row);
    end
    if (not any) then return online; end
    local order, listed = {}, {};
    for _, g in ipairs(m.groups) do
        listed[g] = true;
        if (members[g] ~= nil) then table.insert(order, g); end
    end
    local stray = {};
    for g in pairs(members) do
        if (not listed[g] and g ~= OTHER) then table.insert(stray, g); end
    end
    table.sort(stray, function (a, b) return a:lower() < b:lower(); end);
    for _, g in ipairs(stray) do table.insert(order, g); end
    if (members[OTHER] ~= nil) then table.insert(order, OTHER); end
    local out = {};
    for _, g in ipairs(order) do
        table.insert(out, { label = g });
        for _, row in ipairs(members[g]) do table.insert(out, row); end
    end
    return out;
end

-- Overlay text size: push the current font at a scaled size (Ashita's ImGui is 1.92+).
local function push_overlay_scale(scale)
    if (math.abs(scale - 1) < 0.01) then return false; end
    local ok = pcall(function ()
        local base = tonumber(imgui.GetStyle().FontSizeBase) or 0;
        if (base <= 0) then base = tonumber(imgui.GetFontSize()) or 0; end
        if (base <= 0) then error('no font size'); end
        imgui.PushFont(imgui.GetFont(), base * scale);
    end);
    return ok;
end

-- One line of details, for the hover tooltip in the compact styles.
local function overlay_details(m, row, now)
    local st, parts = row.status, {};
    local where = (st.kind == 'nearby') and 'Nearby' or m.zone_name(st.zone);
    if (where ~= nil) then table.insert(parts, where); end
    if (st.kind == 'seen') then
        table.insert(parts, 'seen ' .. util.ago(st.t, now) .. (st.how and (' (' .. st.how .. ')') or ''));
    else
        local job = util.job_string(st.job, st.lvl, st.sjob, st.slvl);
        if (job ~= '') then table.insert(parts, job); end
        if (st.msg ~= nil) then table.insert(parts, '"' .. st.msg .. '"'); end
    end
    if (#parts == 0) then return row.name .. ': online'; end
    return row.name .. ': ' .. table.concat(parts, ', ');
end

-- A friend's name: green when online, yellow when only seen recently.
local function overlay_name(m, row, now, full)
    local heard = row.status.kind == 'seen';
    text(heard and C.recent or C.online, row.name);
    if (not imgui.IsItemHovered()) then return; end
    if (not full) then
        imgui.SetTooltip(overlay_details(m, row, now));
    elseif (heard) then
        imgui.SetTooltip('Heard from recently, so probably online. Friends who link with you show live instead.');
    end
end

-- Full: name, then zone and job (or when they were seen), in columns sized to the names.
local function overlay_full(m, items, now)
    local name_w, zone_w = 0, 0;
    for _, it in ipairs(items) do
        if (it.label == nil) then
            name_w = math.max(name_w, (imgui.CalcTextSize(it.name)));
            local zone = it.status.kind == 'nearby' and 'Nearby' or it.where;
            zone_w = math.max(zone_w, (imgui.CalcTextSize(zone)));
        end
    end
    local col = imgui.GetCursorPosX() + name_w + imgui.GetFontSize();
    local detail_col = col + (zone_w > 0 and zone_w + imgui.GetFontSize() or 0);
    for _, it in ipairs(items) do
        if (it.label ~= nil) then
            text(C.dim, it.label);
        else
            local st = it.status;
            local heard = st.kind == 'seen';
            overlay_name(m, it, now, true);
            local where = st.kind == 'nearby' and 'Nearby' or it.where;
            if (where ~= '') then
                imgui.SameLine(col);
                text(C.text, where);
            end
            if (heard) then
                imgui.SameLine(detail_col);
                text(C.dim, 'seen ' .. util.ago(st.t, now) .. (st.how and (' (' .. st.how .. ')') or ''));
            else
                local job = it.job_text;
                if (job ~= '' or where == '') then
                    imgui.SameLine(detail_col);
                    text(C.dim, job ~= '' and job or 'Online');
                end
                if (st.msg ~= nil) then
                    if (job == '' and where ~= '') then imgui.SameLine(detail_col); else imgui.SameLine(); end
                    text(C.recent, st.msg);
                end
            end
        end
    end
end

-- Names only: one name per line.
local function overlay_names(m, items, now)
    for _, it in ipairs(items) do
        if (it.label ~= nil) then text(C.dim, it.label); else overlay_name(m, it, now, false); end
    end
end

-- Names in a row: a line per group ("Static: Selene Bob"), wrapping when it gets long.
local function overlay_row(m, items, now)
    local size = imgui.GetFontSize();
    local max_w, gap = size * 22, size * 0.6;
    local x = nil; -- width used on the current line; nil at the start of a line
    for _, it in ipairs(items) do
        if (it.label ~= nil) then
            text(C.dim, it.label .. ':');
            x = (imgui.CalcTextSize(it.label .. ':'));
        else
            local w = (imgui.CalcTextSize(it.name));
            if (x ~= nil) then
                if (x + gap + w > max_w) then
                    x = nil;
                else
                    imgui.SameLine();
                    x = x + gap;
                end
            end
            overlay_name(m, it, now, false);
            x = (x or 0) + w;
        end
    end
end

-- Right-click the overlay: style, size, and the other overlay options.
local function overlay_menu(m, prefs, scale, show_seen)
    if (not imgui.BeginPopupContextWindow('##fl_ov_menu')) then return; end
    for _, st in ipairs(OVERLAY_STYLES) do
        if (imgui.MenuItem(st[2], nil, prefs.overlay_style == st[1])) then m.actions.set_overlay('style', st[1]); end
    end
    imgui.Separator();
    imgui.TextDisabled(('Size: %d%%'):format(math.floor(scale * 100 + 0.5)));
    if (imgui.MenuItem('Larger', nil, false, scale < 1.5)) then m.actions.set_overlay('scale', scale + 0.1); end
    if (imgui.MenuItem('Smaller', nil, false, scale > 0.7)) then m.actions.set_overlay('scale', scale - 0.1); end
    if (imgui.MenuItem('Normal size', nil, false, math.abs(scale - 1) > 0.01)) then m.actions.set_overlay('scale', 1.0); end
    imgui.Separator();
    if (imgui.MenuItem('Show friends seen recently', nil, show_seen)) then m.actions.set_overlay('seen', not show_seen); end
    if (imgui.MenuItem('Minimize to one line', nil, prefs.overlay_min == true)) then m.actions.set_ui('overlay_min', not prefs.overlay_min); end
    imgui.Separator();
    if (imgui.MenuItem('Hide overlay')) then m.actions.set_ui('overlay', false); end
    imgui.EndPopup();
end

function ui.render_overlay(m, now)
    local prefs = m.store.data.ui;
    if (not prefs.overlay or not m.me.logged_in) then return; end
    styled = prefs.theme ~= 'plain';
    local look = theme.resolve(prefs);
    C = styled and theme.palette(look) or PLAIN;
    local opacity = math.max(0.3, math.min(1.0, tonumber(prefs.opacity) or 0.92));
    local scale = math.max(0.7, math.min(1.5, tonumber(prefs.overlay_scale) or 1.0));
    local style = prefs.overlay_style;
    local show_seen = prefs.overlay_seen ~= false;

    -- Online (live or standing near you), plus friends heard from in the last 10 minutes (unless turned off).
    local online = {};
    for _, row in ipairs(build_rows(m, now)) do
        local k = row.status.kind;
        if (k == 'online' or k == 'nearby' or (show_seen and k == 'seen' and row.status.recent)) then table.insert(online, row); end
    end
    local confirmed, heard = 0, 0;
    for _, row in ipairs(online) do
        if (row.status.kind == 'seen') then heard = heard + 1; else confirmed = confirmed + 1; end
    end

    imgui.SetNextWindowPos({ 30, 240 }, ImGuiCond_FirstUseEver);
    local flags = bit.bor(ImGuiWindowFlags_NoTitleBar, ImGuiWindowFlags_AlwaysAutoResize, ImGuiWindowFlags_NoNav,
        ImGuiWindowFlags_NoFocusOnAppearing, ImGuiWindowFlags_NoScrollbar, ImGuiWindowFlags_NoResize);
    if (prefs.locked) then flags = bit.bor(flags, ImGuiWindowFlags_NoMove); end

    local pushed = styled and theme.push(opacity, look) or nil;
    local ok, err = true, nil;
    if (imgui.Begin('Friends online##fl_overlay', ui.overlay_open, flags)) then
        local scaled = push_overlay_scale(scale);
        ok, err = pcall(function ()
            if (styled) then theme.decorate(opacity, look); end
            -- Header: the button minimizes the box to this one line, or expands it again.
            local minimized = prefs.overlay_min == true;
            if (imgui.SmallButton(minimized and '+##fl_ov_size' or '-##fl_ov_size')) then
                m.actions.set_ui('overlay_min', not minimized);
            end
            if (imgui.IsItemHovered()) then imgui.SetTooltip((minimized and 'Show the list' or 'Minimize to one line') .. '. Right-click for options.'); end
            imgui.SameLine();
            if (minimized or style ~= 'full') then
                text(C.label, minimized and ('Friends online: %d'):format(confirmed) or ('%d online'):format(confirmed));
                if (heard > 0) then
                    imgui.SameLine(0, 0);
                    text(C.dim, (', %d seen'):format(heard));
                end
                if (m.relay.stale) then imgui.SameLine(); text(C.recent, 'Live status stale'); end
            else
                text(C.label, 'Friends online');
                imgui.SameLine();
                text(C.online, tostring(confirmed));
                if (heard > 0) then imgui.SameLine(); text(C.recent, ('%d seen'):format(heard)); end
                if (m.relay.stale) then imgui.SameLine(); text(C.recent, 'Live status stale'); end
            end
            if (m.cfg.enabled and m.cfg.url ~= '') then
                if (minimized) then imgui.SameLine(); end
                status_control(m, minimized and 10 or 22);
            end
            if (minimized) then return; end
            imgui.Separator();
            if (#online == 0) then
                imgui.TextDisabled(m.relay.stale and 'No recent sightings' or 'Nobody right now');
                return;
            end
            local items = overlay_sections(m, online);
            if (style == 'names') then overlay_names(m, items, now);
            elseif (style == 'row') then overlay_row(m, items, now);
            else overlay_full(m, items, now); end
        end);
        if (scaled) then imgui.PopFont(); end
        if (ok) then ok, err = pcall(overlay_menu, m, prefs, scale, show_seen); end -- normal-size menu
    end
    imgui.End();
    if (pushed ~= nil) then theme.pop(pushed); end
    if (not ok) then error(err, 0); end
end

return ui;
