--[[
* friends - "game-style" window theme.
*
* A dark translucent panel, a thin pale beveled border, a soft sheen at the top and
* shadowed text, so the window sits in with the game's own menus. Comes in several
* colors, plus a custom tint. All drawn with ImGui; no game art is copied or bundled.
--]]

local imgui = require('imgui');

local theme = {};

-- Each color: a dark background, an accent for buttons and tabs, a pale tone for borders,
-- and the heading and dim-text colors. Everything else is worked out from these.
theme.presets = {
    { id = 'navy',     name = 'Navy (default)', bg = { 0.05, 0.08, 0.19 }, accent = { 0.28, 0.40, 0.70 }, light = { 0.72, 0.80, 0.94 }, heading = { 0.68, 0.80, 0.98 }, dim = { 0.60, 0.66, 0.78 } },
    { id = 'midnight', name = 'Midnight',       bg = { 0.03, 0.04, 0.07 }, accent = { 0.30, 0.36, 0.50 }, light = { 0.62, 0.68, 0.80 }, heading = { 0.74, 0.80, 0.92 }, dim = { 0.58, 0.62, 0.70 } },
    { id = 'crimson',  name = 'Crimson',        bg = { 0.17, 0.04, 0.06 }, accent = { 0.62, 0.22, 0.24 }, light = { 0.94, 0.74, 0.72 }, heading = { 0.98, 0.78, 0.72 }, dim = { 0.78, 0.62, 0.62 } },
    { id = 'forest',   name = 'Forest',         bg = { 0.04, 0.13, 0.07 }, accent = { 0.24, 0.52, 0.32 }, light = { 0.74, 0.92, 0.76 }, heading = { 0.76, 0.96, 0.78 }, dim = { 0.62, 0.76, 0.64 } },
    { id = 'bronze',   name = 'Bronze',         bg = { 0.15, 0.10, 0.04 }, accent = { 0.62, 0.46, 0.20 }, light = { 0.95, 0.85, 0.62 }, heading = { 1.00, 0.88, 0.62 }, dim = { 0.80, 0.72, 0.58 } },
    { id = 'violet',   name = 'Violet',         bg = { 0.11, 0.05, 0.18 }, accent = { 0.46, 0.30, 0.70 }, light = { 0.84, 0.76, 0.96 }, heading = { 0.86, 0.78, 1.00 }, dim = { 0.70, 0.64, 0.80 } },
    { id = 'teal',     name = 'Teal',           bg = { 0.03, 0.12, 0.14 }, accent = { 0.20, 0.50, 0.54 }, light = { 0.70, 0.92, 0.94 }, heading = { 0.72, 0.94, 0.96 }, dim = { 0.60, 0.74, 0.76 } },
    { id = 'slate',    name = 'Slate',          bg = { 0.09, 0.09, 0.10 }, accent = { 0.42, 0.43, 0.46 }, light = { 0.80, 0.80, 0.82 }, heading = { 0.90, 0.90, 0.92 }, dim = { 0.66, 0.66, 0.68 } },
};
theme.DEFAULT_TINT = { 0.30, 0.45, 0.80 };

local by_id = {};
for _, p in ipairs(theme.presets) do by_id[p.id] = p; end

local WHITE, GREY = { 1, 1, 1 }, { 0.66, 0.66, 0.66 };

local function mix(a, b, t) return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t }; end
local function scale(c, k) return { math.min(1, c[1] * k), math.min(1, c[2] * k), math.min(1, c[3] * k) }; end
local function rgba(c, a) return { c[1], c[2], c[3], a }; end

local function valid_tint(c)
    if (type(c) ~= 'table') then return nil; end
    for i = 1, 3 do
        if (type(c[i]) ~= 'number' or c[i] ~= c[i] or c[i] < 0 or c[i] > 1) then return nil; end
    end
    return c;
end

-- A custom color. Any color works: the window is a dark shade of it, buttons a middle
-- shade and borders a pale one, so text stays readable even if you pick something bright.
function theme.from_tint(c)
    c = valid_tint(c) or theme.DEFAULT_TINT;
    local top = math.max(c[1], c[2], c[3], 0.05);
    local hue = { c[1] / top, c[2] / top, c[3] / top };
    return {
        id = 'custom', name = 'Custom',
        bg = scale(hue, 0.18),
        accent = mix(scale(hue, 0.62), { 0.5, 0.5, 0.5 }, 0.15),
        light = mix(hue, WHITE, 0.62),
        heading = mix(hue, WHITE, 0.55),
        dim = mix(GREY, hue, 0.2),
    };
end

-- The color to use for the window settings (ui.color, ui.custom_color).
local cache = { key = nil, preset = nil };
function theme.resolve(prefs)
    local id = prefs and prefs.color or 'navy';
    if (id ~= 'custom') then return by_id[id] or by_id.navy; end
    local c = valid_tint(prefs.custom_color) or theme.DEFAULT_TINT;
    local key = ('%.3f,%.3f,%.3f'):format(c[1], c[2], c[3]);
    if (cache.key ~= key) then cache.key, cache.preset = key, theme.from_tint(c); end
    return cache.preset;
end

function theme.name(id)
    if (id == 'custom') then return 'Custom'; end
    return (by_id[id] or by_id.navy).name;
end

function theme.find(text)
    text = tostring(text or ''):lower();
    if (text == 'custom') then return 'custom'; end
    if (by_id[text] ~= nil) then return text; end
    return nil;
end

-- Text colors for the window: headings and dim text follow the chosen color, the status
-- colors (online, seen recently, errors...) stay the same so they read the same everywhere.
local palettes = setmetatable({}, { __mode = 'k' });
function theme.palette(p)
    local out = palettes[p];
    if (out == nil) then
        out = {
            text    = { 0.93, 0.94, 0.97, 1.00 },
            dim     = rgba(p.dim, 1.00),
            label   = rgba(p.heading, 1.00),
            online  = { 0.56, 0.96, 0.56, 1.00 },
            nearby  = { 0.55, 0.90, 0.98, 1.00 },
            recent  = { 1.00, 0.88, 0.45, 1.00 },
            offline = rgba(mix(p.dim, WHITE, 0.05), 1.00),
            pending = rgba(scale(p.dim, 0.87), 1.00),
            error   = { 1.00, 0.52, 0.52, 1.00 },
            request = rgba(mix(p.heading, { 0.62, 0.80, 1.00 }, 0.5), 1.00),
        };
        palettes[p] = out;
    end
    return out;
end
theme.colors = theme.palette(by_id.navy); -- the default, for anything that doesn't pick one

local function vars()
    return {
        { ImGuiStyleVar_WindowRounding, 6 },
        { ImGuiStyleVar_WindowBorderSize, 1.5 },
        { ImGuiStyleVar_WindowPadding, { 12, 10 } },
        { ImGuiStyleVar_FrameRounding, 3 },
        { ImGuiStyleVar_FrameBorderSize, 1 },
        { ImGuiStyleVar_FramePadding, { 6, 2 } },
        { ImGuiStyleVar_ItemSpacing, { 6, 5 } },
        { ImGuiStyleVar_CellPadding, { 6, 3 } },
        { ImGuiStyleVar_TabRounding, 3 },
    };
end

local function colors(p, a)
    local bg, acc, light, pal = p.bg, p.accent, p.light, theme.palette(p);
    return {
        { ImGuiCol_WindowBg,             rgba(bg, 0.90 * a) },
        { ImGuiCol_PopupBg,              rgba(scale(bg, 0.95), 0.97) },
        { ImGuiCol_Border,               rgba(light, 0.85) },
        { ImGuiCol_Text,                 pal.text },
        { ImGuiCol_TextDisabled,         pal.dim },
        { ImGuiCol_FrameBg,              rgba(scale(bg, 0.45), 0.85) },
        { ImGuiCol_FrameBgHovered,       rgba(mix(bg, acc, 0.30), 0.90) },
        { ImGuiCol_FrameBgActive,        rgba(mix(bg, acc, 0.45), 0.95) },
        { ImGuiCol_Button,               rgba(mix(bg, acc, 0.22), 0.90) },
        { ImGuiCol_ButtonHovered,        rgba(mix(bg, acc, 0.65), 1.00) },
        { ImGuiCol_ButtonActive,         rgba(acc, 1.00) },
        { ImGuiCol_Header,               rgba(scale(acc, 0.85), 0.35) },
        { ImGuiCol_HeaderHovered,        rgba(acc, 0.40) },
        { ImGuiCol_HeaderActive,         rgba(mix(acc, light, 0.15), 0.50) },
        { ImGuiCol_Tab,                  rgba(mix(bg, acc, 0.12), 0.85) },
        { ImGuiCol_TabHovered,           rgba(mix(bg, acc, 0.75), 1.00) },
        { ImGuiCol_TabSelected,          rgba(mix(bg, acc, 0.50), 1.00) },
        { ImGuiCol_TabSelectedOverline,  rgba(light, 1.00) },
        { ImGuiCol_TableHeaderBg,        { 0.00, 0.00, 0.00, 0.00 } },
        { ImGuiCol_TableBorderLight,     rgba(light, 0.22) },
        { ImGuiCol_TableRowBg,           { 0.00, 0.00, 0.00, 0.00 } },
        { ImGuiCol_TableRowBgAlt,        { 1.00, 1.00, 1.00, 0.03 } },
        { ImGuiCol_Separator,            rgba(light, 0.45) },
        { ImGuiCol_CheckMark,            rgba(mix(light, WHITE, 0.5), 1.00) },
        { ImGuiCol_SliderGrab,           rgba(mix(acc, light, 0.5), 1.00) },
        { ImGuiCol_SliderGrabActive,     rgba(mix(acc, light, 0.8), 1.00) },
        { ImGuiCol_ScrollbarBg,          { 0.00, 0.00, 0.00, 0.00 } },
        { ImGuiCol_ScrollbarGrab,        rgba(acc, 0.60) },
        { ImGuiCol_ResizeGrip,           rgba(light, 0.25) },
        { ImGuiCol_ResizeGripHovered,    rgba(light, 0.50) },
    };
end

-- Push the theme before imgui.Begin. Returns what theme.pop needs after imgui.End.
function theme.push(opacity, p)
    p = p or by_id.navy;
    local v, c = vars(), colors(p, opacity);
    for _, s in ipairs(v) do imgui.PushStyleVar(s[1], s[2]); end
    for _, s in ipairs(c) do imgui.PushStyleColor(s[1], s[2]); end
    return { vars = #v, colors = #c };
end

function theme.pop(pushed)
    imgui.PopStyleColor(pushed.colors);
    imgui.PopStyleVar(pushed.vars);
end

-- Call right after imgui.Begin: top sheen + inner dark line for a beveled frame.
function theme.decorate(opacity, p)
    p = p or by_id.navy;
    local x, y = imgui.GetWindowPos();
    local w, h = imgui.GetWindowSize();
    local dl = imgui.GetWindowDrawList();
    local u32 = imgui.ColorConvertFloat4ToU32;
    local sheen = mix(p.accent, p.light, 0.3);
    local glow = u32(rgba(sheen, 0.22 * opacity));
    local clear = u32(rgba(sheen, 0.00));
    dl:AddRectFilledMultiColor({ x + 2, y + 6 }, { x + w - 2, y + math.min(h - 6, 64) }, glow, glow, clear, clear);
    dl:AddRect({ x + 3, y + 3 }, { x + w - 3, y + h - 3 }, u32(rgba(scale(p.bg, 0.2), 0.85 * opacity)), 4, 0, 1);
end

-- Text with a 1px drop shadow, like the game's menu text.
local shadow = nil;
function theme.text(color, text)
    pcall(function ()
        shadow = shadow or imgui.ColorConvertFloat4ToU32({ 0.0, 0.0, 0.0, 0.85 });
        local cx, cy = imgui.GetCursorScreenPos();
        imgui.GetWindowDrawList():AddText({ cx + 1, cy + 1 }, shadow, text);
    end);
    imgui.TextColored(color, text);
end

return theme;
