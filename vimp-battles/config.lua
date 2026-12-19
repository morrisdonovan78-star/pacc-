-- Online Battles settings. Shared by the server and the players' games; nothing here is secret.
Battles = {}

-- Fight spots, spread over the map: each battle is fought at one picked at random (one no other battle is using,
-- when there is one free). Each is a fenced circle; leave it and you are warned. Positions are the game's metres
-- (x, y, z) as the server log prints them ("first pose ..."). Every round both players start close together at a
-- new random pair of points inside it, facing each other; the game puts them on the ground there.
-- ⚠️ Places to confirm in the calibration fight (open ground, no water or roofs) before real money.
Battles.arenas = {
    { name = 'north lot',     center = { x = -480.6,  y = 1232.7,  z = 7.8 }, radius = 60.0 },
    { name = 'south docks',   center = { x = -2283.9, y = -5936.5, z = 2.9 }, radius = 60.0 },
    { name = 'west streets',  center = { x = -1782.7, y = -1913.0, z = 4.9 }, radius = 60.0 },
}
Battles.spawnGap = { min = 18.0, max = 32.0 }   -- metres between the two starting points (close, never the same)

-- The one gun both players get, by its item hash (GTA VI keeps weapons as items). Holding anything else
-- during a fight, other than empty hands, loses the fight.
Battles.weapon = 0x817F229B
Battles.ammo = 250
-- A saved game still carries its own guns (VI-MP gives scripts no way to take them). Holding one gets a warning;
-- still holding it after this many seconds loses the fight. HITTING anyone with one loses at once.
Battles.otherGunGraceSeconds = 3

-- What the in-game screens show (the backend pays; this is only for the numbers on screen).
Battles.feePct = 0.10

-- Fighters and everyone else are ghosts to each other: see-through, no collisions, and the server cancels any
-- damage between them both ways. Spectators who walk or drive into a fight's circle are moved back out of it.
Battles.ghostAlpha = 110             -- 0 invisible .. 255 solid
Battles.keepOutMetres = 6.0          -- spectators are kept this far outside the fence
-- Until a real fight shows a cancelled outside hit really does no damage, a round where an outsider's hit landed
-- on a fighter counts for nobody (a refund at worst, never a stolen win). Set false once confirmed.
Battles.voidOnOutsideHit = true

-- The opponent tracker (an arrow and distance on screen): on for the first revealSeconds of every round, then
-- only for shotRevealSeconds after the opponent fires.
Battles.revealSeconds = 30
Battles.shotRevealSeconds = 4

-- How many kills win is picked per battle on snakepot: first to 1 (the default) or first to 2.
Battles.betweenMinSeconds = 4      -- after a kill: at least this long before the next round
Battles.respawnWaitSeconds = 20    -- and at most this long waiting for both games to say their player is back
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
-- A game's reported full health outside this range is ignored (then that player's own is used).
Battles.minFightHealth = 50
Battles.maxFightHealth = 5000
-- A fighter caught cheating sees why, gets snakepot.com in their browser, and is put off the server this many seconds later.
Battles.caughtKickSeconds = 8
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

-- Calibration fights: every rule runs and is logged, but each battle ends in a FULL REFUND for both players and no
-- cheat flag is sent (nobody is banned on a limit that is still a guess). Set false only after the limits above are
-- set from a real fight's log.
Battles.calibrate = true

-- Challenges made in the game: the Battles app on the phone, or the key below while looking at a player. The other
-- player gets a pop-up; once they accept, snakepot.com opens in each one's browser on that challenge to stake.
Battles.invite = {
    key = 'J',                            -- opens the Battles panel (each player can change it in the key settings)
    amounts = { 0.25, 0.5, 1, 2, 5, 10 },  -- the stake buttons, in dollars
    minUsd = 0.25, maxUsd = 50,           -- the backend checks the stake again (its BATTLES_MAX_USD)
    answerSeconds = 30,                   -- how long the other player has to accept
    cooldownSeconds = 10,                 -- between one player's challenges
    lookMetres = 25, lookDegrees = 10,    -- who counts as the player you are looking at
    site = 'https://snakepot.com/',       -- a stake link must start with this, or it is not passed on
}
