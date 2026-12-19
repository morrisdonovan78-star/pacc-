-- vimp-story: co-op story, started from the phone on this server.
--
-- A player picks someone in the Story app and asks for one of two things:
--   pair: "Co-op story", the save these two share (one per pair of players, kept on snakepot; a first one is a new game)
--   mine: "Join my story", the inviter's own solo save
-- On yes, both games are told the same private 6-digit LuzLink room, who hosts (the inviter) and a one-off key that
-- lets their launcher fetch (and the host send back) that save on snakepot. The launcher closes the game, puts the
-- save in place, and opens the story with LuzLink joined to that room. This resource never touches a save itself.
--
-- data/grants.json  (written here, read by snakepot's api/story.js): key -> which save, may it upload, until when
-- data/pairs.json   (written here): who has played together and when, for the "your co-op stories" list
local RES = GetCurrentResourceName()
local S = Story
local players = {}     -- [server id] = { key = 32 hex (made by the player's game and kept there), name }
local pending = {}     -- [invited id] = { id, from, mode, untilAt }
local lastInvite = {}  -- [server id] = os.time()

local function log(fmt, ...) print(('[story] ' .. fmt):format(...)) end
local function clean(n) return (tostring(n or ''):gsub('[%c<>]', '')):sub(1, 24) end
local function hex(words) local t = {} for i = 1, words do t[i] = ('%08x'):format(math.random(0, 0xffffffff)) end return table.concat(t) end
local function readJson(f)
    local ok, v = pcall(json.decode, LoadResourceFile(RES, 'data/' .. f) or '')
    return (ok and type(v) == 'table') and v or {}
end
local function writeJson(f, v)
    if next(v) == nil then SaveResourceFile(RES, 'data/' .. f, '{}', -1) else SaveResourceFile(RES, 'data/' .. f, json.encode(v), -1) end
end
local function pairOf(k1, k2) if k1 < k2 then return k1 .. '-' .. k2 end return k2 .. '-' .. k1 end

-- The co-op stories this player has, newest first: { friend = name, last = unix time }.
local function storiesOf(key)
    local out = {}
    for pair, p in pairs(readJson('pairs.json')) do
        if type(p) == 'table' and type(p.names) == 'table' and pair:find(key, 1, true) then
            for k, n in pairs(p.names) do if k ~= key then out[#out + 1] = { friend = n, last = tonumber(p.last) or 0 } end end
        end
    end
    table.sort(out, function(a, b) return a.last > b.last end)
    return out
end

RegisterNetEvent('story:hello', function(key)
    local src = tonumber(source)
    if type(key) ~= 'string' or not key:match('^%x+$') or #key ~= 32 then return end
    players[src] = { key = key:lower(), name = clean(GetPlayerName(src)) }
    TriggerClientEvent('story:mine', src, storiesOf(players[src].key))
end)

-- In an Online Battle: no story invites to or from a fighter (saying yes closes the game, which would throw the
-- fight). vimp-battles marks them in its state file (fighters of challenges made in the game or taken from free
-- roam keep their own names); a fight name (name + _ + 6 hex) from the battles launcher counts too.
local function fighting(id)
    if (GetPlayerName(id) or ''):match('_%x%x%x%x%x%x$') then return true end
    local ok, st = pcall(function() return json.decode(LoadResourceFile('vimp-battles', 'data/state.json') or '') end)
    if ok and type(st) == 'table' and type(st.players) == 'table' then
        for _, p in ipairs(st.players) do if tonumber(p.id) == tonumber(id) and p.fighting == true then return true end end
    end
    return false
end

RegisterNetEvent('story:who', function()
    local src = tonumber(source)
    local me = players[src]
    local list = {}
    for sid, p in pairs(players) do
        if sid ~= src and GetPlayerName(sid) and not fighting(sid) then
            local together = me and readJson('pairs.json')[pairOf(me.key, p.key)] ~= nil
            list[#list + 1] = { id = sid, name = p.name, together = together == true }
        end
    end
    table.sort(list, function(a, b) return a.name:lower() < b.name:lower() end)
    TriggerClientEvent('story:who', src, list)
    if me then TriggerClientEvent('story:mine', src, storiesOf(me.key)) end
end)

RegisterNetEvent('story:invite', function(d)
    local src = tonumber(source)
    local to = type(d) == 'table' and tonumber(d.to) or nil
    local mode = type(d) == 'table' and (d.mode == 'mine' and 'mine' or 'pair') or 'pair'
    local function say(state, extra) local m = extra or {}; m.state = state; TriggerClientEvent('story:state', src, m) end
    if not players[src] then return say('failed', { why = 'Your game has not said hello yet: try again in a moment.' }) end
    if not to or to == src or not players[to] or not GetPlayerName(to) then return say('failed', { why = 'That player is not on the server.' }) end
    if fighting(src) then return say('failed', { why = 'Not during an Online Battle: invite after your fight.' }) end
    if fighting(to) then return say('failed', { why = players[to].name .. ' is in an Online Battle right now.' }) end
    if os.time() - (lastInvite[src] or 0) < S.inviteCooldown then return say('failed', { why = 'Wait a few seconds before inviting again.' }) end
    if pending[to] and pending[to].untilAt > os.time() then return say('failed', { why = players[to].name .. ' is answering another invite.' }) end
    lastInvite[src] = os.time()
    local inv = { id = hex(2), from = src, mode = mode, untilAt = os.time() + S.inviteSeconds }
    pending[to] = inv
    TriggerClientEvent('story:invited', to, { id = inv.id, from = src, name = players[src].name, mode = mode, seconds = S.inviteSeconds })
    say('asked', { name = players[to].name, mode = mode })
    log('%s invites %s (%s)', players[src].name, players[to].name, mode)
end)

local function start(host, guest, mode)
    local h, g = players[host], players[guest]
    local pair = pairOf(h.key, g.key)
    local save = mode == 'pair' and ('pair-' .. pair) or ('solo-' .. h.key .. '-' .. hex(2))
    local room = ('%06d'):format(math.random(0, 999999))
    local until_ = os.time() + S.grantHours * 3600
    local tHost, tGuest = hex(4), hex(4)
    local grants = readJson('grants.json')
    for t, v in pairs(grants) do if type(v) ~= 'table' or (tonumber(v['until']) or 0) < os.time() then grants[t] = nil end end
    grants[tHost] = { save = save, put = true, role = 'host', ['until'] = until_ }
    grants[tGuest] = { save = save, put = false, role = 'guest', ['until'] = until_ }
    writeJson('grants.json', grants)
    if mode == 'pair' then
        local ps = readJson('pairs.json')
        ps[pair] = { names = { [h.key] = h.name, [g.key] = g.name }, last = os.time() }
        writeJson('pairs.json', ps)
    end
    TriggerClientEvent('story:go', host, { room = room, role = 'host', token = tHost, mode = mode, friend = g.name, site = S.site })
    TriggerClientEvent('story:go', guest, { room = room, role = 'guest', token = tGuest, mode = mode, friend = h.name, site = S.site })
    log('story started: %s hosts %s (%s), room %s', h.name, g.name, mode, room)
end

RegisterNetEvent('story:answer', function(d)
    local src = tonumber(source)
    local inv = pending[src]
    if not inv or type(d) ~= 'table' or d.id ~= inv.id then return end
    pending[src] = nil
    local from = inv.from
    if os.time() >= inv.untilAt or not players[from] or not GetPlayerName(from) or not players[src] or fighting(src) or fighting(from) then
        TriggerClientEvent('story:state', src, { state = 'failed', why = 'That invite has run out.' })
        return
    end
    if d.yes ~= true then
        TriggerClientEvent('story:state', from, { state = 'declined', name = players[src].name })
        return
    end
    start(from, src, inv.mode)
end)

AddEventHandler('playerDropped', function()
    local src = tonumber(source)
    players[src], pending[src], lastInvite[src] = nil, nil, nil
    for to, inv in pairs(pending) do
        if inv.from == src then pending[to] = nil; TriggerClientEvent('story:state', to, { state = 'cancelled' }) end
    end
end)

log('ready: invites from the phone (key %s)', S.key)
