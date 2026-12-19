-- Online Battles, the player's side. It only carries out what the server says (move, freeze, heal, arm, count
-- down, show the score, ghost the others). It decides nothing and reports nothing that could win a fight: the
-- result comes from the server's own records alone. Every loop here sleeps unless a fight needs it, so a player
-- who is not near one pays nothing for it.

local B = Battles
local function ui(msg) SendNUIMessage(msg) end
local function call(name, ...)
    local f = _G[name]
    if not f then return nil end
    local ok, r = pcall(f, ...)
    return ok and r or nil
end

local function worldUp()
    local ped = PlayerPedId()
    return ped ~= 0 and not GetIsLoadingScreenActive() and IsScreenFadedIn()
end

local fighting = nil      -- the current round's data while in a battle
local inFight = false     -- this player is one of a battle's two fighters (from hello to the end)
local oppId = nil         -- the opponent's server id
local onFightStart = function() end   -- set below: closes the challenge menu if it is open

-- ---- arriving ------------------------------------------------------------------------------------------------
-- The server says hello until this game answers ready (the first one can arrive before this script runs).
local helloWaiting, readySent = false, false
RegisterNetEvent('battles:hello', function(info)
    inFight = true
    onFightStart()
    ui({ kind = 'hello', opponent = info.opponent, money = info.money })
    if readySent then TriggerServerEvent('battles:ready') return end
    if helloWaiting then return end
    helloWaiting = true
    CreateThread(function()
        local since = nil
        while true do
            if worldUp() then
                since = since or GetGameTimer()
                if GetGameTimer() - since > 3000 then break end
            else
                since = nil
            end
            Wait(250)
        end
        helloWaiting, readySent = false, true
        TriggerServerEvent('battles:ready')
    end)
end)

-- ---- voice ---------------------------------------------------------------------------------------------------
-- VI-MP hands each resource's voice settings over whole, so the distance the 'voice' resource uses is set here
-- too; otherwise this script's default would shrink everyone's range after a battle.
local function voiceRange()
    local r = tonumber(GetConvar('voice_range', '15')) or 15
    if r < 1 then r = 1 elseif r > 100 then r = 100 end
    return r + 0.0
end
local function voiceTo(id)
    if not MumbleSetVoiceTarget then return end
    MumbleSetTalkerProximity(voiceRange())
    MumbleClearVoiceTargetPlayers(1)
    if id then
        MumbleAddVoiceTargetPlayerByServerId(1, tonumber(id))
        MumbleSetVoiceTarget(1)
    else
        MumbleClearVoiceTarget(1)
        MumbleSetVoiceTarget(0)
    end
end
RegisterNetEvent('battles:voice', function(id)
    oppId = tonumber(id)
    local ok, err = pcall(voiceTo, id)
    if not ok then print('battles: voice ' .. tostring(err)) end
end)

-- ---- placing -------------------------------------------------------------------------------------------------
-- The ground under a fight spot point: the server knows only the spot's height, so the game finds the real ground
-- there (within 10 m of it, so a roof or a tunnel is never picked).
local function groundAt(x, y, z)
    for _ = 1, 15 do
        RequestCollisionAtCoord(x, y, z)
        local ok, gz = GetGroundZFor_3dCoord(x, y, z + 5.0)
        if ok and gz and gz ~= 0.0 and math.abs(gz - z) < 10.0 then return gz + 1.0 end
        Wait(100)
    end
    return z
end
local function placeAt(sp)
    local deadline = GetGameTimer() + 15000
    while IsEntityDead(PlayerPedId()) and GetGameTimer() < deadline do Wait(100) end
    local ped = PlayerPedId()
    local x, y = sp.x + 0.0, sp.y + 0.0
    local z = groundAt(x, y, sp.z + 0.0)
    SetEntityCoords(ped, x, y, z)
    SetEntityHeading(ped, (sp.heading or 0.0) + 0.0)
    FreezeEntityPosition(ped, true)
    return ped
end

-- Waiting for the other player: stand frozen on your own spot at the fight's place until the countdown.
RegisterNetEvent('battles:park', function(p)
    inFight = true
    CreateThread(function()
        placeAt(p.spawn)
        ui({ kind = 'waiting', opponent = p.opponent, money = p.money })
    end)
end)

-- Keeps the fight gun in hand for the whole fight (a saved game still carries its own guns, and VI-MP gives
-- scripts no way to take them away). If the game will not switch, the server's warning still gives time.
local keepGunFor, keepGunTold = nil, false
CreateThread(function()
    while true do
        if keepGunFor then
            local ok, why = pcall(SetCurrentPedWeapon, PlayerPedId(), keepGunFor, true)
            if not ok and not keepGunTold then keepGunTold = true; print(('battles: cannot keep the fight gun in hand: %s'):format(tostring(why))) end
            Wait(250)
        else
            Wait(500)
        end
    end
end)

RegisterNetEvent('battles:round', function(r)
    fighting, inFight = r, true
    keepGunFor = r.weapon
    if r.opponentId then oppId = tonumber(r.opponentId) end
    CreateThread(function()
        local ped = placeAt(r.spawn)
        -- Same health and the same gun for both.
        local max = call('GetEntityMaxHealth', ped) or call('GetPedMaxHealth', ped)
        if max and max > 0 then call('SetEntityHealth', ped, max) end
        call('SetPedArmour', ped, 0)
        local ok, why = GiveWeaponToPed(ped, r.weapon, r.ammo)
        if not ok then print(('battles: the fight weapon was not given: %s'):format(tostring(why))) end
        ui({ kind = 'round', round = r.round, me = r.me, them = r.them, opponent = r.opponent, money = r.money })
        for n = r.countdown, 1, -1 do
            ui({ kind = 'count', n = n })
            RequestCollisionAtCoord(r.spawn.x + 0.0, r.spawn.y + 0.0, r.spawn.z + 0.0)
            Wait(1000)
        end
        FreezeEntityPosition(PlayerPedId(), false)
        ui({ kind = 'count', n = 0 })
    end)
end)

RegisterNetEvent('battles:roundover', function(r) ui({ kind = 'roundover', result = r.result, me = r.me, them = r.them, why = r.why }) end)

-- While the server judges a rule break, both fighters stand still.
RegisterNetEvent('battles:freeze', function(on)
    FreezeEntityPosition(PlayerPedId(), on and true or false)
    if on then ui({ kind = 'judging' }) end
end)

RegisterNetEvent('battles:warn', function(seconds) ui({ kind = 'warn', seconds = seconds }) end)
-- Holding another gun: the server counts it as a rule break only if it is still out after the grace time.
RegisterNetEvent('battles:weaponwarn', function(seconds) ui({ kind = 'weaponwarn', seconds = seconds }) end)

local trackTo = nil
RegisterNetEvent('battles:over', function(result, side, money)
    keepGunFor, fighting, inFight, oppId, trackTo = nil, nil, false, nil, nil
    pcall(voiceTo, nil)
    FreezeEntityPosition(PlayerPedId(), false)
    ui({ kind = 'over', result = result, side = side, money = money })
end)

-- ---- during a round --------------------------------------------------------------------------------------------
-- The fenced circle, as a distance readout.
CreateThread(function()
    while true do
        Wait(500)
        if fighting then
            local p = GetEntityCoords(PlayerPedId())
            local c = fighting.center
            local dx, dy = p.x - c.x, p.y - c.y
            ui({ kind = 'edge', left = math.floor(fighting.radius - math.sqrt(dx * dx + dy * dy)) })
        end
    end
end)

-- The opponent tracker: the server sends where they are (first seconds of a round, and just after they fire);
-- this turns it into an arrow relative to where the camera looks, and a distance.
RegisterNetEvent('battles:track', function(p)
    trackTo = p or nil
    if not p then ui({ kind = 'track', off = true }) end
end)
CreateThread(function()
    while true do
        if trackTo and fighting then
            local me = GetEntityCoords(PlayerPedId())
            local dx, dy = trackTo.x - me.x, trackTo.y - me.y
            local bearing = math.deg(math.atan(-dx, dy))          -- the game's heading of the line to them
            local cam = call('GetGameplayCamRot', 2)
            local yaw = (cam and cam.z) or call('GetEntityHeading', PlayerPedId()) or 0.0
            ui({ kind = 'track', deg = yaw - bearing, dist = math.floor(math.sqrt(dx * dx + dy * dy)), shot = trackTo.shot })
            Wait(100)
        else
            Wait(250)
        end
    end
end)

-- Firing shows you on the opponent's tracker for a moment (a miss is otherwise invisible to the server).
CreateThread(function()
    local last = 0
    while true do
        if fighting then
            if call('IsPedShooting', PlayerPedId()) and GetGameTimer() - last > 700 then
                last = GetGameTimer()
                TriggerServerEvent('battles:shot')
            end
            Wait(0)
        else
            Wait(500)
        end
    end
end)

-- ---- ghosts --------------------------------------------------------------------------------------------------
-- Fighters and everyone else see each other see-through and pass through each other (cars too). The server
-- cancels any damage between them as well; this is how it looks and feels.
local ghostIds = {}
RegisterNetEvent('battles:ghosts', function(list)
    ghostIds = {}
    for _, id in ipairs(list or {}) do ghostIds[tonumber(id)] = true end
end)
local function ghostPeds()
    local peds, me = {}, call('PlayerId')
    if inFight then
        local opp = oppId and GetPlayerFromServerId(oppId) or -1
        for _, pl in ipairs(GetActivePlayers() or {}) do
            if pl ~= me and pl ~= opp then
                local ped = GetPlayerPed(pl)
                if ped and ped ~= 0 then peds[#peds + 1] = ped end
            end
        end
    else
        for sid in pairs(ghostIds) do
            local pl = GetPlayerFromServerId(sid)
            if pl and pl ~= -1 and pl ~= me then
                local ped = GetPlayerPed(pl)
                if ped and ped ~= 0 then peds[#peds + 1] = ped end
            end
        end
    end
    return peds
end
CreateThread(function()
    local shown = {}
    while true do
        local peds = ghostPeds()
        if #peds == 0 then
            for e in pairs(shown) do call('ResetEntityAlpha', e) end
            shown = {}
            Wait(500)
        else
            local ents, now = {}, {}
            for _, ped in ipairs(peds) do
                ents[#ents + 1] = ped
                local v = call('GetVehiclePedIsIn', ped, false)
                if v and v ~= 0 then ents[#ents + 1] = v end
            end
            for _, e in ipairs(ents) do
                now[e] = true
                if not shown[e] then call('SetEntityAlpha', e, B.ghostAlpha, false) end
            end
            for e in pairs(shown) do if not now[e] then call('ResetEntityAlpha', e) end end
            shown = now
            -- No collision has to be asked for every frame; the list is rebuilt four times a second.
            local untilT = GetGameTimer() + 250
            while GetGameTimer() < untilT do
                local myPed = PlayerPedId()
                local myCar = call('GetVehiclePedIsIn', myPed, false)
                for _, e in ipairs(ents) do
                    call('SetEntityNoCollisionEntity', myPed, e, true)
                    if myCar and myCar ~= 0 then call('SetEntityNoCollisionEntity', myCar, e, true) end
                end
                Wait(0)
            end
        end
    end
end)

-- A spectator inside a fight's circle is moved back to its edge (with their car, if driving).
RegisterNetEvent('battles:keepout', function(a)
    if inFight then return end
    local ped = PlayerPedId()
    local p = GetEntityCoords(ped)
    local dx, dy = p.x - a.x, p.y - a.y
    local d = math.sqrt(dx * dx + dy * dy)
    if d >= a.r then return end
    if d < 0.5 then dx, dy, d = 1.0, 0.0, 1.0 end
    local x, y = a.x + dx / d * (a.r + 2.0), a.y + dy / d * (a.r + 2.0)
    local car = call('GetVehiclePedIsIn', ped, false)
    local ent = (car and car ~= 0) and car or ped
    local ok, gz = GetGroundZFor_3dCoord(x, y, p.z + 5.0)
    SetEntityCoords(ent, x, y, (ok and gz and math.abs(gz - p.z) < 15.0) and (gz + 1.0) or p.z)
    ui({ kind = 'keepout' })
end)

-- ---- challenges made in the game ----------------------------------------------------------------------------
-- Look at a player near you (or pick one in the Battles app on the phone), choose a stake, and they get a pop-up.
-- Once they accept, snakepot.com opens in each player's browser straight on that challenge to stake from their own
-- wallet; the game never touches money. The fight starts by itself once both stakes are in.
local menuOpen = false
local aimed = nil          -- { id = server id, name } of the player in front of the camera, nearby
local incoming = nil       -- { id, from, name, usd, untilAt } a challenge waiting for this player's answer
local staking = nil        -- { id, url, usd, name, untilAt, opened } a challenge both accepted, being staked

local function openMenu(target)
    if inFight then return end
    menuOpen = true
    SetNuiFocus(true, true)
    TriggerServerEvent('battles:who')
    ui({ kind = 'menu', open = true, target = target or aimed, incoming = incoming, staking = staking,
         amounts = B.invite.amounts, minUsd = B.invite.minUsd, maxUsd = B.invite.maxUsd })
end
local function closeMenu()
    menuOpen = false
    SetNuiFocus(false, false)
    ui({ kind = 'menu', open = false })
end
onFightStart = function() if menuOpen then closeMenu() end; aimed = nil; ui({ kind = 'aim', target = false }) end
AddEventHandler('battles:openMenu', function() openMenu(nil) end)     -- the phone's Battles app
RegisterCommand('battles_menu', function() if menuOpen then closeMenu() else openMenu(nil) end end, false)
RegisterKeyMapping('battles_menu', 'Online Battles: challenge a player', 'keyboard', B.invite.key)

RegisterNUICallback('close', function(_, cb) closeMenu(); cb('ok') end)
RegisterNUICallback('challenge', function(d, cb)
    TriggerServerEvent('battles:invite', { to = tonumber(d.to), usd = tonumber(d.usd) })
    cb('ok')
end)
RegisterNUICallback('answer', function(d, cb)
    if incoming and d.id == incoming.id then TriggerServerEvent('battles:answer', { id = incoming.id, yes = d.yes == true }) end
    incoming = nil
    cb('ok')
end)
RegisterNUICallback('reopen', function(_, cb)
    if staking and staking.url then ui({ kind = 'openurl', url = staking.url }) end
    cb('ok')
end)

RegisterNetEvent('battles:who', function(list)
    -- Distances for players this game can see; the rest are just far away.
    local me = GetEntityCoords(PlayerPedId())
    for _, p in ipairs(type(list) == 'table' and list or {}) do
        local pl = GetPlayerFromServerId(p.id)
        local ped = pl and pl ~= -1 and GetPlayerPed(pl) or 0
        if ped ~= 0 then p.m = math.floor(#(GetEntityCoords(ped) - me)) end
    end
    ui({ kind = 'who', list = list })
end)
RegisterNetEvent('battles:invited', function(inv)
    incoming = { id = inv.id, from = inv.from, name = inv.name, usd = inv.usd, untilAt = GetGameTimer() + (inv.seconds or 30) * 1000 }
    ui({ kind = 'invited', invite = inv, key = B.invite.key })
end)
RegisterNetEvent('battles:invitestate', function(s)
    if incoming and s.id == incoming.id and s.state ~= 'asked' then incoming = nil end
    if s.state == 'link' then
        local first = not (staking and staking.id == s.id and staking.opened)
        staking = { id = s.id, url = s.url, usd = s.usd, name = s.name, opened = true }
        if first then ui({ kind = 'openurl', url = s.url }) end        -- snakepot.com, straight on this challenge
    elseif s.state == 'cancelled' or s.state == 'live' or s.state == 'failed' then
        if staking and staking.id == s.id then staking = nil end
    end
    ui({ kind = 'invitestate', s = s })
end)

-- Who is in front of the camera: the nearest other player within reach and a narrow cone, checked 5 times a second
-- (and not at all in a fight, a menu or a vehicle).
CreateThread(function()
    while true do
        local wait = 200
        local found = nil
        if not inFight and not menuOpen and worldUp() and not IsPauseMenuActive() then
            local ped = PlayerPedId()
            if not IsPedInAnyVehicle(ped, false) then
                local me = GetEntityCoords(ped)
                local rot = call('GetGameplayCamRot', 2)
                local yaw = (rot and rot.z) or GetEntityHeading(ped)
                local best = B.invite.lookMetres + 0.0
                for _, pl in ipairs(GetActivePlayers()) do
                    if pl ~= PlayerId() then
                        local op = GetPlayerPed(pl)
                        if op ~= 0 then
                            local p = GetEntityCoords(op)
                            local dx, dy = p.x - me.x, p.y - me.y
                            local d = math.sqrt(dx * dx + dy * dy)
                            if d < best and d > 0.5 then
                                local bearing = math.deg(math.atan(-dx, dy))
                                local off = ((yaw - bearing + 540) % 360) - 180
                                if math.abs(off) < B.invite.lookDegrees then
                                    best = d
                                    found = { id = GetPlayerServerId(pl), name = GetPlayerName(pl) }
                                end
                            end
                        end
                    end
                end
            end
        else
            wait = 500
        end
        local was = aimed and aimed.id
        aimed = found
        if (found and found.id) ~= was then ui({ kind = 'aim', target = found, key = B.invite.key }) end
        Wait(wait)
    end
end)

-- Back out of the menu with Esc / Backspace like any game menu.
RegisterNUICallback('escape', function(_, cb) closeMenu(); cb('ok') end)
