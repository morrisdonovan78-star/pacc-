# Online Battles — deploy runbook

Nothing here has been run. Every step changes the live box or the live site and needs the owner's OK first.
Batch the steps into ONE deploy, and restart only when nobody is in a game.

## 0. Before anything
- All suites green from this worktree (see ONLINE_BATTLES.md → Tests), and the break runs catch every break.
- `git merge-base --is-ancestor pacc/main HEAD` must succeed. The backend is built from `pacc/main`
  (selfhost/assemble.mjs, BACKEND_REF), so this branch must be merged into it first.
  Payment code is in this branch: `api/settle.js`, `api/join.js`, `api/battles.js`, `lib/deptx.js`.

## 1. Game server (the box, /opt/vimp-server)
```sh
# the fight script
sudo install -d -o vimp -g vimp /opt/vimp-server/server/resources/vimp-battles
sudo cp -r vimp-battles/{fxmanifest.lua,config.lua,server.lua,client.lua,html} /opt/vimp-server/server/resources/vimp-battles/
# data folder shared with the backend: vimp writes state.json, snakepot writes commands.json
sudo install -d -m 2770 -o vimp -g snakepot /opt/vimp-server/server/resources/vimp-battles/data
# server log folder, readable by the backend (it reads the game-file verdicts)
sudo install -d -m 2750 -o vimp -g snakepot /opt/vimp-server/logs
```
Append to `/opt/vimp-server/server/server.cfg`:
```
ensure vimp-battles
set vimp_allowed_files "2a3037840a4b041ef6b3215f783e5d8ec0e5a8c09769940c79e98da0870580c3"
set vimp_server_log on
set vimp_server_log_dir "/opt/vimp-server/logs"
set vimp_server_log_total_mb 200
```
The SHA-256 is our unmodified VI-MP client (`vimp.asi`, loaded as `mods\vimp.dll`). With it allowed, any other
"would be refused" line names a file that is not ours. The log line format was checked against a local server
(`[HH:MM:SS] integrity: <name> (id N) ok: …` / `… would be refused: …`).
Keep the service caps (MemoryMax=160M, CPUQuota=50%, Nice=10). Then `sudo systemctl restart vimp-server`.

## 2. Backend settings (/var/lib/snakepot/backend.env, never in git)
```
BATTLES_SERVER_PASSWORD=<the server's join password>
BATTLES_DATA=/opt/vimp-server/server/resources/vimp-battles/data
VIMP_LOG_DIR=/opt/vimp-server/logs
```
In `snakepot.service`, give the backend write access to the shared folder:
`ReadWritePaths=/var/lib/snakepot /opt/vimp-server/server/resources/vimp-battles/data`. Also add the user to
the group with `sudo usermod -aG snakepot vimp` if needed (state.json must be readable by snakepot), then
`systemctl daemon-reload`.

## 3. Site + backend build
- Copy `online-battles-setup.zip` (built in "GTA VI Multiplayer\Online Battles package") to
  `pulp-platform/public/downloads/online-battles-setup.zip`. The page links there.
- New site files: `app/games/online-battles/page.jsx`, plus one line in `app/page.jsx` (the home-page card).
  The page calls `/pac/api/battles` and gets the escrow address from the service (it holds no copy, so the
  build's "escrow address in 9 files" check is unchanged).
- `node selfhost/assemble.mjs`, then the usual upload and `release.sh`.

## 4. First test, before any real money
1. Set `Battles.debug = true` (already) and fight a $0.25 battle with two real PCs.
2. From `[battles] debug` lines in the server log, set in config.lua:
   - the real weapon hash and its damage per hit (`maxHitDamage` above the gun's best hit)
   - the real health a player takes to die (`killMinDamage`, `godModeDamage`)
   - the arena centre, radius and the two spawns (somewhere fenced, out of sight of each other)
3. Run every suite again, redeploy the resource, fight again. Check:
   - the payout went to the winner, minus 10%, with the fee to the fee wallet
   - a host leaving the page refunds
   - a pulled cable loses after 30 s
4. Only then tell players it is live.
