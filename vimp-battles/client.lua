-- Online Battles, the player's side. It only carries out what the server says (move, freeze, heal, arm, count
-- down, show the score). It decides nothing and reports nothing that could win a fight: the result comes from
-- the server's own records alone.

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

RegisterNetEvent('battles:hello', function(info)
    ui({ kind = 'hello', opponent = info.opponent })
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
        TriggerServerEvent('battles:ready')
    end)
end)

local fighting = nil

RegisterNetEvent('battles:round', function(r)
    fighting = r
    CreateThread(function()
        -- Wait to be alive again after a death (the game brings the player back by itself).
        local deadline = GetGameTimer() + 15000
        while IsEntityDead(PlayerPedId()) and GetGameTimer() < deadline do Wait(100) end
        local ped = PlayerPedId()
        local sp = r.spawn
        RequestCollisionAtCoord(sp.x + 0.0, sp.y + 0.0, sp.z + 0.0)
        SetEntityCoords(ped, sp.x + 0.0, sp.y + 0.0, sp.z + 0.0)
        SetEntityHeading(ped, (sp.heading or 0.0) + 0.0)
        FreezeEntityPosition(ped, true)
        -- Same health and the same gun for both.
        local max = call('GetEntityMaxHealth', ped) or call('GetPedMaxHealth', ped)
        if max and max > 0 then call('SetEntityHealth', ped, max) end
        call('SetPedArmour', ped, 0)
        local ok, why = GiveWeaponToPed(ped, r.weapon, r.ammo)
        if not ok then print(('battles: the fight weapon was not given: %s'):format(tostring(why))) end
        ui({ kind = 'round', round = r.round, me = r.me, them = r.them, opponent = r.opponent })
        for n = r.countdown, 1, -1 do
            ui({ kind = 'count', n = n })
            -- The ground is loaded while the count runs.
            RequestCollisionAtCoord(sp.x + 0.0, sp.y + 0.0, sp.z + 0.0)
            Wait(1000)
        end
        FreezeEntityPosition(PlayerPedId(), false)
        ui({ kind = 'count', n = 0 })
    end)
end)

-- While the server judges a rule break, both fighters stand still.
RegisterNetEvent('battles:freeze', function(on)
    FreezeEntityPosition(PlayerPedId(), on and true or false)
    if on then ui({ kind = 'judging' }) end
end)

RegisterNetEvent('battles:warn', function(seconds)
    ui({ kind = 'warn', seconds = seconds })
end)

RegisterNetEvent('battles:over', function(result)
    fighting = nil
    FreezeEntityPosition(PlayerPedId(), false)
    ui({ kind = 'over', result = result })
end)

-- The fenced circle, drawn as a distance readout while fighting.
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
