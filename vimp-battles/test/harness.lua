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
Battles.otherGunGraceSeconds = 1
Battles.caughtKickSeconds = 1
Battles.respawnWaitSeconds = 9
Battles.invite.answerSeconds = 2
Battles.invite.cooldownSeconds = 1
Battles.calibrate = false   -- the tests check real verdicts; test 22 makes one battle a calibration one

local W = Battles.weapon
local C = Battles.arenas[1].center
local cancels = 0          -- CancelEvent calls, to check which hits were stopped
local realCancel = CancelEvent
CancelEvent = function() cancels = cancels + 1; if realCancel then realCancel() end end
local function flat(a, b) local dx, dy = a.x - b.x, a.y - b.y return math.sqrt(dx * dx + dy * dy) end

-- ---- the fake world ----------------------------------------------------------------------------------------
local P = {}            -- id -> { name, ip, license, pos = {x,y,z}, bucket, car }
local nextId = 100
local sent = {}         -- client events sent, for checks (without the frequent tracker and ghost ones)
local sentBy = {}       -- the same, by event name (the tests look one name up at a time)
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
TriggerClientEvent = function(ev, id, data, ...)
    local rec = { ev = ev, id = id, data = data, more = { ... } }
    sentBy[ev] = sentBy[ev] or {}
    local list = sentBy[ev]
    list[#list + 1] = rec
    if ev ~= 'battles:track' and ev ~= 'battles:ghosts' then sent[#sent + 1] = rec end
    local p = P[tonumber(id)]
    if not p then return end
    -- The fake games do what a real client.lua does: say ready once in the world, stand at the spawn.
    if ev == 'battles:hello' and not p.neverReady then
        if p.dropHello then p.dropHello = false; return end      -- this one arrived before the script loaded
        SetTimeout(100, function() source = id; H['battles:ready']({ maxHealth = p.maxHealth }) end)
    elseif ev == 'battles:roundover' and not p.noRespawn then
        -- The fake game is alive again a moment later (slowRespawn: that much later) and says so.
        SetTimeout(p.slowRespawn or 300, function() if P[tonumber(id)] then source = id; H['battles:respawned']() end end)
    elseif ev == 'battles:round' and not p.refuseTeleport then
        local sp = data.spawn
        if p.slowTeleport then SetTimeout(1200, function() p.pos = { x = sp.x, y = sp.y, z = sp.z } end)
        else p.pos = { x = sp.x, y = sp.y, z = sp.z } end
    end
end
local function events(ev, id) local r = {} for _, e in ipairs(sentBy[ev] or {}) do if e.ev == ev and (not id or e.id == id) then r[#r + 1] = e end end return r end

local function join(name, ip, license)
    nextId = nextId + 1
    P[nextId] = { name = name, ip = ip, license = license or (name .. '-lic'), pos = { x = C.x + 300, y = C.y, z = C.z }, bucket = 0 }
    return nextId
end
local function idOf(name) for id, p in pairs(P) do if p.name == name then return id end end end
local function leave(name) local id = idOf(name); if id then source = id; H.playerDropped(); P[id] = nil end end
local function hit(from, to, dmg, weapon) H.weaponDamageEvent(idOf(from), { hitGlobalId = idOf(to), weaponDamage = dmg, weaponType = weapon or W }) end
local function die(name) source = idOf(name); H.playerDied() end
-- A player put off the server (a caught cheater) can no longer move: nothing happens.
local function move(name, dx, dy) local p = P[idOf(name) or -1]; if not p then return end; p.pos = { x = p.pos.x + dx, y = p.pos.y + dy, z = p.pos.z } end
local function stateNow() local s = files['data/state.json'] return s and json.decode(s) or {} end
local function result(id) for _, r in ipairs(stateNow().results or {}) do if r.id == id then return r end end end
local function phase(id) for _, b in ipairs(stateNow().battles or {}) do if b.id == id then return b.phase end end end
local function score(id) Wait(1600) for _, b in ipairs(stateNow().battles or {}) do if b.id == id then return b.score end end end
local function zero(sc) return sc and sc[1] == 0 and sc[2] == 0 end

local battles = {}
local function battle(id, a, b) battles[#battles + 1] = { id = id, a = { name = a, ip = '10.0.0.' .. #battles * 2 + 1 }, b = { name = b, ip = '10.0.0.' .. #battles * 2 + 2 }, stake = 2500000, usd = 0.25, toWin = 2 } return battles[#battles] end   -- first to 2 unless a test says otherwise
-- Like the real battles service, every write carries ALL current flags (it rebuilds them every 2 s), so one
-- scenario's write never wipes another scenario's flag before the server has read it.
local allFlags = {}
local allInvites = {}      -- what the backend says about in-game challenges, kept across writes like the flags
local function pushCommands(extra)
    local ok = {}
    for _, bt in ipairs(battles) do if not bt.noFiles then ok[bt.id] = { a = true, b = true } end end
    for _, f in ipairs((extra or {}).flags or {}) do allFlags[#allFlags + 1] = f end
    for k, v in pairs((extra or {}).invites or {}) do allInvites[k] = v end
    local c = { battles = battles, filesOk = ok }
    for k, v in pairs(extra or {}) do c[k] = v end
    c.flags = allFlags
    c.invites = allInvites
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
            hit('A6', 'B6', 20, 0xDEAD)
            move('B6', 200, 0)
            expect('t-both', 'forfeit', nil, '6 both cheating = nobody paid')
        end,
        -- 7. Leaving the fenced area → loses.
        function()
            local bt = battle('t-out', 'A7', 'B7'); join('A7', bt.a.ip); join('B7', bt.b.ip); pushCommands()
            fighting('t-out')
            for i = 1, 18 do move('A7', -5, 0); Wait(500) end   -- 10 m/s: a normal sprint, under the speed limit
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
            local c0 = cancels
            H.weaponDamageEvent(idOf('Helper'), { hitGlobalId = idOf('B12'), weaponDamage = 60, weaponType = W })
            check('12 an outsider\'s hit on a fighter is cancelled', cancels == c0 + 1, cancels - c0)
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
            hit('A18', 'B18', 20, 0xBEEF)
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
            local pk = events('battles:park', idOf('A23'))[1]
            local atSpot = false
            for _, a in ipairs(Battles.arenas) do if pk and flat(pk.data.spawn, a.center) < a.radius then atSpot = true end end
            check('20 parked inside one of the fight spots', atSpot)
            check('20 the stake reaches the waiting screen', pk and pk.data.money and pk.data.money.stake == 2500000)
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
            waitFor(function() return #events('battles:park', idOf('A24')) > 0 end, 5000)
            for i = #battles, 1, -1 do if battles[i].id == 't-gone' then table.remove(battles, i) end end
            pushCommands()
            check('21 withdrawn: the host is let go', waitFor(function() return #events('battles:over', idOf('A24')) > 0 end, 5000))
            local told = false
            for _, e in ipairs(sent) do if e.ev == 'battles:over' and e.id == idOf('A24') and e.data.outcome == 'cancelled' then told = true end end
            check('21 and told it was cancelled', told)
            check('21 no result for a battle that never started', result('t-gone') == nil)
        end,
        -- 22. Calibration: a cheat that would lose the fight ends in a full refund, with no flags sent (nobody banned).
        function()
            Wait(4000)                                     -- every other battle is made by now: only this one is calibration
            Battles.calibrate = true
            local bt = battle('t-cal', 'A26', 'B26'); join('A26', bt.a.ip); join('B26', bt.b.ip); pushCommands()
            waitFor(function() return phase('t-cal') ~= nil end, 5000)
            Battles.calibrate = false
            fighting('t-cal'); hit('A26', 'B26', 400); die('B26')
            waitFor(function() return result('t-cal') ~= nil end)
            local r = result('t-cal')
            check('22 calibration: a cheat verdict becomes a refund', r and r.outcome == 'refund' and r.winner == nil, r and r.outcome)
            check('22 calibration: no flags leave the server (nobody banned)', r and #r.flags == 0, r and #r.flags)
            local idA = idOf('A26')
            local cA = events('battles:caught', idA)[1]
            check('22 calibration: the cheater is still told why, marked as a test', cA and cA.data.test == true and #tostring(cA.data.why) > 0)
            Wait(2500)
            local dropped = false
            for _, e in ipairs(sent) do if e.ev == 'DROP' and e.id == idA then dropped = true end end
            check('22 calibration: nobody is put off the server', not dropped and P[idA] ~= nil)
        end,
        -- 23. Another gun out: a warning first; put away in time it is nothing, kept out it loses.
        function()
            local bt = battle('t-gun', 'A27', 'B27'); join('A27', bt.a.ip); join('B27', bt.b.ip); pushCommands()
            fighting('t-gun')
            source = idOf('A27'); H.playerWeaponChanged(0xDEAD)
            check('23 holding another gun gets a warning', waitFor(function() return #events('battles:weaponwarn', idOf('A27')) > 0 end, 2000))
            Wait(400); source = idOf('A27'); H.playerWeaponChanged(W)
            Wait(1500)
            check('23 a gun put away in time is not a rule break', phase('t-gun') == 'fighting' and result('t-gun') == nil, phase('t-gun'))
            source = idOf('A27'); H.playerWeaponChanged(0xDEAD)
            expect('t-gun', 'win', 'B27', '23 a gun kept out past the warning loses', 'kept another gun out')
        end,
        -- 24. A game that misses the first hello (it arrived before the script loaded) is still parked and fights.
        function()
            local bt = battle('t-late', 'A28', 'B28')
            local a = join('A28', bt.a.ip); P[a].dropHello = true
            join('B28', bt.b.ip); pushCommands()
            check('24 a missed hello is sent again and the player is parked', waitFor(function() return #events('battles:park', a) > 0 end, 8000))
            check('24 and the fight starts', waitFor(function() return phase('t-late') == 'countdown' or phase('t-late') == 'fighting' end, 10000))
        end,
        -- 25. Ghosts: a fighter's hit on an outsider is cancelled and counts for nothing.
        function()
            local bt = battle('t-ghost', 'A29', 'B29'); join('A29', bt.a.ip); join('B29', bt.b.ip); join('Walker', '10.9.9.8'); pushCommands()
            fighting('t-ghost')
            local c0 = cancels
            H.weaponDamageEvent(idOf('A29'), { hitGlobalId = idOf('Walker'), weaponDamage = 30, weaponType = W })
            check('25 a fighter\'s hit on an outsider is cancelled', cancels == c0 + 1, cancels - c0)
            c0 = cancels
            hit('A29', 'B29', 30)
            check('25 a hit on the opponent is not cancelled', cancels == c0, cancels - c0)
            Wait(1200)
            check('25 and the fight goes on', phase('t-ghost') == 'fighting' and result('t-ghost') == nil, phase('t-ghost'))
        end,
        -- 26. Spectators inside a fight's circle are moved out; those outside are left alone.
        function()
            local bt = battle('t-spec', 'A30', 'B30'); join('A30', bt.a.ip); join('B30', bt.b.ip); pushCommands()
            fighting('t-spec')
            local r = events('battles:round', idOf('A30'))[1]
            local c = r.data.center
            local inside = join('Watcher', '10.9.9.7'); P[inside].pos = { x = c.x + 10, y = c.y, z = c.z }
            local outside = join('Far', '10.9.9.6'); P[outside].pos = { x = c.x + r.data.radius + 40, y = c.y, z = c.z }
            check('26 a spectator inside the circle is moved out', waitFor(function() return #events('battles:keepout', inside) > 0 end, 3000))
            check('26 one outside it is left alone', #events('battles:keepout', outside) == 0)
        end,
        -- 27. Spawns: close together, inside the circle, and somewhere new every round; the stake and round results
        --     reach the screens; the tracker shows the opponent at the start of a round.
        function()
            local bt = battle('t-spawn', 'A31', 'B31'); join('A31', bt.a.ip); join('B31', bt.b.ip); pushCommands()
            fighting('t-spawn')
            local ra, rb = events('battles:round', idOf('A31'))[1], events('battles:round', idOf('B31'))[1]
            local gap = flat(ra.data.spawn, rb.data.spawn)
            check('27 the two spawns are close', gap >= Battles.spawnGap.min - 0.01 and gap <= Battles.spawnGap.max + 0.01, gap)
            check('27 both inside the circle', flat(ra.data.spawn, ra.data.center) < ra.data.radius and flat(rb.data.spawn, rb.data.center) < rb.data.radius)
            check('27 the stake reaches the round screen', ra.data.money and ra.data.money.stake == 2500000 and ra.data.money.fee == Battles.feePct)
            check('27 the tracker shows the opponent', waitFor(function()
                for _, e in ipairs(events('battles:track', idOf('A31'))) do
                    if e.data and flat(e.data, P[idOf('B31')].pos) < 1 then return true end
                end end, 3000))
            hit('A31', 'B31', 60); hit('A31', 'B31', 60); Wait(200); die('B31')
            check('27 the round result reaches both screens', waitFor(function()
                local w, l = events('battles:roundover', idOf('A31'))[1], events('battles:roundover', idOf('B31'))[1]
                return w and l and w.data.result == 'won' and l.data.result == 'lost' end, 3000))
            waitFor(function() return #events('battles:round', idOf('A31')) >= 2 end, 10000)
            local r2 = events('battles:round', idOf('A31'))[2]
            check('27 round 2 starts somewhere new', r2 and flat(r2.data.spawn, ra.data.spawn) > 0.5)
        end,
        -- 28. A game that moves its player to the spawn late (as a real one does) is not taken for a teleport.
        function()
            local bt = battle('t-slow', 'A32', 'B32')
            local a = join('A32', bt.a.ip); P[a].slowTeleport = true
            local b = join('B32', bt.b.ip); P[b].slowTeleport = true
            pushCommands()
            fighting('t-slow'); Wait(1500)
            check('28 a late move to the spawn is not a teleport', phase('t-slow') == 'fighting' and result('t-slow') == nil, phase('t-slow'))
        end,
        -- 29. The win screen gets the winner's side and the stake.
        function()
            local bt = battle('t-pay', 'A33', 'B33'); join('A33', bt.a.ip); join('B33', bt.b.ip); pushCommands()
            fighting('t-pay'); hit('A33', 'B33', 60); hit('A33', 'B33', 60); Wait(200); die('B33')
            waitFor(function() return #events('battles:round', idOf('A33')) >= 2 end, 10000)
            fighting('t-pay'); hit('A33', 'B33', 60); hit('A33', 'B33', 60); Wait(200); die('B33')
            expect('t-pay', 'win', 'A33', '29 the battle is won')
            local o = events('battles:over', idOf('A33'))[1]
            check('29 the win screen knows the side and the stake', o and o.more[1] == 'a' and o.more[2] and o.more[2].stake == 2500000)
        end,
        -- 30. A challenge made in the game: sent, accepted, both told; the pair goes to the backend with this server's
        --     own names and addresses; each player gets only their own stake link; live when the backend says so.
        function()
            local a = join('Rico', '10.7.0.1'); local b = join('Vee', '10.7.0.2')
            source = a; H['battles:invite']({ to = b, usd = 0.5 })
            local got = events('battles:invited', b)[1]
            check('30 the other player gets the challenge', got and got.data.name == 'Rico' and got.data.usd == 0.5)
            local sent = events('battles:invitestate', a)[1]
            check('30 the sender is told it was sent', sent and sent.data.state == 'sent' and sent.data.name == 'Vee')
            source = a; H['battles:answer']({ id = got.data.id, yes = true })
            check('30 the sender cannot accept their own challenge', #events('battles:invitestate', b) == 0)
            source = b; H['battles:answer']({ id = got.data.id, yes = true })
            check('30 both are told it is accepted', waitFor(function()
                local x, y = events('battles:invitestate', a), events('battles:invitestate', b)
                return x[#x] and x[#x].data.state == 'staking' and y[#y] and y[#y].data.state == 'staking' end, 2000))
            local gid = got.data.id
            local inState = nil
            check('30 the accepted pair goes to the backend', waitFor(function()
                for _, i in ipairs(stateNow().invites or {}) do if i.id == gid then inState = i return true end end end, 3000))
            check('30 with this server\'s own names and addresses', inState and inState.a.name == 'Rico' and inState.a.ip == '10.7.0.1'
                and inState.b.name == 'Vee' and inState.b.ip == '10.7.0.2' and inState.usd == 0.5)
            pushCommands({ invites = { [gid] = { status = 'staking', left = 290000,
                a = { link = 'https://snakepot.com/games/online-battles?invite=ob-1&k=aaa', staked = false },
                b = { link = 'https://snakepot.com/games/online-battles?invite=ob-1&k=bbb', staked = true } } } })
            local la, lb = nil, nil
            check('30 each player gets a stake link', waitFor(function()
                for _, e in ipairs(events('battles:invitestate', a)) do if e.data.state == 'link' then la = e.data end end
                for _, e in ipairs(events('battles:invitestate', b)) do if e.data.state == 'link' then lb = e.data end end
                return la and lb end, 3000))
            check('30 only their own link', la and lb and la.url:find('k=aaa', 1, true) and lb.url:find('k=bbb', 1, true) and not la.url:find('bbb', 1, true))
            check('30 and who has staked', la and lb and la.themStaked == true and la.meStaked == false and lb.meStaked == true)
            pushCommands({ invites = { [gid] = { status = 'live' } } })
            check('30 both are told it is live', waitFor(function()
                local x, y = events('battles:invitestate', a), events('battles:invitestate', b)
                return x[#x].data.state == 'live' and y[#y].data.state == 'live' end, 3000))
            Wait(1200)
            local still = false
            for _, i in ipairs(stateNow().invites or {}) do if i.id == gid then still = true end end
            check('30 and it is no longer sent to the backend', not still)
        end,
        -- 31. Refusals, a decline, no answer, and a stake link that is not snakepot's.
        function()
            local a = join('Mo', '10.7.1.1'); local b = join('Jo', '10.7.1.2'); local c = join('Lo', '10.7.1.3')
            local function lastErr(id) local x = events('battles:invitestate', id) return x[#x] and x[#x].data end
            source = a; H['battles:invite']({ to = a, usd = 1 })
            check('31 nobody can challenge themself', lastErr(a) and lastErr(a).state == 'error' and #events('battles:invited', a) == 0)
            source = a; H['battles:invite']({ to = b, usd = 0.10 })
            check('31 under $0.25 is refused', lastErr(a).state == 'error' and #events('battles:invited', b) == 0)
            source = a; H['battles:invite']({ to = b, usd = 9999 })
            check('31 over the most is refused', lastErr(a).state == 'error' and #events('battles:invited', b) == 0)
            source = a; H['battles:invite']({ to = 9999, usd = 1 })
            check('31 a player who is not here is refused', lastErr(a).state == 'error')
            source = a; H['battles:invite']({ to = b, usd = 1 })
            local inv = events('battles:invited', b)[1]
            source = c; H['battles:invite']({ to = b, usd = 1 })
            check('31 a player with a challenge going cannot get another', lastErr(c).state == 'error' and #events('battles:invited', b) == 1)
            source = c; H['battles:answer']({ id = inv.data.id, yes = true })
            check('31 nobody else can answer it', lastErr(a).state == 'sent')
            source = b; H['battles:answer']({ id = inv.data.id, yes = false })
            check('31 a decline is passed on', lastErr(a).state == 'declined')
            source = a; H['battles:invite']({ to = c, usd = 1 })
            check('31 one challenge after another needs a moment', lastErr(a).state == 'error')
            Wait(1200)
            source = a; H['battles:invite']({ to = c, usd = 1 })
            check('31 then the next one goes', lastErr(a).state == 'sent')
            check('31 no answer: it runs out', waitFor(function() return lastErr(a).state == 'expired' end, 5000))
            Wait(1200)
            source = a; H['battles:invite']({ to = b, usd = 2 })
            local inv2 = events('battles:invited', b)[2]
            source = b; H['battles:answer']({ id = inv2.data.id, yes = true })
            pushCommands({ invites = { [inv2.data.id] = { status = 'staking', left = 1000,
                a = { link = 'https://evil.example/steal', staked = false }, b = { link = 'javascript:alert(1)', staked = false } } } })
            Wait(2500)
            local anyLink = false
            for _, e in ipairs(events('battles:invitestate', a)) do if e.data.state == 'link' then anyLink = true end end
            for _, e in ipairs(events('battles:invitestate', b)) do if e.data.state == 'link' then anyLink = true end end
            check('31 a stake link that is not snakepot.com is never passed on', not anyLink)
            pushCommands({ invites = { [inv2.data.id] = { status = 'cancelled', why = 'Both stakes were not in on time.' } } })
            check('31 a challenge called off is passed on', waitFor(function() return lastErr(a).state == 'cancelled' and lastErr(b).state == 'cancelled' end, 3000))
        end,
        -- 32. Equal health: both fighters get the lower full health of the two; a silly report is ignored.
        function()
            local bt = battle('t-hp', 'A32', 'B32'); local a = join('A32', bt.a.ip); local b = join('B32', bt.b.ip)
            bt.a.shown = 'EMINEM'; bt.b.shown = '<b>Rival</b>\n'
            P[a].maxHealth = 300; P[b].maxHealth = 200; pushCommands()
            fighting('t-hp')
            local ra, rb = events('battles:round', a)[1], events('battles:round', b)[1]
            check('32 the opponent is shown by their snakepot name', rb.data.opponent == 'EMINEM' and ra.data.myName == 'EMINEM', tostring(rb.data.opponent))
            check('32 a snakepot name is cleaned before it is shown', ra.data.opponent == 'bRival/b', tostring(ra.data.opponent))
            check('32 both get the lower full health', ra.data.health == 200 and rb.data.health == 200, tostring(ra.data.health) .. '/' .. tostring(rb.data.health))
            local bt2 = battle('t-hp2', 'A33', 'B33'); local a2 = join('A33', bt2.a.ip); local b2 = join('B33', bt2.b.ip)
            P[a2].maxHealth = 1; P[b2].maxHealth = 250; pushCommands()
            fighting('t-hp2')
            local r3 = events('battles:round', a2)[1]
            check('32 no snakepot name: the VI-MP name', r3.data.opponent == 'B33' and r3.data.myName == 'A33', tostring(r3.data.opponent))
            check('32 a silly full health is ignored', r3.data.health == 250, tostring(r3.data.health))
        end,
        -- 33. Before the round: both fighters here but not yet ready, a hit between them is cancelled.
        function()
            local bt = battle('t-prehit', 'A35', 'B35'); local a = join('A35', bt.a.ip); local b = join('B35', bt.b.ip)
            P[b].neverReady = true; pushCommands()
            Wait(2500)
            check('33 still waiting', phase('t-prehit') == 'waiting', phase('t-prehit'))
            local c0 = cancels
            hit('A35', 'B35', 30)
            check('33 a hit before the round does no damage', cancels > c0, cancels - c0)
            check('33 and is not a result', result('t-prehit') == nil)
        end,
        -- 34. Caught cheating (not calibration): told why, sent to snakepot.com, put off the server; the other is not.
        function()
            local bt = battle('t-caught', 'A36', 'B36'); local a = join('A36', bt.a.ip); local b = join('B36', bt.b.ip); pushCommands()
            fighting('t-caught'); hit('A36', 'B36', 400)
            waitFor(function() return result('t-caught') ~= nil end)
            local c = events('battles:caught', a)[1]
            check('34 the cheater is told why', c and c.data.test == false and tostring(c.data.why):find('damage') ~= nil, c and c.data.why)
            check('34 and sent to snakepot.com', c and c.data.url:sub(1, #Battles.invite.site) == Battles.invite.site)
            check('34 the other player is not told they cheated', #events('battles:caught', b) == 0)
            check('34 the cheater is put off the server, with the reason', waitFor(function()
                for _, e in ipairs(sent) do if e.ev == 'DROP' and e.id == a and tostring(e.why):find('cheating') then return true end end
            end, 4000))
            check('34 the other player stays', P[b] ~= nil)
        end,
        -- 35. First to 1 kill (the default when the site says nothing): one real kill wins the whole battle.
        function()
            local bt = battle('t-one', 'A37', 'B37'); bt.toWin = nil; join('A37', bt.a.ip); join('B37', bt.b.ip); pushCommands()
            fighting('t-one')
            local r = events('battles:round', idOf('A37'))[1]
            check('35 the screens are told it is first to 1', r and r.data.toWin == 1, r and r.data.toWin)
            hit('A37', 'B37', 60); hit('A37', 'B37', 60); Wait(200); die('B37')
            expect('t-one', 'win', 'A37', '35 one kill wins a first-to-1 battle')
        end,
        -- 36. Between rounds the next one waits for the killed player to respawn, and for at most respawnWaitSeconds.
        function()
            local bt = battle('t-resp', 'A38', 'B38'); local a = join('A38', bt.a.ip); local b = join('B38', bt.b.ip); pushCommands()
            fighting('t-resp')
            P[b].slowRespawn = 7000
            hit('A38', 'B38', 60); hit('A38', 'B38', 60); Wait(200); die('B38')
            local t0 = GetGameTimer()
            waitFor(function() return #events('battles:round', a) >= 2 end, 15000)
            local waited = GetGameTimer() - t0
            check('36 round 2 waits for the killed player to be back', waited >= 6500, waited)
            local r1, r2 = events('battles:round', b)[1], events('battles:round', b)[2]
            check('36 and both get new spots', r2 and flat(r1.data.spawn, r2.data.spawn) > 0.5)
            fighting('t-resp')
            P[b].slowRespawn = nil; P[b].noRespawn = true
            hit('B38', 'A38', 60); hit('B38', 'A38', 60); Wait(200); die('A38')
            local t1 = GetGameTimer()
            waitFor(function() return #events('battles:round', a) >= 3 end, 15000)
            local waited2 = GetGameTimer() - t1
            check('36 a game that never says it is back does not stall the battle', #events('battles:round', a) >= 3 and waited2 < 11000, waited2)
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
    Wait(75000)
    print(('[test] DONE %d passed, %d failed'):format(pass, fail))
end)
