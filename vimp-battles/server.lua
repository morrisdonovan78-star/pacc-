-- Online Battles, server side. THIS is the only place a fight's result comes from: neither player's game can
-- report a win. The backend on the same box talks to it through two files in this resource's folder:
--   data/commands.json  (written by the backend)  the battles to run: who, their internet address, the stake
--   data/state.json     (written here)            who is on the server, each battle's progress, finished results
-- No key or secret is ever needed here: paying is the backend's job, from what this file says.
--
-- Fights happen in the open world, so anyone can watch, but fighters and everyone else are ghosts to each other:
-- every hit between a fighter and anyone but their opponent is cancelled here, both ways, and spectators who come
-- into a fight's circle are moved back out of it (their games also make fighters see-through and not solid).
--
-- A round is WON only when ALL of these hold for the death that ends it:
--   * the dead player is one of the two fighters;
--   * the server's own hit records (weaponDamageEvent, capped by vimp_pvp's damage/rate/range limits) show the
--     opponent did at least Battles.killMinDamage to them this life, with the fight weapon;
--   * the winner was never flagged (outside the circle too long, teleporting, another gun, god mode).
-- A death without that proof wins nothing. Anything that looks like cheating loses the cheater the fight; if the
-- server cannot tell who is at fault, nobody is paid and both are refunded.

local RES = GetCurrentResourceName()
local B = Battles
local battles = {}        -- id -> battle
local order = {}          -- ids in the order they arrived
local results = {}        -- id -> result, kept until the backend acknowledges it
local acked = {}          -- ids whose result the backend has taken
local seq = 0

local function now() return GetGameTimer() end
local function log(fmt, ...) print(('[battles] ' .. fmt):format(...)) end
local function ipOf(id)
    local ep = GetPlayerEndpoint(id) or ''
    return (tostring(ep):match('^%[?([%x%.:]+)%]?:%d+$') or tostring(ep)):lower()
end
local function dist(a, b)
    if not a or not b then return 1e9 end
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end
-- Across the ground only: a fight spot's circle, and "standing on your spawn", ignore height.
local function flat(a, b)
    if not a or not b then return 1e9 end
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end
local function posOf(id)
    if not DoesEntityExist(id) then return nil end
    local p = GetEntityCoords(GetPlayerPed(id))
    if not p or (p.x == 0.0 and p.y == 0.0 and p.z == 0.0) then return nil end
    return { x = p.x, y = p.y, z = p.z }
end
local function tell(id, text)
    if id then TriggerClientEvent('chat:addMessage', id, { args = { 'BATTLE', text } }) end
end
local function sideOf(bt, id)
    if bt.a.id == id then return 'a' end
    if bt.b.id == id then return 'b' end
end
local function other(side) return side == 'a' and 'b' or 'a' end
-- The stake, for the numbers on the players' screens (the backend pays from its own records).
local function money(bt) return { stake = bt.stake or 0, usd = bt.usd or 0, fee = B.feePct or 0.10 } end

-- Which online player is fighter `f`? Their fight name is secret (made from the one-time ticket their PC app
-- claimed), and when the link saw their internet address the address must match too.
local function findFighter(f)
    for _, s in ipairs(GetPlayers()) do
        local id = tonumber(s)
        if GetPlayerName(id) == f.name and (f.ip == '' or ipOf(id) == f.ip) then return id end
    end
end
local function fighterIds()
    local ids = {}
    for _, bt in pairs(battles) do
        if bt.phase ~= 'done' then
            if bt.a.id then ids[bt.a.id] = bt end
            if bt.b.id then ids[bt.b.id] = bt end
        end
    end
    return ids
end

-- ---- fight spots ------------------------------------------------------------------------------------------------
-- A spot no other running battle uses, picked at random; any spot if all are taken.
local function pickArena()
    local used = {}
    for _, bt in pairs(battles) do if bt.phase ~= 'done' and bt.arena then used[bt.arena] = true end end
    local free = {}
    for _, a in ipairs(B.arenas) do if not used[a] then free[#free + 1] = a end end
    local list = #free > 0 and free or B.arenas
    return list[math.random(#list)]
end
-- Two starting points close together, facing each other, somewhere new inside the circle every time.
-- The name a fighter is shown by: their snakepot username when the site sent one, else their VI-MP name.
local function shownName(v, fallback)
    local n = tostring(v or ''):gsub('[%c<>]', ''):sub(1, 24)
    return n ~= '' and n or fallback
end
local function shown(f) return f.shown or f.name end

local function spawnPair(arena)
    local gap = B.spawnGap.min + math.random() * (B.spawnGap.max - B.spawnGap.min)
    local off, oa = math.random() * arena.radius * 0.4, math.random() * 2 * math.pi
    local mx, my = arena.center.x + math.cos(oa) * off, arena.center.y + math.sin(oa) * off
    local ang = math.random() * 2 * math.pi
    local dx, dy = math.cos(ang) * gap / 2, math.sin(ang) * gap / 2
    -- The game's heading: 0 faces +y and it turns anticlockwise, so facing (vx, vy) is atan(-vx, vy).
    local function heading(vx, vy) return (math.deg(math.atan(-vx, vy)) + 360.0) % 360.0 end
    return {
        { x = mx - dx, y = my - dy, z = arena.center.z, heading = heading(dx, dy) },
        { x = mx + dx, y = my + dy, z = arena.center.z, heading = heading(-dx, -dy) },
    }
end

-- ---- finishing ---------------------------------------------------------------------------------------------
local function release(bt)
    for _, side in ipairs({ 'a', 'b' }) do
        local id = bt[side].id
        if id and GetPlayerName(id) then
            TriggerClientEvent('battles:over', id, bt.result, side, money(bt))
        end
    end
end

-- outcome: 'win' (winner = 'a'|'b'), 'refund' (nobody is paid, both get their stake back),
--          'forfeit' (BOTH broke the rules: nobody is paid, the whole pot goes to the house)
local function finish(bt, outcome, winner, reason)
    if bt.phase == 'done' then return end
    bt.phase = 'done'
    -- Calibration (Battles.calibrate when the battle was made): the verdict and every flag go to the log only;
    -- both are refunded in full.
    local flags = bt.flags
    if bt.calibrate then
        for _, f in ipairs(flags) do log('%s CALIBRATION flag, not sent: %s: %s', bt.id, tostring(f.name), tostring(f.what)) end
        if outcome ~= 'refund' then
            log('%s CALIBRATION: the verdict would have been %s %s (%s); refunding both', bt.id, outcome,
                tostring(winner and bt[winner].name or '-'), reason)
            reason = 'calibration test, the verdict would have been ' .. outcome .. (winner and (' for ' .. bt[winner].name) or '') .. ': ' .. reason
            outcome, winner = 'refund', nil
        end
        flags = {}
    end
    bt.result = { id = bt.id, outcome = outcome, winner = winner, reason = reason, score = { bt.score.a, bt.score.b },
                  rounds = bt.rounds, flags = flags, players = { a = bt.a.name, b = bt.b.name } }
    results[bt.id] = bt.result
    log('%s finished: %s %s (%s) score %d-%d', bt.id, outcome, tostring(winner and bt[winner].name or '-'), reason,
        bt.score.a, bt.score.b)
    for _, side in ipairs({ 'a', 'b' }) do
        local id = bt[side].id
        if outcome == 'win' then
            tell(id, side == winner and ('You WON the battle %d-%d. Your winnings are being sent to your wallet.'):format(bt.score[side], bt.score[other(side)])
                or ('You lost the battle (%s).'):format(reason))
        elseif outcome == 'forfeit' then
            tell(id, 'Both players broke the rules (' .. reason .. '). Nobody is paid.')
        else
            tell(id, ('No winner (%s). Both stakes are refunded.'):format(reason))
        end
    end
    release(bt)
    -- Caught cheating: one log line each (who, which battle, the rule and its numbers), a message on their screen,
    -- snakepot.com opened in their browser, and after Battles.caughtKickSeconds they are put off the server (VI-MP
    -- cannot close a game). Calibration: the line and the message only, nobody is put off, and both are refunded.
    for _, side in ipairs({ 'a', 'b' }) do
        local why = bt.cheaters and bt.cheaters[side]
        if why then
            local f = bt[side]
            log('CHEATER %s: %s (snakepot name %s, address %s) broke the rule: %s. Outcome: %s', bt.id, f.name,
                shown(f), f.ip ~= '' and f.ip or '?', why,
                bt.calibrate and 'CALIBRATION, not put off, both refunded' or ('stake lost, ' .. outcome .. ', put off the server'))
            if f.id and GetPlayerName(f.id) then
                TriggerClientEvent('battles:caught', f.id, { why = why, test = bt.calibrate == true, url = B.invite.site .. 'games/online-battles' })
                if not bt.calibrate then
                    local id = f.id
                    SetTimeout(B.caughtKickSeconds * 1000, function()
                        if GetPlayerName(id) then DropPlayer(id, 'Online Battles: caught cheating (' .. why .. '). Your stake is lost.') end
                    end)
                end
            end
        end
    end
end

-- A fighter caught breaking the rules loses the whole fight and the other wins it. The verdict waits
-- Battles.judgeSeconds first: if the other fighter is caught too in that time, NOBODY is paid (forfeit).
-- While judging, deaths and rounds count for nothing, so a cheater cannot win a round in those seconds.
local function cheat(bt, side, what)
    if bt.phase == 'done' then return end
    bt.flags[#bt.flags + 1] = { side = side, name = bt[side].name, what = what, t = now() - bt.started }
    log('%s: %s flagged: %s', bt.id, bt[side].name, what)
    bt.cheaters = bt.cheaters or {}
    if bt.cheaters[side] then return end
    bt.cheaters[side] = what
    if bt.cheaters[other(side)] then
        return finish(bt, 'forfeit', nil, bt.a.name .. ': ' .. bt.cheaters.a .. '; ' .. bt.b.name .. ': ' .. bt.cheaters.b)
    end
    if bt.phase ~= 'judging' then
        bt.phaseBeforeJudging = bt.phase
        bt.phase = 'judging'
        for _, s in ipairs({ 'a', 'b' }) do
            if bt[s].id then TriggerClientEvent('battles:freeze', bt[s].id, true) end
        end
        SetTimeout(B.judgeSeconds * 1000, function()
            if bt.phase ~= 'judging' then return end
            local c = bt.cheaters
            if c.a and c.b then return finish(bt, 'forfeit', nil, bt.a.name .. ': ' .. c.a .. '; ' .. bt.b.name .. ': ' .. c.b) end
            local bad = c.a and 'a' or 'b'
            finish(bt, 'win', other(bad), bt[bad].name .. ' broke the rules: ' .. c[bad])
        end)
    end
end
local function live(bt) return bt.phase == 'fighting' or bt.phase == 'countdown' end

-- ---- rounds -------------------------------------------------------------------------------------------------
local function startRound(bt)
    bt.round = bt.round + 1
    bt.phase = 'countdown'
    bt.roundStarted = now()
    bt.fightFrom = nil
    bt.shotAt = { a = -1e9, b = -1e9 }
    local spawns = spawnPair(bt.arena)
    local health = bt.a.maxHealth and bt.b.maxHealth and math.min(bt.a.maxHealth, bt.b.maxHealth) or bt.a.maxHealth or bt.b.maxHealth
    bt.live = { a = { dmgTaken = 0, fromOpp = 0, hits = {}, outside = nil, last = nil, warned = false, spawn = spawns[1] },
                b = { dmgTaken = 0, fromOpp = 0, hits = {}, outside = nil, last = nil, warned = false, spawn = spawns[2] } }
    for i, side in ipairs({ 'a', 'b' }) do
        local f = bt[side]
        -- A gun other than the fight gun still out from before the round: the warning starts now.
        if f.otherGunAt then f.otherGunAt = now(); TriggerClientEvent('battles:weaponwarn', f.id, B.otherGunGraceSeconds) end
        TriggerClientEvent('battles:round', f.id, {
            id = bt.id, round = bt.round, spawn = spawns[i], center = bt.arena.center, radius = bt.arena.radius,
            weapon = B.weapon, ammo = B.ammo, countdown = B.countdownSeconds, money = money(bt),
            me = bt.score[side], them = bt.score[other(side)], opponent = shown(bt[other(side)]), myName = shown(bt[side]), toWin = bt.toWin,
            opponentId = bt[other(side)].id, health = health,
        })
    end
    -- Positions are only checked once both have been moved and frozen; the countdown covers the move.
    SetTimeout((B.countdownSeconds + 2) * 1000, function()
        if bt.phase == 'countdown' then bt.phase = 'fighting'; bt.fightFrom = now() end
    end)
    log('%s round %d (%d-%d) at %s', bt.id, bt.round, bt.score.a, bt.score.b, bt.arena.name or '?')
end

local function endRound(bt, winner, why)
    bt.rounds[#bt.rounds + 1] = { n = bt.round, winner = winner, why = why,
        hits = { a = bt.live.a.hits, b = bt.live.b.hits } }
    if winner then bt.score[winner] = bt.score[winner] + 1 end
    for _, side in ipairs({ 'a', 'b' }) do
        tell(bt[side].id, winner and ((side == winner and 'Round won' or 'Round lost') .. (' (%s). %d-%d'):format(why, bt.score[side], bt.score[other(side)]))
            or ('Round %d: nobody wins it (%s).'):format(bt.round, why))
        if bt[side].id then
            TriggerClientEvent('battles:roundover', bt[side].id, { result = winner and (side == winner and 'won' or 'lost') or 'none',
                me = bt.score[side], them = bt.score[other(side)], why = why })
        end
    end
    if winner and bt.score[winner] >= bt.toWin then return finish(bt, 'win', winner, 'won ' .. bt.score[winner] .. '-' .. bt.score[other(winner)]) end
    -- Rounds nobody won (a fall, time out) count too: first to 1 is called off after 3 rounds, first to 2 after 5.
    if bt.round >= bt.toWin * 2 + 1 then return finish(bt, 'refund', nil, 'no winner after ' .. bt.round .. ' rounds') end
    -- The next round waits until both games say their player is alive and in the world again (the one killed
    -- respawns first), at least betweenMinSeconds and at most respawnWaitSeconds; then both get a new pair of spots.
    bt.phase = 'between'
    bt.betweenAt = now()
    bt.a.respawned, bt.b.respawned = false, false
end


-- ---- the server's own evidence --------------------------------------------------------------------------------
-- Every hit the server accepted (vimp_pvp has already capped its damage, rate and range on top of these).
local function firstNumber(...)
    for _, v in ipairs({ ... }) do if tonumber(v) then return tonumber(v) end end
end
local function judging(bt) return bt.phase == 'judging' end
AddEventHandler('weaponDamageEvent', function(sender, data)
    local from = tonumber(sender) or tonumber(source)
    data = type(data) == 'table' and data or {}
    local target = firstNumber(data.hitGlobalId, type(data.hitGlobalIds) == 'table' and data.hitGlobalIds[1] or nil,
        data.target, data.victim, data.targetId)
    local dmg = firstNumber(data.weaponDamage, data.damage, data.amount) or 0
    local weapon = firstNumber(data.weaponType, data.weapon, data.weaponHash)
    if B.debug then log('hit raw from=%s data=%s', tostring(from), json.encode(data)) end
    local ids = fighterIds()
    local bt = (from and ids[from]) or (target and ids[target])
    if not bt then return end
    local fs, ts = sideOf(bt, from), sideOf(bt, target)
    -- Ghosts: a fighter can hurt only their opponent (no spectator, no car, nothing else), and nobody outside the
    -- fight can hurt a fighter. Whatever else the hit means, it does no damage.
    local crossing = (fs and ts ~= other(fs)) or (ts and fs ~= other(ts))
    if crossing then CancelEvent() end
    -- Before a round runs (waiting, both parked, between rounds) no hit between the two counts or does any damage.
    if not (live(bt) or judging(bt)) then if not crossing then CancelEvent() end return end
    if fs then
        -- Checks on the SHOOTER, whatever they hit.
        bt.shotAt[fs] = now()
        if bt.phase == 'countdown' then return cheat(bt, fs, 'fired during the countdown') end
        if weapon and weapon ~= 0 and weapon ~= B.weapon then return cheat(bt, fs, ('hit with another weapon (0x%X)'):format(weapon)) end
        if dmg > B.maxHitDamage then return cheat(bt, fs, ('one hit did %d damage (the fight gun does at most %d)'):format(dmg, B.maxHitDamage)) end
        local S = bt.shots[fs]
        local t = now()
        S[#S + 1] = t
        while #S > 0 and t - S[1] > 1000 do table.remove(S, 1) end
        if #S > B.maxHitsPerSecond then return cheat(bt, fs, ('%d hits in one second'):format(#S)) end
        if ts and ts ~= fs then
            local d = dist(posOf(bt[fs].id), posOf(bt[ts].id))
            if d < 1e8 and d > B.maxHitMetres then return cheat(bt, fs, ('hit from %.0f m away'):format(d)) end
        end
    end
    if not ts or not bt.live then return end
    local L = bt.live[ts]
    if fs == other(ts) then
        L.dmgTaken = L.dmgTaken + dmg
        L.fromOpp = L.fromOpp + dmg
        L.hits[#L.hits + 1] = { t = now() - bt.roundStarted, dmg = dmg, w = weapon }
    elseif not fs then
        -- Cancelled above. Until a real fight shows a cancelled hit truly does nothing, the round is not trusted.
        bt.flags[#bt.flags + 1] = { side = ts, what = 'hit by a player outside the fight (cancelled)', t = now() - bt.started }
        if B.voidOnOutsideHit then bt.outsideHit = true end
    end
    if L.dmgTaken >= B.godModeDamage then return cheat(bt, ts, 'took ' .. L.dmgTaken .. ' damage without dying') end
end)

-- The gun each fighter holds, as the server sees it. Empty hands and the fight gun are the only allowed ones; a
-- saved game's own gun gets a warning, and still out after Battles.otherGunGraceSeconds it loses (see watch).
AddEventHandler('playerWeaponChanged', function(a1, a2)
    local id, weapon = tonumber(source), nil
    if B.debug then log('weapon raw src=%s %s %s', tostring(source), tostring(a1), tostring(a2)) end
    if not id or id == 0 then id, weapon = tonumber(a1), tonumber(a2) else weapon = tonumber(a1) end
    local bt = id and fighterIds()[id]
    if not bt then return end
    local f = bt[sideOf(bt, id)]
    if weapon and weapon ~= 0 and weapon ~= B.weapon then
        if not f.otherGunAt then
            f.otherGunAt = now()
            if live(bt) or judging(bt) then TriggerClientEvent('battles:weaponwarn', id, B.otherGunGraceSeconds) end
        end
    else
        f.otherGunAt = nil
    end
end)

-- A death. Only the server's records decide what it means; while a cheat is being judged, deaths count for nothing.
AddEventHandler('playerDied', function(...)
    local id = tonumber(source)
    if B.debug then log('died raw src=%s args=%s', tostring(source), json.encode({ ... })) end
    local bt = id and fighterIds()[id]
    if not bt or not live(bt) then return end
    local dead = sideOf(bt, id)
    local opp = other(dead)
    local L = bt.live[dead]
    if bt.phase == 'countdown' then
        return endRound(bt, nil, bt[dead].name .. ' died before the round began')
    end
    if bt.outsideHit then
        bt.outsideHit = false
        return endRound(bt, nil, 'someone outside the fight interfered')
    end
    if L.fromOpp >= B.killMinDamage and #L.hits > 0 then
        return endRound(bt, opp, ('killed by %s, %d damage in %d hits'):format(shown(bt[opp]), L.fromOpp, #L.hits))
    end
    -- Died with no real hits from the opponent (a fall, a suicide, an explosion): nobody wins the round.
    bt.selfDeaths[dead] = bt.selfDeaths[dead] + 1
    if bt.selfDeaths[dead] >= B.selfDeathsToLose then
        return finish(bt, 'win', opp, bt[dead].name .. ' died without being shot ' .. bt.selfDeaths[dead] .. ' times')
    end
    endRound(bt, nil, bt[dead].name .. ' died without being shot')
end)

-- ---- connections --------------------------------------------------------------------------------------------
local function licenseOf(id)
    for _, ident in ipairs(GetPlayerIdentifiers(id) or {}) do
        local l = tostring(ident):match('^license:(.+)$')
        if l then return l end
    end
end
-- Someone using a fighter's name from another internet address is not let in while that fight runs.
AddEventHandler('playerConnecting', function(name, setKickReason, deferrals)
    for _, bt in pairs(battles) do
        if bt.phase ~= 'done' then
            for _, side in ipairs({ 'a', 'b' }) do
                local f = bt[side]
                if f.name == name and ((f.ip ~= '' and ipOf(source) ~= f.ip) or f.id) then
                    setKickReason('That name is already in an Online Battle. Use your own name.')
                    CancelEvent()
                    log('refused %s from another address during %s', name, bt.id)
                    return
                end
            end
        end
    end
end)

AddEventHandler('playerDropped', function()
    local id = tonumber(source)
    local bt = id and fighterIds()[id]
    if not bt or bt.phase == 'done' then return end
    local side = sideOf(bt, id)
    bt[side].id = nil
    bt[side].goneAt = now()
    log('%s: %s left the server', bt.id, bt[side].name)
    tell(bt[other(side)].id, bt[side].name .. ' left. They have ' .. B.reconnectSeconds .. ' seconds to come back.')
end)

-- Each game also says its player's full health (a story save can raise it). Both fighters get the LOWER of the two
-- every round, so neither starts with more; a game that lies can only lower it, for both.
RegisterNetEvent('battles:ready', function(info)
    local id = tonumber(source)
    local bt = id and fighterIds()[id]
    if not bt then return end
    local f = bt[sideOf(bt, id)]
    f.ready = true
    local h = type(info) == 'table' and tonumber(info.maxHealth)
    if h and h >= B.minFightHealth and h <= B.maxFightHealth then f.maxHealth = math.floor(h) end
end)

-- Between rounds: this game's player is alive and in the world again.
RegisterNetEvent('battles:respawned', function()
    local id = tonumber(source)
    local bt = id and fighterIds()[id]
    if bt and bt.phase == 'between' then bt[sideOf(bt, id)].respawned = true end
end)

-- A fighter's own game says it fired (a miss reaches the server as nothing else). It only ever shows the
-- shooter to their opponent's tracker, so a game that lies about it gains nothing.
RegisterNetEvent('battles:shot', function()
    local id = tonumber(source)
    local bt = id and fighterIds()[id]
    if bt and bt.shotAt and bt.phase == 'fighting' then bt.shotAt[sideOf(bt, id)] = now() end
end)

-- ---- the loop -----------------------------------------------------------------------------------------------
local function inVehicle(id)
    if not IsPedInAnyVehicle then return false end
    local ok, r = pcall(IsPedInAnyVehicle, GetPlayerPed(id), false)
    return ok and r and r ~= 0
end

-- Position checks for one fighter, every half second while a round runs (and while a cheat is judged).
local function watch(bt, side, t)
    local f, L = bt[side], bt.live and bt.live[side]
    if not L or not f.id then return end
    if f.otherGunAt and t - f.otherGunAt > B.otherGunGraceSeconds * 1000 then
        return cheat(bt, side, ('kept another gun out for more than %d seconds'):format(B.otherGunGraceSeconds))
    end
    local p = posOf(f.id)
    if not p then return end
    if inVehicle(f.id) then return cheat(bt, side, 'got into a vehicle') end
    -- The game moves each fighter to their round spawn a moment after the round starts: until they are seen
    -- standing on it, that move is not theirs, so nothing is measured from where they were before.
    if not L.placed then
        if flat(p, L.spawn) <= 6.0 then L.placed = true
        elseif bt.phase == 'countdown' then return end
    end
    if L.last and dist(p, L.last) > B.teleportMetres then return cheat(bt, side, ('moved %.0f m in half a second'):format(dist(p, L.last))) end
    -- Running speed, flat ground only (a fall is vertical): averaged over the last 2 seconds.
    L.trail = L.trail or {}
    L.trail[#L.trail + 1] = { t = t, x = p.x, y = p.y }
    while #L.trail > 1 and t - L.trail[1].t > 2000 do table.remove(L.trail, 1) end
    local first = L.trail[1]
    if t - first.t >= 1500 then
        local dx, dy = p.x - first.x, p.y - first.y
        local v = math.sqrt(dx * dx + dy * dy) / ((t - first.t) / 1000)
        if v > B.maxRunSpeed then return cheat(bt, side, ('ran at %.0f m/s'):format(v)) end
    end
    L.last = p
    if bt.phase == 'countdown' then
        -- Frozen for the count: once placed, nobody may walk off their spot before FIGHT.
        L.frozenAt = L.frozenAt or p
        if dist(p, L.frozenAt) > B.countdownMoveMetres then return cheat(bt, side, 'moved during the countdown') end
        return
    end
    if flat(p, bt.arena.center) > bt.arena.radius then
        L.outside = L.outside or t
        if not L.warned then L.warned = true; TriggerClientEvent('battles:warn', f.id, B.outsideGraceSeconds) end
        if t - L.outside > B.outsideGraceSeconds * 1000 then return cheat(bt, side, 'left the fight area') end
    else
        L.outside, L.warned = nil, false
    end
end

-- The opponent tracker: each fighter is told where the other is for the first seconds of a round, and again
-- for a moment whenever the other fires.
local function track(bt, t)
    if bt.phase ~= 'fighting' or not bt.fightFrom then return end
    for _, side in ipairs({ 'a', 'b' }) do
        local me, opp = bt[side], bt[other(side)]
        if me.id and opp.id then
            local on = t - bt.fightFrom < B.revealSeconds * 1000 or t - bt.shotAt[other(side)] < B.shotRevealSeconds * 1000
            local p = on and posOf(opp.id)
            if p then
                me.tracking = true
                TriggerClientEvent('battles:track', me.id, { x = p.x, y = p.y, z = p.z, shot = t - bt.fightFrom >= B.revealSeconds * 1000 })
            elseif me.tracking then
                me.tracking = false
                TriggerClientEvent('battles:track', me.id, false)
            end
        end
    end
end

-- Spectators are kept outside the circle of every fight that has someone in it (they can watch, not get in the
-- way): their game is told to step them back out, on foot or in a car.
local function keepOut(bt, fighters, t)
    if not bt.arena or not (bt.a.id or bt.b.id) then return end
    if bt.phase == 'waiting' and not (bt.a.parked or bt.b.parked) then return end
    bt.keptOut = bt.keptOut or {}
    for _, s in ipairs(GetPlayers()) do
        local id = tonumber(s)
        if not fighters[id] and (bt.keptOut[id] or -1e9) < t - 1000 then
            local p = posOf(id)
            if p and flat(p, bt.arena.center) < bt.arena.radius + B.keepOutMetres then
                bt.keptOut[id] = t
                TriggerClientEvent('battles:keepout', id, { x = bt.arena.center.x, y = bt.arena.center.y,
                    r = bt.arena.radius + B.keepOutMetres })
            end
        end
    end
end

local function hello(bt, side)
    return { id = bt.id, opponent = shown(bt[other(side)]), myName = shown(bt[side]), money = money(bt), toWin = bt.toWin }
end

local function tick(bt, fighters)
    local t = now()
    if bt.phase == 'done' then return end
    -- Who is here (a rejoin gets a new server id). The game install's license is pinned at first sight, so
    -- nobody else can take a fighter's place mid-fight even from the same address.
    for _, side in ipairs({ 'a', 'b' }) do
        local f = bt[side]
        if not f.id and f.name ~= '' then
            local id = findFighter(f)
            if id then
                local lic = licenseOf(id)
                if f.license and lic and lic ~= f.license then
                    DropPlayer(id, 'You are not the player who joined this Online Battle.')
                    log('%s: dropped %s, another game install than the fighter', bt.id, f.name)
                else
                    f.license = f.license or lic
                    local cameBack = f.goneAt ~= nil
                    f.id, f.goneAt, f.ready, f.parked, f.otherGunAt = id, nil, false, false, nil
                    f.helloAt = t
                    TriggerClientEvent('battles:hello', id, hello(bt, side))
                    log('%s: %s is here (id %d)', bt.id, f.name, id)
                    -- Back in the middle of a round: that round counts for nobody, and a fresh one starts once both are ready.
                    if cameBack and live(bt) then
                        bt.waitReady = true
                        endRound(bt, nil, f.name .. ' reconnected')
                        if bt.phase == 'done' then return end
                        bt.phase = 'between'
                    end
                end
            end
        end
    end
    -- A game that has not said ready is told again every 3 s: the first message can arrive before its game
    -- has loaded this resource, and is then lost.
    for _, side in ipairs({ 'a', 'b' }) do
        local f = bt[side]
        if f.id and not f.ready and t - (f.helloAt or 0) > 3000 then
            f.helloAt = t
            TriggerClientEvent('battles:hello', f.id, hello(bt, side))
        end
    end
    -- Voice: each fighter talks straight to the other, at any distance, for the whole battle.
    if bt.a.id and bt.b.id then
        local pair = bt.a.id .. ':' .. bt.b.id
        if bt.voicePair ~= pair then
            bt.voicePair = pair
            TriggerClientEvent('battles:voice', bt.a.id, bt.b.id)
            TriggerClientEvent('battles:voice', bt.b.id, bt.a.id)
        end
    else
        bt.voicePair = nil
    end
    keepOut(bt, fighters, t)
    if bt.phase == 'judging' then
        for _, side in ipairs({ 'a', 'b' }) do watch(bt, side, t) end
        return
    end
    if bt.phase == 'waiting' then
        -- Whoever is in waits frozen on their own spot at the fight's place.
        for i, side in ipairs({ 'a', 'b' }) do
            local f = bt[side]
            if f.id and f.ready and not f.parked then
                f.parked = true
                bt.parkSpawns = bt.parkSpawns or spawnPair(bt.arena)
                TriggerClientEvent('battles:park', f.id, { spawn = bt.parkSpawns[i], opponent = bt[other(side)].name ~= '' and shown(bt[other(side)]) or nil, myName = shown(f), money = money(bt), toWin = bt.toWin,
                    weapon = B.weapon, ammo = B.ammo })
            end
        end
        if bt.b.name == '' then return end   -- no opponent yet: the host waits as long as the challenge is up
        if t - bt.started > B.showUpSeconds * 1000 then
            return finish(bt, 'refund', nil, 'both players were not on the server in time')
        end
        -- The countdown needs BOTH fighters on the server, in the world, and with a clean game-file report.
        local files = not B.requireFileCheck or (bt.filesOk and bt.filesOk.a and bt.filesOk.b)
        if bt.a.id and bt.b.id and bt.a.ready and bt.b.ready and not files and not bt.toldFiles then
            bt.toldFiles = true
            tell(bt.a.id, 'Checking both games for mods before the fight…'); tell(bt.b.id, 'Checking both games for mods before the fight…')
        end
        if bt.a.id and bt.b.id and bt.a.ready and bt.b.ready and files then
            bt.bothSince = bt.bothSince or t
            if t - bt.bothSince > 3000 then startRound(bt) end
        else
            bt.bothSince = nil
        end
        return
    end
    -- A fighter gone too long loses; while one is away the fight waits.
    for _, side in ipairs({ 'a', 'b' }) do
        local f = bt[side]
        if not f.id then
            if f.goneAt and t - f.goneAt > B.reconnectSeconds * 1000 then
                return finish(bt, 'win', other(side), f.name .. ' left the fight')
            end
            return
        end
    end
    if bt.phase == 'between' then
        -- After a reconnect the next round waits until the returning game is in the world again.
        if bt.waitReady then
            if bt.a.ready and bt.b.ready then bt.waitReady = nil; startRound(bt) end
            return
        end
        local since = t - (bt.betweenAt or t)
        if (since >= B.betweenMinSeconds * 1000 and bt.a.respawned and bt.b.respawned) or since >= B.respawnWaitSeconds * 1000 then
            startRound(bt)
        end
        return
    end
    if not live(bt) then return end
    if bt.phase == 'fighting' and t - bt.roundStarted > (B.roundSeconds + B.countdownSeconds + 2) * 1000 then
        return endRound(bt, nil, 'time ran out')
    end
    for _, side in ipairs({ 'a', 'b' }) do
        watch(bt, side, t)
        if bt.phase == 'done' or bt.phase == 'judging' then return end
    end
    track(bt, t)
end

-- Every game is told who is fighting, so it can show fighters (and, to a fighter, everyone else) as ghosts.
local lastGhosts, ghostsAt = nil, 0
local function sendGhosts()
    local list = {}
    for id in pairs(fighterIds()) do list[#list + 1] = id end
    table.sort(list)
    local key = table.concat(list, ',')
    if key ~= lastGhosts or now() - ghostsAt > 5000 then
        lastGhosts, ghostsAt = key, now()
        TriggerClientEvent('battles:ghosts', -1, list)
    end
end

-- ---- challenges made in the game -----------------------------------------------------------------------------
-- One player challenges another (the Battles panel, or looking at them) and the other accepts. The pair goes to the
-- backend in state.json, which makes it a battle and sends each player a private stake link back in
-- commands.json. Nothing here touches money. The names and addresses sent are this server's own, and the backend
-- checks the stake again; a game can only say whom it challenges and for how much.
local invites = {}         -- id -> { id, from, to, usd, at, state = 'asked' | 'accepted', a, b, told }
local lastInvite = {}      -- player id -> when they last sent a challenge
local ID_CHARS = '0123456789abcdefghijklmnopqrstuvwxyz'
local function inviteId()
    local t = {}
    for i = 1, 12 do local k = math.random(1, #ID_CHARS); t[i] = ID_CHARS:sub(k, k) end
    return table.concat(t)
end
local function playing(id) local n = id and GetPlayerName(id) return n ~= nil and n ~= '' end
local function inviteOf(id)
    for _, inv in pairs(invites) do if inv.from == id or inv.to == id then return inv end end
end
local function nameOf(id) return GetPlayerName(id) or 'They' end
local function tellBoth(inv, state, extra)
    for _, who in ipairs({ inv.from, inv.to }) do
        local s = { id = inv.id, state = state, usd = inv.usd, name = nameOf(who == inv.from and inv.to or inv.from) }
        for k, v in pairs(extra or {}) do s[k] = v end
        TriggerClientEvent('battles:invitestate', who, s)
    end
end

RegisterNetEvent('battles:who', function()
    local me = tonumber(source)
    local busy = fighterIds()
    local list = {}
    for _, s in ipairs(GetPlayers()) do
        local id = tonumber(s)
        if id ~= me then list[#list + 1] = { id = id, name = GetPlayerName(id), busy = busy[id] ~= nil or inviteOf(id) ~= nil } end
    end
    TriggerClientEvent('battles:who', me, list)
end)

RegisterNetEvent('battles:invite', function(d)
    local from = tonumber(source)
    local function no(text) TriggerClientEvent('battles:invitestate', from, { state = 'error', text = text }) end
    if type(d) ~= 'table' or not from then return end
    local to = tonumber(d.to)
    local usd = math.floor((tonumber(d.usd) or 0) * 100 + 0.5) / 100
    local t = now()
    if not to or to == from or not playing(to) then return no('That player is not in the server.') end
    if not (usd >= B.invite.minUsd and usd <= B.invite.maxUsd) then
        return no(('The stake must be $%.2f to $%d.'):format(B.invite.minUsd, B.invite.maxUsd))
    end
    local busy = fighterIds()
    if busy[from] then return no('You are in a battle.') end
    if busy[to] then return no(nameOf(to) .. ' is in a battle.') end
    if inviteOf(from) then return no('You already have a challenge going.') end
    if inviteOf(to) then return no(nameOf(to) .. ' already has a challenge going.') end
    if lastInvite[from] and t - lastInvite[from] < B.invite.cooldownSeconds * 1000 then return no('Wait a few seconds before the next challenge.') end
    lastInvite[from] = t
    local id = inviteId()
    invites[id] = { id = id, from = from, to = to, usd = usd, at = t, state = 'asked' }
    TriggerClientEvent('battles:invited', to, { id = id, from = from, name = GetPlayerName(from), usd = usd, seconds = B.invite.answerSeconds })
    TriggerClientEvent('battles:invitestate', from, { id = id, state = 'sent', name = GetPlayerName(to), usd = usd })
    log('challenge %s: %s -> %s for $%.2f', id, GetPlayerName(from), GetPlayerName(to), usd)
end)

RegisterNetEvent('battles:answer', function(d)
    local me = tonumber(source)
    local inv = type(d) == 'table' and invites[tostring(d.id or '')] or nil
    if not inv or inv.to ~= me or inv.state ~= 'asked' then return end
    if d.yes == true then
        -- The two connections as they are now: the fight will be between exactly these two.
        inv.state, inv.acceptedAt = 'accepted', now()
        inv.a = { name = GetPlayerName(inv.from), ip = ipOf(inv.from) }
        inv.b = { name = GetPlayerName(inv.to), ip = ipOf(inv.to) }
        tellBoth(inv, 'staking')
        log('challenge %s accepted', inv.id)
    else
        TriggerClientEvent('battles:invitestate', inv.from, { id = inv.id, state = 'declined', name = nameOf(me), usd = inv.usd })
        invites[inv.id] = nil
    end
end)

-- Unanswered challenges run out; one whose sender left is dropped.
local function inviteTimeouts()
    local t = now()
    for id, inv in pairs(invites) do
        if inv.state == 'asked' and (t - inv.at > B.invite.answerSeconds * 1000 or not playing(inv.from) or not playing(inv.to)) then
            if playing(inv.from) then TriggerClientEvent('battles:invitestate', inv.from, { id = id, state = 'expired', name = nameOf(inv.to), usd = inv.usd }) end
            invites[id] = nil
        end
    end
end

-- What the backend says about each accepted challenge: each side's stake link while staking, then live or off.
local function inviteNews(c)
    local t = now()
    local news = type(c.invites) == 'table' and c.invites or {}
    local site = B.invite.site
    for id, inv in pairs(invites) do
        if inv.state == 'accepted' then
            local n = news[id]
            if type(n) == 'table' then
                if n.status == 'staking' then
                    inv.told = inv.told or {}
                    for _, side in ipairs({ 'a', 'b' }) do
                        local who = side == 'a' and inv.from or inv.to
                        local mine, theirs = type(n[side]) == 'table' and n[side] or {}, type(n[other(side)]) == 'table' and n[other(side)] or {}
                        local link = tostring(mine.link or '')
                        if link:sub(1, #site) == site and playing(who) then
                            local key = link .. tostring(mine.staked) .. tostring(theirs.staked)
                            local told = inv.told[side]
                            -- Each change at once, and every 20 s for the time left.
                            if not told or told.key ~= key or t - told.at > 20000 then
                                inv.told[side] = { key = key, at = t }
                                TriggerClientEvent('battles:invitestate', who, { id = id, state = 'link', url = link, usd = inv.usd,
                                    name = nameOf(side == 'a' and inv.to or inv.from), left = tonumber(n.left) or 0,
                                    meStaked = mine.staked == true, themStaked = theirs.staked == true })
                            end
                        end
                    end
                elseif n.status == 'live' or n.status == 'settling' or n.status == 'done' then
                    tellBoth(inv, 'live'); invites[id] = nil
                else
                    tellBoth(inv, 'cancelled', { text = type(n.why) == 'string' and n.why or nil }); invites[id] = nil
                end
            elseif t - inv.acceptedAt > 60000 then
                tellBoth(inv, 'failed'); invites[id] = nil
            end
        end
    end
end

local function readCommands()
    local raw = LoadResourceFile(RES, 'data/commands.json')
    if not raw or raw == '' then return end
    local ok, c = pcall(json.decode, raw)
    if not ok or type(c) ~= 'table' then return end
    for _, id in ipairs(type(c.ack) == 'table' and c.ack or {}) do
        id = tostring(id)
        if results[id] then results[id] = nil; acked[id] = true end
    end
    local listed = {}
    for _, b in ipairs(type(c.battles) == 'table' and c.battles or {}) do
        local id = tostring(b.id or '')
        listed[id] = true
        -- A host waiting for an opponent (b has no name yet) is sent again with the opponent once they are in.
        local have = battles[id]
        if have and have.phase == 'waiting' and have.b.name == '' and type(b.b) == 'table' and tostring(b.b.name or '') ~= '' then
            have.b = { name = tostring(b.b.name), ip = tostring(b.b.ip or ''):lower(), shown = shownName(b.b.shown, tostring(b.b.name)) }
            have.started = now()
            if have.a.id then TriggerClientEvent('battles:hello', have.a.id, hello(have, 'a')) end
            log('%s: opponent %s is coming', id, have.b.name)
        end
        local ok2 = id ~= '' and type(b.a) == 'table' and type(b.b) == 'table' and b.a.name and b.b.name and b.a.ip and b.b.ip
        if ok2 and not battles[id] and not results[id] and not acked[id] then
            battles[id] = { id = id, phase = 'waiting', started = now(), round = 0, arena = pickArena(), calibrate = B.calibrate == true,
                toWin = tonumber(b.toWin) == 2 and 2 or 1,   -- first to 1 kill (the default) or first to 2, picked on snakepot
                stake = math.floor(tonumber(b.stake) or 0), usd = tonumber(b.usd) or 0,
                a = { name = tostring(b.a.name), ip = tostring(b.a.ip or ''):lower(), shown = shownName(b.a.shown, tostring(b.a.name)) },
                b = { name = tostring(b.b.name), ip = tostring(b.b.ip or ''):lower(), shown = shownName(b.b.shown, tostring(b.b.name)) },
                score = { a = 0, b = 0 }, selfDeaths = { a = 0, b = 0 }, rounds = {}, flags = {},
                shots = { a = {}, b = {} }, shotAt = { a = -1e9, b = -1e9 }, cheaters = {} }
            order[#order + 1] = id
            log('%s: new battle %s vs %s at %s', id, b.a.name, b.b.name, battles[id].arena.name or '?')
        end
    end
    -- A waiting host whose challenge is gone (cancelled, refunded) is let go, unfrozen.
    if type(c.battles) == 'table' then
        for i = #order, 1, -1 do
            local id = order[i]
            local bt = battles[id]
            if bt and bt.phase == 'waiting' and bt.b.name == '' and not listed[id] then
                if bt.a.id then
                    TriggerClientEvent('battles:over', bt.a.id, { outcome = 'cancelled', reason = 'Your challenge was cancelled. Your stake is refunded.' }, 'a', money(bt))
                end
                log('%s: challenge withdrawn, host released', id)
                battles[id] = nil; table.remove(order, i)
            end
        end
    end
    -- Verdicts the battles service reads from this server's own log, which Lua cannot see: the game-file check
    -- ("integrity: <name> ... would be refused"). A fighter whose game runs files outside the installer's is cheating.
    for _, fl in ipairs(type(c.flags) == 'table' and c.flags or {}) do
        local bt = battles[tostring(fl.battle or '')]
        if bt and bt.phase ~= 'done' and (fl.side == 'a' or fl.side == 'b') then
            bt.seenFlags = bt.seenFlags or {}
            local key = fl.side .. ':' .. tostring(fl.what)
            if not bt.seenFlags[key] then bt.seenFlags[key] = true; cheat(bt, fl.side, tostring(fl.what or 'flagged by the server')) end
        end
    end
    if type(c.filesOk) == 'table' then
        for id, v in pairs(c.filesOk) do
            local bt = battles[tostring(id)]
            if bt and type(v) == 'table' then bt.filesOk = { a = v.a == true, b = v.b == true } end
        end
    end
    for _, id in ipairs(type(c.cancel) == 'table' and c.cancel or {}) do
        local bt = battles[tostring(id)]
        if bt and bt.phase == 'waiting' then finish(bt, 'refund', nil, 'cancelled') end
    end
    inviteNews(c)
end

local function writeState()
    seq = seq + 1
    local players = {}
    local busy = fighterIds()          -- in a battle (waiting or fighting): the site and vimp-story leave them alone
    for _, s in ipairs(GetPlayers()) do
        local id = tonumber(s)
        players[#players + 1] = { id = id, name = GetPlayerName(id), ip = ipOf(id), bucket = GetPlayerRoutingBucket(id), fighting = busy[id] ~= nil }
    end
    local live, res = {}, {}
    for _, id in ipairs(order) do
        local bt = battles[id]
        if bt and bt.phase ~= 'done' then
            live[#live + 1] = { id = id, phase = bt.phase, round = bt.round, score = { bt.score.a, bt.score.b },
                here = { a = bt.a.id ~= nil, b = bt.b.id ~= nil } }
        end
    end
    for _, r in pairs(results) do res[#res + 1] = r end
    local inv = {}
    for id, i in pairs(invites) do
        if i.state == 'accepted' then inv[#inv + 1] = { id = id, usd = i.usd, a = i.a, b = i.b } end
    end
    SaveResourceFile(RES, 'data/state.json', json.encode({ seq = seq, players = players, battles = live, results = res, invites = inv }), -1)
end

CreateThread(function()
    if os and os.time then math.randomseed(os.time()) end
    local names = {}
    for _, a in ipairs(B.arenas) do names[#names + 1] = a.name or '?' end
    log('ready: %d fight spots (%s), weapon 0x%X%s', #B.arenas, table.concat(names, ', '), B.weapon,
        B.calibrate and ', CALIBRATION: every battle is refunded' or '')
    local n = 0
    while true do
        Wait(500)
        n = n + 1
        if n % 2 == 0 then readCommands() end
        local fighters = fighterIds()
        for _, id in ipairs(order) do
            local bt = battles[id]
            if bt then
                local ok, err = pcall(tick, bt, fighters)
                if not ok then log('%s tick error: %s', id, tostring(err)) end
            end
        end
        sendGhosts()
        if n % 2 == 0 then inviteTimeouts() end
        -- Finished battles leave memory once their result is taken.
        for i = #order, 1, -1 do
            local id = order[i]
            if battles[id] and battles[id].phase == 'done' and acked[id] then battles[id] = nil; table.remove(order, i) end
        end
        if n % 2 == 0 then writeState() end
    end
end)

RegisterCommand('battles', function(src)
    if src ~= 0 then return end
    for _, id in ipairs(order) do
        local bt = battles[id]
        if bt then print(('%s %s round %d %d-%d at %s a=%s(%s) b=%s(%s)'):format(id, bt.phase, bt.round, bt.score.a, bt.score.b,
            bt.arena and bt.arena.name or '?', bt.a.name, tostring(bt.a.id), bt.b.name, tostring(bt.b.id))) end
    end
end, true)
