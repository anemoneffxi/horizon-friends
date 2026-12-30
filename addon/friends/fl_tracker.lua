--[[
* friends - passive tracking.
*
* Only reads what the game client already has: chat lines you receive, your
* party/alliance list, and players standing near you. It never sends anything
* to the game server.
--]]

local util = require('fl_util');

local tracker = {
    nearby = {},   -- name -> time last seen standing near you
};

local PC_FIRST, PC_LAST = 0x400, 0x6FF; -- player characters in the entity table
local NEARBY_YALMS = 50; -- about as far as the game draws other players

local function truthy(v)
    return v == true or (type(v) == 'number' and v ~= 0);
end

local function read_character(mm, player, zoning)
    if (player:GetLoginStatus() ~= 2) then
        return { logged_in = false };
    end
    local party = mm:GetParty();
    if (party:GetMemberIsActive(0) == 0) then return { logged_in = false, uncertain = true }; end
    local name = util.norm_name(party:GetMemberName(0));
    if (name == nil) then return { logged_in = false, uncertain = true }; end
    -- Status 4 is the game's "event" state: cutscenes and talking to NPCs.
    local in_event = false;
    pcall(function ()
        local idx = party:GetMemberTargetIndex(0);
        if (idx ~= nil and idx > 0) then
            local ent = mm:GetEntity();
            in_event = ent:GetStatus(idx) == 4 or ent:GetStatusServer(idx) == 4;
        end
    end);
    return {
        logged_in = true,
        event = in_event,
        zoning = zoning,
        name = name,
        server_id = party:GetMemberServerId(0),
        zone = party:GetMemberZone(0),
        job = player:GetMainJob(),
        lvl = player:GetMainJobLevel(),
        sjob = player:GetSubJob(),
        slvl = player:GetSubJobLevel(),
    };
end

-- The party table may be unavailable while the next area loads. Keep the
-- zoning flag even if the login state, slot, name or other reads fail.
function tracker.me(previous)
    local mm = AshitaCore:GetMemoryManager();
    local player = mm:GetPlayer();
    if (not truthy(player:GetIsZoning())) then
        local me = read_character(mm, player, false);
        -- The login and zoning flags may change a sample apart. Confirm a
        -- dropped login on the next half-second read before reporting it.
        if (not me.logged_in and previous and (previous.logged_in or previous.zoning)) then
            me.uncertain = true;
        end
        return me;
    end
    local ok, me = pcall(read_character, mm, player, true);
    if (ok and me.logged_in) then return me; end
    return { logged_in = false, uncertain = true, zoning = true };
end

function tracker.zone_name(id)
    if (id == nil or id <= 0) then return nil; end
    local ok, name = pcall(function () return AshitaCore:GetResourceManager():GetString('zones.names', id); end);
    if (ok and type(name) == 'string' and #name > 0) then return name; end
    return nil;
end

-- Chat from a friend means they're online right now.
function tracker.on_chat_packet(data, store, me, now)
    local kind, zone, sender = util.parse_chat(data);
    local k = kind and util.CHAT_KINDS[kind];
    if (k == nil) then return; end
    local name = util.norm_name(sender);
    if (name == nil or name == me.name or not store:is_friend(name)) then return; end
    local z = nil;
    if (k.local_zone) then
        z = me.zone;
    elseif (not k.no_zone and zone > 0 and tracker.zone_name(zone) ~= nil) then
        z = zone; -- LandSandBoat puts the sender's zone in this field
    end
    store:seen(name, { how = k.how, zone = z }, now);
end

-- Party/alliance members and players near you. Called every couple of seconds.
function tracker.scan(store, me, now)
    local mm = AshitaCore:GetMemoryManager();
    local party = mm:GetParty();
    for i = 1, 17 do
        if (party:GetMemberIsActive(i) ~= 0) then
            local name = util.norm_name(party:GetMemberName(i));
            if (name ~= nil and store:is_friend(name)) then
                local zone = party:GetMemberZone(i);
                store:seen(name, {
                    how = 'party',
                    zone = (zone ~= nil and zone > 0) and zone or nil,
                    job = party:GetMemberMainJob(i),
                    lvl = party:GetMemberMainJobLevel(i),
                    sjob = party:GetMemberSubJob(i),
                    slvl = party:GetMemberSubJobLevel(i),
                }, now);
            end
        end
    end

    if (me.zoning) then return; end
    -- Players near you: only ones the game has drawn (they have a model on screen), and
    -- within 50 yalms, so this is no more than you could see by looking around.
    local ent = mm:GetEntity();
    local max_sq = NEARBY_YALMS * NEARBY_YALMS; -- the game keeps distances squared
    for i = PC_FIRST, PC_LAST do
        local close = false;
        if (ent:GetActorPointer(i) ~= 0) then
            local ok, d = pcall(function () return ent:GetDistance(i); end);
            close = ok and type(d) == 'number' and d <= max_sq;
        end
        if (close) then
            local name = util.norm_name(ent:GetName(i));
            if (name ~= nil and name ~= me.name and store:is_friend(name)) then
                tracker.nearby[name] = now;
                store:seen(name, { how = 'nearby', zone = me.zone }, now);
            end
        end
    end
end

return tracker;
