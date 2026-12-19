-- vimp-story client: the Story panel (K, or the phone's Story app), the invite card, and the hand-off to the
-- launcher. This game keeps a random key of its own (resource KVP) so a pair's co-op save stays the same pair's
-- whatever name the player uses. When a story starts, the details go into this resource's KVP ('go'); the
-- launcher that started the game watches that file, closes the game, and opens the story (story-coop.ps1).
local S = Story
local function ui(m) SendNUIMessage(m) end

local myKey = GetResourceKvpString('key')
if type(myKey) ~= 'string' or not myKey:match('^%x+$') or #myKey ~= 32 then
    local t = {}
    for i = 1, 4 do t[i] = ('%08x'):format((math.random(0, 0x7fffffff) ~ (GetGameTimer() * 2654435761)) & 0xffffffff) end
    myKey = table.concat(t)
    SetResourceKvp('key', myKey)
end
CreateThread(function()
    Wait(4000)
    TriggerServerEvent('story:hello', myKey)
end)

local menuOpen, incoming, going = false, nil, nil
local function openMenu()
    menuOpen = true
    SetNuiFocus(true, true)
    TriggerServerEvent('story:who')
    ui({ kind = 'menu', open = true, incoming = incoming, going = going })
end
local function closeMenu()
    menuOpen = false
    SetNuiFocus(false, false)
    ui({ kind = 'menu', open = false })
end
AddEventHandler('story:open', openMenu)                    -- the phone's Story app
RegisterCommand('story_menu', function() if menuOpen then closeMenu() else openMenu() end end, false)
RegisterKeyMapping('story_menu', 'Co-op story: invite a player', 'keyboard', S.key)

RegisterNUICallback('close', function(_, cb) closeMenu(); cb('ok') end)
RegisterNUICallback('phone', function(_, cb) closeMenu(); TriggerEvent('phone:open'); cb('ok') end)
RegisterNUICallback('invite', function(d, cb)
    TriggerServerEvent('story:invite', { to = tonumber(d.to), mode = d.mode == 'mine' and 'mine' or 'pair' })
    cb('ok')
end)
RegisterNUICallback('answer', function(d, cb)
    if incoming and d.id == incoming.id then TriggerServerEvent('story:answer', { id = incoming.id, yes = d.yes == true }) end
    incoming = nil
    cb('ok')
end)

RegisterNetEvent('story:who', function(list) ui({ kind = 'who', list = list }) end)
RegisterNetEvent('story:mine', function(list) ui({ kind = 'mine', list = list }) end)
RegisterNetEvent('story:state', function(s) ui({ kind = 'state', s = s }) end)
RegisterNetEvent('story:invited', function(inv)
    incoming = { id = inv.id, from = inv.from, name = inv.name, mode = inv.mode, untilAt = GetGameTimer() + (inv.seconds or 60) * 1000 }
    ui({ kind = 'invited', invite = inv, key = S.key })
end)

RegisterNetEvent('story:go', function(g)
    if type(g) ~= 'table' or not tostring(g.room or ''):match('^%d%d%d%d%d%d$') or not tostring(g.token or ''):match('^%x+$') then return end
    going = { friend = g.friend, role = g.role, mode = g.mode }
    if menuOpen then closeMenu() end
    -- One line for the launcher: room role token mode site friend (the friend's name last: it may hold spaces).
    SetResourceKvp('go', table.concat({ g.room, g.role == 'host' and 'host' or 'guest', g.token, g.mode == 'mine' and 'mine' or 'pair',
        tostring(g.site or S.site), tostring(g.friend or '') }, ' '))
    ui({ kind = 'going', friend = g.friend, role = g.role, mode = g.mode })
    print(('story: starting a co-op story with %s (%s, %s): handing over to the launcher'):format(tostring(g.friend), tostring(g.role), tostring(g.mode)))
    -- A launcher from before co-op story does not watch for this: say what to do instead.
    SetTimeout(25000, function() ui({ kind = 'stuck' }) end)
end)
