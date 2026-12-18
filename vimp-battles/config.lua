-- Online Battles settings. Shared by the server and the players' games; nothing here is secret.
Battles = {}

-- The fight spot: a small fenced circle, and two starting points out of sight of each other.
-- Positions are in the game's metres (x, y, z) as the server log prints them ("first pose ...").
Battles.arena = {
    center = { x = -480.6, y = 1232.7, z = 7.8 },
    radius = 60.0,                                     -- leave this circle and you are warned
    spawns = {
        { x = -520.6, y = 1232.7, z = 7.8, heading = 270.0 },   -- player A
        { x = -440.6, y = 1232.7, z = 7.8, heading = 90.0 },    -- player B
    },
}

-- The one gun both players get, by its item hash (GTA VI keeps weapons as items). Holding anything else
-- during a fight, other than empty hands, loses the fight.
Battles.weapon = 0x817F229B
Battles.ammo = 250

Battles.roundsToWin = 2            -- best of 3
Battles.maxRounds = 5              -- rounds played (wins + rounds nobody won) before it is called a draw
Battles.roundSeconds = 180         -- a round nobody wins in 3 minutes counts for nobody
Battles.countdownSeconds = 3
Battles.outsideGraceSeconds = 5    -- outside the circle this long = loses the fight
Battles.reconnectSeconds = 30      -- a fighter who drops and is not back in 30 s loses the fight
Battles.showUpSeconds = 300        -- both must be on the server within 5 minutes, or both are refunded
Battles.selfDeathsToLose = 2       -- dying with no hits from the opponent twice (falls, suicide) loses the fight

-- Evidence the server needs before a death counts as a kill.
Battles.killMinDamage = 40         -- the opponent's server-recorded hits this life must add up to at least this

-- Cheating. Any ONE of these loses the whole fight; if both fighters trip one within judgeSeconds, nobody is paid.
-- ⚠️ The damage numbers are first guesses until the debug log of a real test fight shows the fight gun's real
-- damage per hit and a player's real health: set them from that log before real money (see ONLINE_BATTLES.md).
Battles.judgeSeconds = 2           -- wait this long after the first cheat, in case the other fighter is caught too
Battles.godModeDamage = 600        -- this much recorded damage taken in one life without dying = extra health / god mode
Battles.maxHitDamage = 150         -- one hit doing more than the fight gun can = modified damage
Battles.maxHitsPerSecond = 8       -- more hits than the gun can fire in one second = modified fire rate
Battles.maxHitMetres = 140.0       -- a hit from further than across the arena = impossible
Battles.teleportMetres = 35.0      -- moving further than this between two checks (0.5 s) = teleport
Battles.maxRunSpeed = 13.0         -- metres per second over flat ground, averaged over 2 s (a sprint is about 7) = speed hack
Battles.countdownMoveMetres = 4.0  -- walking off your spot while frozen for the countdown = freeze removed
Battles.requireFileCheck = true    -- no countdown until the server log shows both games passed the game-file check

-- Prints the raw data of every hit, weapon change and death to the server log (for the first tests).
Battles.debug = true
