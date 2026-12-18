-- TEST ONLY. Never shipped: the fxmanifest used for this run lists it before server.lua, so the real fight script
-- runs unchanged against fake players. Every check below drives the SHIPPING server.lua through the same event
-- handlers the game server calls, and reads the result from the same data/state.json the backend reads.
-- Run: scripts/test-battles-lua.ps1 (starts a local vimp-server with this resource and prints the verdicts).

-- Short timings so all scenarios finish in about a minute. Real values are in config.lua.
Battles.countdownSeconds = 1
Battles.judgeSeconds = 1
Battles.outsideGraceSeconds = 1
Battles.reconnectSeconds = 3
Battles.showUpSeconds = 14
Battles.roundSeconds = 30
Battles.debug = false

local W = Battles.weapon
local C = Battles.arena.center

-- ---- the fake world ----------------------------------------------------------------------------------------
local P = {}            -- id -> { name, ip, license, pos = {x,y,z}, bucket, car }
local nextId = 100
local sent = {}         -- client events sent, for checks
local files = {}        -- resource files (commands.json in, state.json out)
local H = {}            -- event name -> handler, captured as server.lua registers them

local realAdd = AddEventHandler
AddEventHandler = function(name, fn) H[name] = fn; return realAdd(name, fn) end
RegisterNetEvent = function(name, fn) if fn then H[name] = fn end end

GetPlayers = function() local r = {} for id in pairs(P) do r[#r + 1] = tostring(id) end return r end
GetPlayerName = function(id) return P[tonumber(id)] and P[tonumber(id)].name or nil end
GetPlayerEndpoint = function(id) return P[tonumber(id)] and (P[tonumber(id)].ip .. ':50000') or nil end
GetPlayerIdentifiers = function(id) local p = P[tonumber(id)] return p and { 'license:' .. p.license, 'vimp:' .. p.name } or {} end
GetPlayerPed = function(id) return tonumber(id) end
DoesEntityExist = function(e) return P[tonumber(e)] ~= nil end
GetEntityCoords = function(e) local p = P[tonumber(e)] return p and { x = p.pos.x, y = p.pos.y, z = p.pos.z } or { x = 0.0, y = 0.0, z = 0.0 } end
SetPlayerRoutingBucket = function(id, b) if P[tonumber(id)] then P[tonumber(id)].bucket = b end end
GetPlayerRoutingBucket = function(id) return P[tonumber(id)] and P[tonumber(id)].bucket or 0 end
IsPedInAnyVehicle = function(ped) return P[tonumber(ped)] and P[tonumber(ped)].car or false end
DropPlayer = function(id, why) sent[#sent + 1] = { ev = 'DROP', id = tonumber(id), why = why }; P[tonumber(id)] = nil end
LoadResourceFile = function(res, path) return files[path] end
SaveResourceFile = function(res, path, data) files[path] = data; return true end
TriggerClientEvent = function(ev, id, data)
    sent[#sent + 1] = { ev = ev, id = id, data = data }
    local p = P[tonumber(id)]
    if not p then return end
    -- The fake games do what a real client.lua does: say ready once in the world, stand at the spawn.
    if ev == 'battles:hello' and not p.neverReady then
        SetTimeout(100, function() source = id; H['battles:ready']() end)
    elseif ev == 'battles:round' and not p.refuseTeleport then
        p.pos = { x = data.spawn.x, y = data.spawn.y, z = data.spawn.z }
    end
end

local function join(name, ip, license)
    nextId = nextId + 1
    P[nextId] = { name = name, ip = ip, license = license or (name .. '-lic'), pos = { x = C.x + 300, y = C.y, z = C.z }, bucket = 0 }
    return nextId
end
local function idOf(name) for id, p in pairs(P) do if p.name == name then return id end end end
local function leave(name) local id = idOf(name); if id then source = id; H.playerDropped(); P[id] = nil end end
local function hit(from, to, dmg, weapon) H.weaponDamageEvent(idOf(from), { hitGlobalId = idOf(to), weaponDamage = dmg, weaponType = weapon or W }) end
local function die(name) source = idOf(name); H.playerDied() end
local function move(name, dx, dy) local p = P[idOf(name)]; p.pos = { x = p.pos.x + dx, y = p.pos.y + dy, z = p.pos.z } end
local function stateNow() local s = files['data/state.json'] return s and json.decode(s) or {} end
local function result(id) for _, r in ipairs(stateNow().results or {}) do if r.id == id then return r end end end
local function phase(id) for _, b in ipairs(stateNow().battles or {}) do if b.id == id then return b.phase end end end
local function score(id) Wait(1600) for _, b in ipairs(stateNow().battles or {}) do if b.id == id then return b.score end end end
local function zero(sc) return sc and sc[1] == 0 and sc[2] == 0 end

local battles = {}
local function battle(id, a, b) battles[#battles + 1] = { id = id, a = { name = a, ip = '10.0.0.' .. #battles * 2 + 1 }, b = { name = b, ip = '10.0.0.' .. #battles * 2 + 2 } } return battles[#battles] end
-- Like the real battles service, every write carries ALL current flags (it rebuilds them every 2 s), so one
-- scenario's write never wipes another scenario's flag before the server has read it.
local allFlags = {}
local function pushCommands(extra)
    local ok = {}
    for _, bt in ipairs(battles) do if not bt.noFiles then ok[bt.id] = { a = true, b = true } end end
    for _, f in ipairs((extra or {}).flags or {}) do allFlags[#allFlags + 1] = f end
    local c = { battles = battles, filesOk = ok }
    for k, v in pairs(extra or {}) do c[k] = v end
    c.flags = allFlags
    files['data/commands.json'] = json.encode(c)
end
local function waitFor(fn, ms) local t = GetGameTimer() + (ms or 20000) while GetGameTimer() < t do if fn() then return true end Wait(100) end return false end
local function fighting(id) return waitFor(function() return phase(id) == 'fighting' end) end

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print('[test] PASS ' .. name)
    else fail = fail + 1; print('[test] FAIL ' .. name .. '  ' .. tostring(detail)) end
end
-- `why` (optional): text the result's reason must contain. Several rules back each other up (a teleport is
-- also a speed burst; a speed burst also carries you out of the fence), so a test for ONE rule must check it was
-- that rule that fired, or switching the rule off would still pass through its backup.
local function expect(id, outcome, winnerName, label, why)
    local ok = waitFor(function() return result(id) ~= nil end)
    local r = result(id)
    if not ok or not r then return check(label, false, 'no result') end
    local w = r.winner and r.players[r.winner] or nil
    local reasonOk = not why or (r.reason and r.reason:find(why, 1, true) ~= nil)
    check(label, r.outcome == outcome and w == winnerName and reasonOk, json.encode({ outcome = r.outcome, winner = w, reason = r.reason }))
end

-- Each scenario runs in its own thread, all at once, each on its own pair of fake players.
local function scenario(fn) CreateThread(function() local ok, err = pcall(fn) if not ok then check('scenario error', false, err) end end) end

CreateThread(function()
    Wait(1500)
    local list = {
        -- 1. A fair fight: both connected, two real kills by A → A wins, and only then.
        function()
            local bt = battle('t-win', 'A1', 'B1'); join('A1', bt.a.ip); join('B1', bt.b.ip); pushCommands()
            check('1 countdown waits for both players', waitFor(function() return phase('t-win') == 'countdown' end))
            fighting('t-win')
            hit('A1', 'B1', 60); hit('A1', 'B1', 60); Wait(200); die('B1')
            local sc = score('t-win')
            check('1 round 1 goes to A', sc and sc[1] == 1 and sc[2] == 0, json.encode(sc))
            fighting('t-win')
            hit('A1', 'B1', 60); hit('A1', 'B1', 60); Wait(200); die('B1')
            expect('t-win', 'win', 'A1', '1 two real kills win the battle')
        end,
        -- 2. Only one player ever shows up → refund, no winner.
        function()
            local bt = battle('t-noshow', 'A2', 'B2'); join('A2', bt.a.ip); pushCommands()
            Wait(2500)
            check('2 no countdown with one player', phase('t-noshow') == 'waiting')
            expect('t-noshow', 'refund', nil, '2 no-show refunds both')
        end,
        -- 3. Dying without being shot (fall, suicide) never gives the opponent a round; twice loses.
        function()
            local bt = battle('t-self', 'A3', 'B3'); join('A3', bt.a.ip); join('B3', bt.b.ip); pushCommands()
            fighting('t-self'); die('B3')
            local sc = score('t-self')
            check('3 a death with no hits wins nothing', zero(sc), json.encode(sc))
            fighting('t-self'); die('B3')
            expect('t-self', 'win', 'A3', '3 two self-deaths lose the battle')
        end,
        -- 4. A death after too little damage (a fake kill) does not count.
        function()
            local bt = battle('t-thin', 'A4', 'B4'); join('A4', bt.a.ip); join('B4', bt.b.ip); pushCommands()
            fighting('t-thin'); hit('A4', 'B4', 10); Wait(100); die('B4')
            local sc = score('t-thin')
            check('4 a kill with 10 damage scores nothing', zero(sc), json.encode(sc))
        end,
        -- 5. God mode / extra health: B soaks far more than a body can → B loses.
        function()
            local bt = battle('t-god', 'A5', 'B5'); join('A5', bt.a.ip); join('B5', bt.b.ip); pushCommands()
            fighting('t-god')
            for i = 1, 12 do hit('A5', 'B5', 60); Wait(130) end
            expect('t-god', 'win', 'A5', '5 god mode loses')
        end,
        -- 6. BOTH cheat (A another gun, B teleports) → forfeit: nobody is paid.
        function()
            local bt = battle('t-both', 'A6', 'B6'); join('A6', bt.a.ip); join('B6', bt.b.ip); pushCommands()
            fighting('t-both')
            source = idOf('A6'); H.playerWeaponChanged(0xDEAD)
            move('B6', 200, 0)
            expect('t-both', 'forfeit', nil, '6 both cheating = nobody paid')
        end,
        -- 7. Leaving the fenced area → loses.
        function()
            local bt = battle('t-out', 'A7', 'B7'); join('A7', bt.a.ip); join('B7', bt.b.ip); pushCommands()
            fighting('t-out')
            for i = 1, 12 do move('A7', -5, 0); Wait(500) end   -- 10 m/s: a normal sprint, under the speed limit
            expect('t-out', 'win', 'B7', '7 leaving the area loses', 'left the fight area')
        end,
        -- 8. Quitting mid-fight and not coming back → loses.
        function()
            local bt = battle('t-quit', 'A8', 'B8'); join('A8', bt.a.ip); join('B8', bt.b.ip); pushCommands()
            fighting('t-quit'); leave('A8')
            expect('t-quit', 'win', 'B8', '8 a quitter loses')
        end,
        -- 9. Firing during the frozen countdown → loses.
        function()
            local bt = battle('t-early', 'A9', 'B9'); join('A9', bt.a.ip); join('B9', bt.b.ip); pushCommands()
            waitFor(function() return phase('t-early') == 'countdown' end)
            hit('B9', 'A9', 30)
            expect('t-early', 'win', 'A9', '9 shooting in the countdown loses')
        end,
        -- 10. Modified damage: one hit for 400 → loses (even though it "killed").
        function()
            local bt = battle('t-dmg', 'A10', 'B10'); join('A10', bt.a.ip); join('B10', bt.b.ip); pushCommands()
            fighting('t-dmg'); hit('A10', 'B10', 400); die('B10')
            expect('t-dmg', 'win', 'B10', '10 impossible damage loses, and its kill does not count')
        end,
        -- 11. Modified fire rate.
        function()
            local bt = battle('t-rate', 'A11', 'B11'); join('A11', bt.a.ip); join('B11', bt.b.ip); pushCommands()
            fighting('t-rate'); for i = 1, 12 do hit('A11', 'B11', 5) end
            expect('t-rate', 'win', 'B11', '11 impossible fire rate loses')
        end,
        -- 12. A stranger's damage before a death voids the round.
        function()
            local bt = battle('t-help', 'A12', 'B12'); join('A12', bt.a.ip); join('B12', bt.b.ip); join('Helper', '10.9.9.9'); pushCommands()
            fighting('t-help')
            H.weaponDamageEvent(idOf('Helper'), { hitGlobalId = idOf('B12'), weaponDamage = 60, weaponType = W })
            hit('A12', 'B12', 60); Wait(100); die('B12')
            local sc = score('t-help')
            check('12 outside help voids the round', zero(sc), json.encode(sc))
        end,
        -- 13. Someone else rejoining as a fighter from the same address (another game install) is thrown out.
        function()
            local bt = battle('t-swap', 'A13', 'B13'); join('A13', bt.a.ip); join('B13', bt.b.ip); pushCommands()
            fighting('t-swap'); leave('A13'); Wait(300)
            local imp = join('A13', bt.a.ip, 'someone-else')
            check('13 a stand-in with another install is dropped', waitFor(function() return P[imp] == nil end, 3000))
            expect('t-swap', 'win', 'B13', '13 and the real fighter, gone, loses')
        end,
        -- 14. The game-file check (read from the server log by the battles service) catches A → B wins.
        function()
            local bt = battle('t-files', 'A14', 'B14'); join('A14', bt.a.ip); join('B14', bt.b.ip); pushCommands()
            fighting('t-files')
            pushCommands({ flags = { { battle = 't-files', side = 'a', what = 'game files outside the installer: mods\\menu.asi' } } })
            expect('t-files', 'win', 'B14', '14 banned game files lose')
        end,
        -- 15. Vehicle, speed, and walking during the countdown.
        function()
            local bt = battle('t-car', 'A15', 'B15'); join('A15', bt.a.ip); join('B15', bt.b.ip); pushCommands()
            fighting('t-car'); P[idOf('B15')].car = true
            expect('t-car', 'win', 'A15', '15a a vehicle loses')
        end,
        function()
            local bt = battle('t-speed', 'A16', 'B16'); join('A16', bt.a.ip); join('B16', bt.b.ip); pushCommands()
            fighting('t-speed')
            for i = 1, 8 do move('A16', 0, 8); Wait(500) end    -- 16 m/s, steps too short to count as teleports
            expect('t-speed', 'win', 'B16', '15b a speed hack loses', 'ran at')
        end,
        function()
            local bt = battle('t-tp', 'A22', 'B22'); join('A22', bt.a.ip); join('B22', bt.b.ip); pushCommands()
            fighting('t-tp'); Wait(600)
            move('A22', 50, 0)                                   -- one 50 m jump, still inside the fence
            expect('t-tp', 'win', 'B22', '15d a teleport loses', 'moved 50 m')
        end,
        function()
            local bt = battle('t-walk', 'A17', 'B17'); join('A17', bt.a.ip); join('B17', bt.b.ip); pushCommands()
            waitFor(function() return phase('t-walk') == 'countdown' end)
            Wait(1700); move('B17', 6, 0); Wait(1200)
            expect('t-walk', 'win', 'A17', '15c walking off the frozen spot loses')
        end,
        -- 16. A kill while the other player's cheat is being judged does not count: the cheater still loses.
        function()
            local bt = battle('t-judge', 'A18', 'B18'); join('A18', bt.a.ip); join('B18', bt.b.ip); pushCommands()
            fighting('t-judge')
            source = idOf('A18'); H.playerWeaponChanged(0xBEEF)
            hit('A18', 'B18', 60); hit('A18', 'B18', 60); die('B18')
            expect('t-judge', 'win', 'B18', '16 a cheater cannot score while being judged')
        end,
        -- 18. No countdown until BOTH games passed the server's game-file check.
        function()
            local bt = battle('t-nofiles', 'A20', 'B20'); bt.noFiles = true; join('A20', bt.a.ip); join('B20', bt.b.ip); pushCommands()
            waitFor(function() return false end, 8000)          -- long enough for both to be in the world and ready
            check('18 no file check, no countdown', phase('t-nofiles') == 'waiting', phase('t-nofiles'))
            bt.noFiles = false; pushCommands()
            check('18 clean files, countdown starts', waitFor(function() return phase('t-nofiles') == 'countdown' or phase('t-nofiles') == 'fighting' end, 6000))
        end,
        -- 19. While a fighter is connected, a second player with their name is refused (even from the same address).
        function()
            local bt = battle('t-dupe', 'A21', 'B21'); join('A21', bt.a.ip); join('B21', bt.b.ip); pushCommands()
            fighting('t-dupe')
            local refused = false
            local saved = CancelEvent
            CancelEvent = function() refused = true end
            P[999] = { name = 'A21x', ip = bt.a.ip, license = 'z', pos = { x = 0, y = 0, z = 0 }, bucket = 0 }
            source = 999; H.playerConnecting('A21', function() end, {})
            P[999] = nil
            CancelEvent = saved
            check('19 a second copy of a fighter is refused', refused)
        end,
        -- 20. The host goes in first: parked frozen on their spot, no show-up clock, and the fight starts when the
        --     opponent's name arrives and they get in.
        function()
            local bt = battle('t-lobby', 'A23', ''); join('A23', bt.a.ip); pushCommands()
            local parked = waitFor(function() for _, e in ipairs(sent) do if e.ev == 'battles:park' and e.id == idOf('A23') then return true end end end, 5000)
            check('20 a waiting host is parked in the arena', parked)
            check('20 in the battle\'s private world', P[idOf('A23')].bucket ~= 0)
            waitFor(function() return false end, 16000)   -- longer than the test show-up limit (14 s)
            check('20 no opponent yet: the host is not timed out', phase('t-lobby') == 'waiting' and result('t-lobby') == nil, phase('t-lobby'))
            bt.b.name = 'B23'; pushCommands(); join('B23', bt.b.ip)
            local va, vb = false, false
            for _, e in ipairs(sent) do
                if e.ev == 'battles:voice' and e.id == idOf('A23') and e.data == idOf('B23') then va = true end
                if e.ev == 'battles:voice' and e.id == idOf('B23') and e.data == idOf('A23') then vb = true end
            end
            check('20 both fighters are put on voice to each other', waitFor(function()
                for _, e in ipairs(sent) do
                    if e.ev == 'battles:voice' and e.id == idOf('A23') and e.data == idOf('B23') then va = true end
                    if e.ev == 'battles:voice' and e.id == idOf('B23') and e.data == idOf('A23') then vb = true end
                end
                return va and vb end, 5000))
            check('20 the opponent arrives: the countdown starts', waitFor(function() return phase('t-lobby') == 'countdown' or phase('t-lobby') == 'fighting' end, 10000), phase('t-lobby'))
        end,
        -- 21. A waiting host whose challenge is withdrawn is let go, with no result written.
        function()
            local bt = battle('t-gone', 'A24', ''); join('A24', bt.a.ip); pushCommands()
            waitFor(function() return P[idOf('A24')].bucket ~= 0 end, 5000)
            for i = #battles, 1, -1 do if battles[i].id == 't-gone' then table.remove(battles, i) end end
            pushCommands()
            check('21 withdrawn: the host is back in the open world', waitFor(function() return P[idOf('A24')].bucket == 0 end, 5000))
            local told = false
            for _, e in ipairs(sent) do if e.ev == 'battles:over' and e.id == idOf('A24') and e.data.outcome == 'cancelled' then told = true end end
            check('21 and told it was cancelled', told)
            check('21 no result for a battle that never started', result('t-gone') == nil)
        end,
        -- 17. An impostor connecting with a fighter's name from another address is refused.
        function()
            local bt = battle('t-name', 'A19', 'B19'); join('A19', bt.a.ip); pushCommands()
            Wait(1200)
            local refused = false
            source = 9999
            local saved = CancelEvent
            CancelEvent = function() refused = true end
            H.playerConnecting('B19', function() end, {})
            CancelEvent = saved
            check('17 a name from another address is refused', refused)
        end,
    }
    for _, fn in ipairs(list) do scenario(fn) Wait(50) end
    Wait(60000)
    print(('[test] DONE %d passed, %d failed'):format(pass, fail))
end)
