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
local keepGunFor, keepGunTold = nil, false   -- the fight gun, kept in hand from parking to the end
local holdFire = false    -- parked or counting down: no shooting or aiming yet
local spotNow, healthNow = nil, nil   -- where this fighter was put, and the round's health (for a character switch)
local ownMaxHealth = nil  -- this player's own full health, put back when the battle ends

-- What this game says when ready: its player's full health (the server gives both fighters the lower one).
local function readyInfo()
    local ped = PlayerPedId()
    local h = call('GetEntityMaxHealth', ped) or call('GetPedMaxHealth', ped)
    if h and h > 0 and not ownMaxHealth then ownMaxHealth = h end
    return { maxHealth = ownMaxHealth or h }
end

-- ---- arriving ------------------------------------------------------------------------------------------------
-- The server says hello until this game answers ready (the first one can arrive before this script runs).
local helloWaiting, readySent = false, false
RegisterNetEvent('battles:hello', function(info)
    inFight = true
    onFightStart()
    ui({ kind = 'hello', opponent = info.opponent, myName = info.myName, money = info.money, toWin = info.toWin })
    if readySent then TriggerServerEvent('battles:ready', readyInfo()) return end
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
        TriggerServerEvent('battles:ready', readyInfo())
    end)
end)

-- ---- no shooting before FIGHT, no police or NPCs during a battle -------------------------------------------
-- From parking to FIGHT the game will not fire or aim (the server also cancels any hit then, and counts a shot in
-- the countdown as cheating). For the whole battle: no wanted level, police and every NPC ignore the fighter, and
-- no new pedestrians are made around them (an NPC must never hurt or kill a fighter). The game's own settings come
-- back at the end. Every frame during a battle (the per-frame NPC density needs it); twice a second otherwise.
CreateThread(function()
    local controls = {}
    for _, n in ipairs({ 'INPUT_ATTACK', 'INPUT_ATTACK2', 'INPUT_AIM', 'INPUT_VEH_ATTACK', 'INPUT_VEH_ATTACK2',
                         'INPUT_MELEE_ATTACK_LIGHT', 'INPUT_MELEE_ATTACK_HEAVY', 'INPUT_MELEE_ATTACK_ALTERNATE' }) do
        controls[#controls + 1] = GetHashKey(n)
    end
    -- Switching character (Jason / Lucia) mid-battle would swap the body: its keys are held for the whole battle.
    local switchKeys = {}
    for _, n in ipairs({ 'INPUT_CHARACTER_WHEEL', 'INPUT_SELECT_CHARACTER_MICHAEL', 'INPUT_SELECT_CHARACTER_FRANKLIN',
                         'INPUT_SELECT_CHARACTER_TREVOR', 'INPUT_SELECT_CHARACTER_MULTIPLAYER' }) do
        switchKeys[#switchKeys + 1] = GetHashKey(n)
    end
    local lastPed, restoring = nil, false
    local copsOff, maxWanted, lastCops = false, nil, 0
    while true do
        if inFight then
            if holdFire then
                call('DisablePlayerFiring', PlayerId(), true)
                for _, k in ipairs(controls) do call('DisableControlAction', 0, k, true) end
            end
            if not copsOff then maxWanted = call('GetMaxWantedLevel'); copsOff = true end
            for _, k in ipairs(switchKeys) do call('DisableControlAction', 0, k, true) end
            -- If the character changed anyway: once the switch is over, the new body goes back onto the fighter's
            -- spot with the fight gun and the round's health (frozen if it is not FIGHT yet).
            local ped = PlayerPedId()
            if lastPed and ped ~= lastPed and not restoring then
                restoring = true
                CreateThread(function()
                    local give = GetGameTimer() + 20000
                    while GetGameTimer() < give and (call('IsPlayerSwitchInProgress') or not worldUp()) do Wait(100) end
                    local p = PlayerPedId()
                    print('battles: the character changed during the battle: put back on the spot with the fight setup')
                    if spotNow and inFight then
                        SetEntityCoords(p, spotNow.x, spotNow.y, spotNow.z)
                        if spotNow.heading then SetEntityHeading(p, spotNow.heading + 0.0) end
                        FreezeEntityPosition(p, holdFire)
                    end
                    if keepGunFor then pcall(GiveWeaponToPed, p, keepGunFor, 250) end
                    if healthNow then call('SetEntityMaxHealth', p, healthNow); call('SetPedMaxHealth', p, healthNow); call('SetEntityHealth', p, healthNow) end
                    lastPed, restoring = PlayerPedId(), false
                end)
            elseif not restoring then
                lastPed = ped
            end
            call('SetPedDensityMultiplierThisFrame', 0.0)
            call('SetScenarioPedDensityMultiplierThisFrame', 0.0, 0.0)
            call('SetVehicleDensityMultiplierThisFrame', 0.0)          -- no NPC traffic driving through a fight
            call('SetRandomVehicleDensityMultiplierThisFrame', 0.0)
            call('SetParkedVehicleDensityMultiplierThisFrame', 0.0)
            if GetGameTimer() - lastCops > 250 then
                lastCops = GetGameTimer()
                call('ClearPlayerWantedLevel', PlayerId())
                call('SetMaxWantedLevel', 0)
                call('SetPoliceIgnorePlayer', PlayerId(), true)
                call('SetEveryoneIgnorePlayer', PlayerId(), true)
            end
            Wait(0)
        else
            lastPed, spotNow, healthNow = nil, nil, nil
            if copsOff then
                copsOff = false
                call('SetPoliceIgnorePlayer', PlayerId(), false)
                call('SetEveryoneIgnorePlayer', PlayerId(), false)
                call('SetMaxWantedLevel', (type(maxWanted) == 'number' and maxWanted > 0) and maxWanted or 5)
            end
            Wait(500)
        end
    end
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
-- Putting a fighter on solid, open ground at a point the game may not have loaded yet. In order: move there and
-- hold still while the world's collision loads; find the floor near the spot's height (never a roof above it or a
-- tunnel below it); check a body-sized space there is empty (no lounger, chair, bin, car, wall or tree), else step
-- to the nearest empty point within 5 m (the server expects each fighter within 6 m of their point); let the body
-- settle onto the floor; only then freeze. Every step is written to the VI-MP log as "battles: place ...".
local CLEAR_FLAGS = 1 + 2 + 16 + 256   -- the map, vehicles, objects, plants
local shapeTests = true                -- off after the first answer that is not understood (then floor only)
local function plog(fmt, ...) print(('battles: place ' .. fmt):format(...)) end

local function waitForCollision(ped, x, y, z)
    local t0 = GetGameTimer()
    while GetGameTimer() - t0 < 8000 do
        call('RequestCollisionAtCoord', x, y, z)
        call('RequestAdditionalCollisionAtCoord', x, y, z)
        if call('HasCollisionLoadedAroundEntity', ped) and GetGameTimer() - t0 > 600 then return true, GetGameTimer() - t0 end
        Wait(50)
    end
    return false, 8000
end

-- The floor at (x, y) nearest the height z: looked for from just above it, so a roof higher up is not taken.
local function floorAt(x, y, z)
    for _, above in ipairs({ 2.5, 1.0, 4.0 }) do
        local ok, gz = GetGroundZFor_3dCoord(x, y, z + above)
        if ok and gz and gz ~= 0.0 and math.abs(gz - z) < 3.5 then return gz end
    end
    return nil
end

-- When the spot's height is off (the fight spots were set from coordinates, not checked in the game): the surface
-- nearest that height within 15 m either way, looked for from higher up. Every answer is logged.
local function floorWide(x, y, z)
    local best, seen = nil, {}
    for _, from in ipairs({ z + 8.0, z + 15.0, z + 30.0, 1000.0 }) do
        local ok, gz = GetGroundZFor_3dCoord(x, y, from)
        seen[#seen + 1] = ('%.0f:%s'):format(from, ok and ('%.2f'):format(gz) or '-')
        if ok and gz and gz ~= 0.0 and math.abs(gz - z) < 15.0 and (not best or math.abs(gz - z) < math.abs(best - z)) then best = gz end
    end
    plog('wide floor search at %.1f %.1f: %s', x, y, table.concat(seen, ' '))
    return best
end

-- Is a standing body's space at (x, y) on floor gz empty? The capsule runs from knee height to above the head, so
-- the floor itself is not hit but a seat, a table, a car or a wall is. nil = the test could not be run.
local function bodySpaceClear(x, y, gz, ped)
    if not shapeTests then return nil end
    local ok, h = pcall(StartShapeTestCapsule, x, y, gz + 0.55, x, y, gz + 1.85, 0.42, CLEAR_FLAGS, ped, 7)
    if not ok or type(h) ~= 'number' then
        shapeTests = false; plog('shape test unavailable (%s): floor only', tostring(h)); return nil
    end
    for _ = 1, 20 do
        local ok2, status, hit, endc, normal, ent = pcall(GetShapeTestResult, h)
        if not ok2 or type(status) ~= 'number' then
            shapeTests = false; plog('shape test answer not understood (%s): floor only', tostring(status)); return nil
        end
        if status == 2 then
            local blocked = hit == true or hit == 1
            if blocked then plog('blocked at %.1f %.1f (%s)', x, y, tostring(ent)) end
            return not blocked
        end
        if status == 0 then return nil end
        Wait(0)
    end
    return nil
end

-- The nearest point within 5 m of (x, y) that has a floor close to z and an empty body space.
local function findOpenSpot(x, y, z, ped)
    local rings = { { 0.0, 1 }, { 1.5, 8 }, { 3.0, 8 }, { 4.5, 12 } }
    local firstFloor = nil
    for _, ring in ipairs(rings) do
        local r, n = ring[1], ring[2]
        for k = 0, n - 1 do
            local a = (k / n) * 2 * math.pi
            local px, py = x + math.cos(a) * r, y + math.sin(a) * r
            local gz = floorAt(px, py, z)
            if gz then
                firstFloor = firstFloor or { px, py, gz }
                local clear = bodySpaceClear(px, py, gz, ped)
                if clear ~= false then return px, py, gz, clear == true and 'clear' or 'floor only' end
            end
        end
    end
    if firstFloor then return firstFloor[1], firstFloor[2], firstFloor[3], 'nothing clear within 5 m' end
    -- No floor near the spot's height anywhere around it: the same rings, the floor nearest that height within 15 m.
    for _, ring in ipairs(rings) do
        local r, n = ring[1], math.min(ring[2], 4)
        for k = 0, n - 1 do
            local a = (k / n) * 2 * math.pi
            local px, py = x + math.cos(a) * r, y + math.sin(a) * r
            local gz = floorWide(px, py, z)
            if gz and bodySpaceClear(px, py, gz, ped) ~= false then return px, py, gz, 'floor away from the spot height' end
        end
    end
    return x, y, nil, 'no floor found'
end

local function placeAt(sp)
    local deadline = GetGameTimer() + 15000
    while IsEntityDead(PlayerPedId()) and GetGameTimer() < deadline do Wait(100) end
    local ped = PlayerPedId()
    local x, y, z = sp.x + 0.0, sp.y + 0.0, sp.z + 0.0
    -- Hold still above the point while the world loads, so nothing is fallen through on the way.
    FreezeEntityPosition(ped, true)
    SetEntityCoords(ped, x, y, z + 1.0)
    SetEntityHeading(ped, (sp.heading or 0.0) + 0.0)
    local loaded, ms = waitForCollision(ped, x, y, z)
    local px, py, gz, how = findOpenSpot(x, y, z, ped)
    ped = PlayerPedId()
    if gz then
        SetEntityCoords(ped, px, py, gz + 1.0)
        SetEntityHeading(ped, (sp.heading or 0.0) + 0.0)
        -- Let the body come down onto the floor itself (feet on it, not sunk into it), then hold it there.
        FreezeEntityPosition(ped, false)
        local t0 = GetGameTimer()
        while GetGameTimer() - t0 < 1200 do
            Wait(100)
            if GetGameTimer() - t0 > 300 and not call('IsPedFalling', ped) then break end
        end
        FreezeEntityPosition(ped, true)
    else
        -- No floor found at all: let the body drop onto whatever is under it (the world's collision has loaded by
        -- now), then hold it there. Never frozen in the air.
        FreezeEntityPosition(ped, false)
        local t0 = GetGameTimer()
        while GetGameTimer() - t0 < 4000 do
            Wait(100)
            if GetGameTimer() - t0 > 500 and not call('IsPedFalling', ped) then break end
        end
        FreezeEntityPosition(ped, true)
        how = 'dropped onto what is below'
    end
    local c = GetEntityCoords(ped)
    spotNow = { x = c.x, y = c.y, z = c.z, heading = sp.heading }
    plog('%s at %.1f %.1f %.1f (asked %.1f %.1f %.1f, moved %.1f m, collision %s in %d ms, floor %s)',
        how, c.x, c.y, c.z, x, y, z, math.sqrt((c.x - x) ^ 2 + (c.y - y) ^ 2), loaded and 'loaded' or 'NOT loaded',
        ms, gz and ('%.2f'):format(gz) or 'none')
    return ped
end

-- Waiting for the other player: stand frozen on your own spot at the fight's place until the countdown.
RegisterNetEvent('battles:park', function(p)
    inFight, holdFire = true, true
    CreateThread(function()
        local ped = placeAt(p.spawn)
        -- The fight gun from the start, in hand while waiting too.
        if p.weapon then
            keepGunFor = p.weapon
            local ok, why = pcall(GiveWeaponToPed, ped, p.weapon, p.ammo or 250)
            if not ok then print(('battles: the fight weapon was not given while waiting: %s'):format(tostring(why))) end
        end
        ui({ kind = 'waiting', opponent = p.opponent, myName = p.myName, money = p.money, toWin = p.toWin })
    end)
end)

-- Keeps the fight gun in hand for the whole fight (a saved game still carries its own guns, and VI-MP gives
-- scripts no way to take them away). If the game will not switch, the server's warning still gives time.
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
    fighting, inFight, holdFire = r, true, true
    keepGunFor = r.weapon
    if r.opponentId then oppId = tonumber(r.opponentId) end
    -- The server starts the fight (countdown + 2) seconds after sending this, so the freeze ends then too, however
    -- long getting onto the spot took: both players are let go together, and never before the server's own count.
    local fightAt = GetGameTimer() + (r.countdown + 2) * 1000
    onFightStart()                          -- the Battles panel closes
    TriggerEvent('battles:fightstart')      -- and the phone (vimp-phone), so the mouse is back for the round
    CreateThread(function()
        local ped = placeAt(r.spawn)
        -- Same health and the same gun for both.
        -- The same full health for both (the server sends the lower of the two), and no health coming back mid-round.
        -- GTA VI has no armour function at all, so armour can be neither set nor read.
        local max = r.health or call('GetEntityMaxHealth', ped) or call('GetPedMaxHealth', ped)
        if r.health then call('SetEntityMaxHealth', ped, r.health); call('SetPedMaxHealth', ped, r.health) end
        if max and max > 0 then call('SetEntityHealth', ped, max) end
        healthNow = max
        call('SetPlayerHealthRechargeMultiplier', PlayerId(), 0.0)
        local ok, why = GiveWeaponToPed(ped, r.weapon, r.ammo)
        if not ok then print(('battles: the fight weapon was not given: %s'):format(tostring(why))) end
        ui({ kind = 'round', round = r.round, me = r.me, them = r.them, opponent = r.opponent, myName = r.myName, money = r.money, toWin = r.toWin })
        local shown = nil
        local spot = GetEntityCoords(PlayerPedId())
        local lastCheck = 0
        while true do
            local left = fightAt - GetGameTimer()
            if left <= 0 then break end
            -- Something moved the player off their spot (a late respawn): back onto it, still frozen.
            if GetGameTimer() - lastCheck > 250 then
                lastCheck = GetGameTimer()
                local p, me = GetEntityCoords(PlayerPedId()), PlayerPedId()
                if not IsEntityDead(me) and ((p.x - spot.x) ^ 2 + (p.y - spot.y) ^ 2) > 25.0 then
                    print(('battles: place moved off the spot by %.0f m before FIGHT: put back'):format(math.sqrt((p.x - spot.x) ^ 2 + (p.y - spot.y) ^ 2)))
                    SetEntityCoords(me, spot.x, spot.y, spot.z); FreezeEntityPosition(me, true)
                end
            end
            local n = math.ceil(left / 1000)
            if n <= r.countdown and n ~= shown then shown = n; ui({ kind = 'count', n = n }) end
            Wait(math.min(50, left))
        end
        FreezeEntityPosition(PlayerPedId(), false)
        holdFire = false
        ui({ kind = 'count', n = 0 })
    end)
end)

-- Caught cheating: the reason on screen, then snakepot.com in the browser (the server puts the player off a few
-- seconds later). A calibration battle only shows the reason.
RegisterNetEvent('battles:caught', function(info)
    ui({ kind = 'caught', why = info.why, test = info.test })
    local url = type(info.url) == 'string' and info.url or ''
    if not info.test and url:sub(1, #B.invite.site) == B.invite.site then
        CreateThread(function() Wait(4000); ui({ kind = 'openurl', url = url }) end)
    end
end)

RegisterNetEvent('battles:roundover', function(r)
    holdFire = true
    ui({ kind = 'roundover', result = r.result, me = r.me, them = r.them, why = r.why })
    -- The next round starts once both games say their player is alive and in the world again (the one killed
    -- respawns first); the server waits at most a few seconds more for a game that never says it.
    CreateThread(function()
        local since, give = nil, GetGameTimer() + 30000
        while GetGameTimer() < give do
            if inFight and not IsEntityDead(PlayerPedId()) and worldUp() then
                since = since or GetGameTimer()
                if GetGameTimer() - since > 1500 then break end
            else
                since = nil
            end
            Wait(200)
        end
        if inFight then TriggerServerEvent('battles:respawned') end
    end)
end)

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
    keepGunFor, fighting, inFight, oppId, trackTo, holdFire = nil, nil, false, nil, nil, false
    pcall(voiceTo, nil)
    local ped = PlayerPedId()
    FreezeEntityPosition(ped, false)
    -- This player's own full health and health coming back, as before the battle.
    if ownMaxHealth then call('SetEntityMaxHealth', ped, ownMaxHealth); call('SetPedMaxHealth', ped, ownMaxHealth); call('SetEntityHealth', ped, ownMaxHealth) end
    ownMaxHealth = nil
    call('SetPlayerHealthRechargeMultiplier', PlayerId(), 1.0)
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
    -- During a round the mouse stays with the fight. While waiting for an opponent the panel opens, to look at, but
    -- a fighter cannot send a challenge (the server refuses it too).
    if fighting then return end
    menuOpen = true
    SetNuiFocus(true, true)
    TriggerServerEvent('battles:who')
    ui({ kind = 'menu', open = true, target = target or aimed, incoming = incoming, staking = staking,
         amounts = B.invite.amounts, minUsd = B.invite.minUsd, maxUsd = B.invite.maxUsd, busy = inFight })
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
-- Back to the phone (vimp-phone), on the app it was showing.
RegisterNUICallback('phone', function(_, cb) closeMenu(); TriggerEvent('phone:open'); cb('ok') end)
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
