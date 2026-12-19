-- TEST ONLY. Never shipped: the fxmanifest used for this run lists it before server.lua, so the real story script
-- runs unchanged against fake players, and the checks read the same data/grants.json snakepot's api/story.js reads.
-- Run: scripts/test-story-lua.ps1
Story.inviteSeconds = 4
Story.inviteCooldown = 1

local P, nextId, files, H, sent = {}, 100, {}, {}, {}
local realAdd = AddEventHandler
AddEventHandler = function(name, fn) H[name] = fn; return realAdd(name, fn) end
RegisterNetEvent = function(name, fn) if fn then H[name] = fn end end
GetPlayerName = function(id) return P[tonumber(id)] and P[tonumber(id)].name or nil end
LoadResourceFile = function(_, path) return files[path] end
SaveResourceFile = function(_, path, data) files[path] = data; return true end
TriggerClientEvent = function(ev, id, data) sent[#sent + 1] = { ev = ev, id = tonumber(id), data = data } end

local passed, failed = 0, 0
local function check(name, ok, detail)
    if ok then passed = passed + 1; print('[test] ok   ' .. name)
    else failed = failed + 1; print('[test] FAIL ' .. name .. (detail ~= nil and ('  (' .. tostring(detail) .. ')') or '')) end
end
local function as(id, ev, arg) source = id; H[ev](arg) end
local function join(name, key)
    nextId = nextId + 1
    P[nextId] = { name = name }
    if key then as(nextId, 'story:hello', key) end
    return nextId
end
local function leave(id) P[id] = nil; source = id; H['playerDropped']() end
local function last(ev, id) for i = #sent, 1, -1 do local e = sent[i] if e.ev == ev and (not id or e.id == id) then return e end end end
local function count(ev, id) local n = 0 for _, e in ipairs(sent) do if e.ev == ev and (not id or e.id == id) then n = n + 1 end end return n end
local function grants() return json.decode(files['data/grants.json'] or '{}') or {} end
local function k(c) return string.rep(c, 32) end

CreateThread(function()
    Wait(500)
    -- 1. hello
    local A = join('Alice', k('a')); local B = join('Bob', k('b'))
    check('1 a game that says hello gets its co-op stories', last('story:mine', A) ~= nil)
    local X = join('Xavier'); as(X, 'story:hello', 'not-hex!'); as(X, 'story:hello', string.rep('f', 31))
    check('1 a malformed key is ignored', last('story:mine', X) == nil)

    -- 2. a co-op story invite, accepted
    as(A, 'story:invite', { to = B, mode = 'pair' })
    local inv = last('story:invited', B)
    check('2 the invited player is asked', inv and inv.data.name == 'Alice' and inv.data.mode == 'pair')
    check('2 the inviter sees it was sent', last('story:state', A) and last('story:state', A).data.state == 'asked')
    as(B, 'story:answer', { id = inv.data.id, yes = true })
    local gA, gB = last('story:go', A), last('story:go', B)
    check('2 both games are told to start', gA ~= nil and gB ~= nil)
    check('2 the inviter hosts, the invited joins', gA and gB and gA.data.role == 'host' and gB.data.role == 'guest')
    check('2 the same six-digit room for both', gA and gB and gA.data.room == gB.data.room and tostring(gA.data.room):match('^%d%d%d%d%d%d$') ~= nil)
    check('2 each gets a different key', gA and gB and gA.data.token ~= gB.data.token and #gA.data.token == 32)
    check('2 each is told who the other is', gA and gB and gA.data.friend == 'Bob' and gB.data.friend == 'Alice')
    local g = grants()
    local hg, gg = gA and g[gA.data.token], gB and g[gB.data.token]
    check('2 snakepot may let the host send the save back', hg and hg.put == true and hg.role == 'host')
    check('2 but not the guest', gg and gg.put == false)
    check('2 both keys name the same pair save', hg and gg and hg.save == gg.save and hg.save == 'pair-' .. k('a') .. '-' .. k('b'))
    check('2 the keys last about a day', hg and hg['until'] > os.time() + 23 * 3600)
    local ps = json.decode(files['data/pairs.json'] or '{}')
    check('2 the pair is remembered with both names', ps and ps[k('a') .. '-' .. k('b')] and ps[k('a') .. '-' .. k('b')].names[k('b')] == 'Bob')

    -- 3. the same pair, the other way round: the same save
    Wait(1100)
    as(B, 'story:invite', { to = A, mode = 'pair' })
    as(A, 'story:answer', { id = last('story:invited', A).data.id, yes = true })
    local g3 = grants()[last('story:go', B).data.token]
    check('3 whoever invites, a pair has one co-op save', g3 and g3.save == 'pair-' .. k('a') .. '-' .. k('b') and g3.put == true)
    as(B, 'story:who')
    local who = last('story:who', B).data
    check('3 the player list marks a co-op partner', who[1] and who[1].name == 'Alice' and who[1].together == true)
    as(B, 'story:who')
    local mine = last('story:mine', B).data
    check('3 and lists the story with their name', mine[1] and mine[1].friend == 'Alice')

    -- 4. join my story: the host's own save, one-off, not a pair save
    Wait(1100)
    local C = join('Cara', k('c'))
    local before = files['data/pairs.json']
    as(C, 'story:invite', { to = A, mode = 'mine' })
    as(A, 'story:answer', { id = last('story:invited', A).data.id, yes = true })
    local g4 = grants()[last('story:go', C).data.token]
    check('4 join-my-story uses the host\'s own save, sent for this time only', g4 and g4.save:sub(1, 38) == 'solo-' .. k('c') .. '-' and g4.put == true)
    check('4 and is not kept as a co-op story', files['data/pairs.json'] == before)

    -- 5. no, wrong id, too late
    Wait(1100)
    local D = join('Dan', k('d'))
    local goes = count('story:go')
    as(D, 'story:invite', { to = C, mode = 'pair' })
    as(C, 'story:answer', { id = 'nope', yes = true })
    check('5 an answer to another invite does nothing', count('story:go') == goes)
    as(C, 'story:answer', { id = last('story:invited', C).data.id, yes = false })
    check('5 no means no story', count('story:go') == goes and last('story:state', D).data.state == 'declined')
    Wait(1100)
    as(D, 'story:invite', { to = C, mode = 'pair' })
    local late = last('story:invited', C).data.id
    Wait(5100)
    as(C, 'story:answer', { id = late, yes = true })
    check('5 an invite past its time starts nothing', count('story:go') == goes and last('story:state', C).data.state == 'failed')

    -- 6. refusals
    Wait(1100)
    as(D, 'story:invite', { to = D, mode = 'pair' })
    check('6 nobody invites themselves', last('story:state', D).data.state == 'failed')
    as(D, 'story:invite', { to = 999, mode = 'pair' })
    check('6 nor someone who is not here', last('story:state', D).data.state == 'failed')
    Wait(1100)
    as(D, 'story:invite', { to = B, mode = 'pair' })
    as(D, 'story:invite', { to = C, mode = 'pair' })
    check('6 one invite at a time per player (a short wait between)', last('story:state', D).data.state == 'failed')
    Wait(1100)
    as(C, 'story:invite', { to = B, mode = 'pair' })
    check('6 a player already answering an invite is not asked twice', last('story:state', C).data.state == 'failed')

    -- 7. the inviter leaves before the answer
    local id7 = last('story:invited', B).data.id
    leave(D)
    check('7 the invited player is told it is off', last('story:state', B).data.state == 'cancelled')
    goes = count('story:go')
    as(B, 'story:answer', { id = id7, yes = true })
    check('7 and answering it starts nothing', count('story:go') == goes)

    -- 8. old keys are cleared out
    local gr = grants(); gr[k('9')] = { save = 'pair-x', put = true, ['until'] = os.time() - 10 }
    files['data/grants.json'] = json.encode(gr)
    Wait(1100)
    as(C, 'story:invite', { to = B, mode = 'pair' })
    as(B, 'story:answer', { id = last('story:invited', B).data.id, yes = true })
    check('8 keys past their time are removed', grants()[k('9')] == nil)

    -- 9. Online Battles: nobody in a fight is invited, invites, or starts a story
    Wait(1100)
    local F = join('morri_1a2b3c', k('f')); local N = join('Nia', k('e'))
    as(N, 'story:who')
    local seen = false
    for _, p in ipairs(last('story:who', N).data) do if p.id == F then seen = true end end
    check('9 a fighter is not on the invite list', not seen)
    goes = count('story:go')
    as(N, 'story:invite', { to = F, mode = 'pair' })
    check('9 a fighter cannot be invited', last('story:invited', F) == nil and last('story:state', N).data.state == 'failed')
    Wait(1100)
    as(F, 'story:invite', { to = N, mode = 'pair' })
    check('9 a fighter cannot invite', last('story:invited', N) == nil and last('story:state', F).data.state == 'failed')
    Wait(1100)
    as(N, 'story:invite', { to = C, mode = 'pair' })
    local before9 = last('story:invited', C).data.id
    P[C].name = 'Cara_00ff11'          -- Cara's fight started before she answered
    as(C, 'story:answer', { id = before9, yes = true })
    check('9 a yes from someone now in a fight starts nothing', count('story:go') == goes)
    P[C].name = 'Cara'

    -- 10. a fight that keeps the player's own name (challenge made in the game, or FIGHT from free roam)
    Wait(1100)
    files['data/state.json'] = json.encode({ players = { { id = N, name = 'Nia', fighting = true } } })
    as(N, 'story:who')
    local nlist = last('story:who', N).data
    as(C, 'story:who')
    local inList = false
    for _, p in ipairs(last('story:who', C).data) do if p.id == N then inList = true end end
    check('10 a fighter marked by vimp-battles is not on the list', not inList)
    as(C, 'story:invite', { to = N, mode = 'pair' })
    check('10 nor can be invited', last('story:state', C).data.state == 'failed')
    files['data/state.json'] = json.encode({ players = { { id = N, name = 'Nia', fighting = false } } })
    Wait(1100)
    as(C, 'story:invite', { to = N, mode = 'pair' })
    check('10 after the fight they can be invited again', last('story:state', C).data.state == 'asked')
    files['data/state.json'] = nil

    print(('[test] DONE %d passed, %d failed'):format(passed, failed))
end)
