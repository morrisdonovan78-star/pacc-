# Online Battles — design (2026-12-18)

Players stake SOL on 1v1 gunfights on the owner's private VI-MP game server. The site never names the game.

Approved rules (owner, 2026-12-18):
- Best of 3 (first to 2 kills). The countdown starts only when BOTH players are on the server, in the world, and
  their games passed the game-file check.
- **Winner gets the pot minus 10%**, and the 10% goes to the fee wallet in the same transaction. Refunds are 100%.
- Nobody dies in 3 minutes: that round counts for nobody. A death caused by someone outside the fight voids the round.
- A player who leaves mid-fight and is not back in 30 s loses.
- A challenge nobody accepts is refunded in full when the host leaves the page (like blackjack), or on cancel.
- A cheater loses their stake to the other player (minus the fee) and is banned for a year. If both cheat,
  nobody is paid: the whole pot goes to the fee wallet.
- $0.25 minimum stake, $50 maximum. No typing anywhere.

## Pieces

```
browser snakepot.com/games/online-battles ─► /pac/api/battles (api/battles.js) ─► settle.js ob-* (escrow)
        │ onlinebattles://fight/<ticket>          │ writes data/commands.json, reads data/state.json
        ▼                                         ▼
PC: battle-link.ps1 ──claim──► /api/battles    VI-MP resource "vimp-battles" (Lua, same box as the backend)
        └─► play-online.ps1 ──► the game joins the server ────────────────────────────────┘
```

1. **Money: `api/settle.js` actions `ob-deposit`, `ob-dep-status`, `ob-settle`, `ob-refund`.** These are a copy
   of the audited blackjack actions.
   - Deposits are verified on chain and registered once.
   - The pot comes only from registered deposits.
   - Settling or refunding needs a GAME_SECRET HMAC, signed in-process by api/battles.js.
   - Pay flags are claimed before a send and marked after it. A send that may have landed is held and never
     retried.
   - The loser's stake is marked `lost-to:<winner>` before anything is sent, so no refund can follow a win.
   - A forfeit sends the whole pot to the fee wallet.
2. **Universal deposit guard: `lib/deptx.js`.** One on-chain transaction pays for one thing only, across every
   game: snake join, kart, coinflip, wagers, blackjack and battles. Transactions older than 6 hours are refused.
   This closed a live hole where one blackjack ante could be registered for several hands or games.
3. **Matchmaking and link: `api/battles.js`.**
   - Every action that changes anything is wallet-signed: `pac-arena:ob-<action>:<address>:<id>:<ts>`, valid
     for 120 s.
   - The service covers open challenges, accept with a 3-minute hold, staking, cancel, and the live list of who
     is on the server.
   - The one-time Fight ticket gives each fighter a private fight name (`Name_<6 hex>`) plus the server password,
     so the password is not inside the public download.
   - A bridge runs every 2 s on the box. It does the housekeeping refunds (host gone 90 s, never linked in
     15 min, no result in 45 min). It feeds the game-file verdicts from the server log to the fight script, and
     turns results into payouts.
4. **Fight: the `vimp-battles` resource.** It is the only place a result comes from, and it uses only what the
   server itself sees.
   - Each battle gets its own private world (routing bucket).
   - The two spawns are out of sight of each other in a small fenced arena.
   - Both fighters get the same gun and ammo, full health and no armor, and a frozen countdown.
   - A kill counts only if the killer's own recorded hits add up to a believable kill.
   - Fighters are found by their private fight name, plus their internet address when the link saw one. The
     game install's license is pinned at first sight, so a stand-in is dropped, and a second copy of a
     fighter's name is refused.
   - It talks to the backend only through two files in its own folder. GAME_SECRET is never in the game scripts.
5. **PC: the Online Battles download (`online-battles-setup.zip`, 5 MB).** It holds the unmodified VI-MP client
   (GPL-3, with its license and a source link) and the setup.
   - Setup downloads larp-more-better from its official release and checks its SHA-256.
   - It finds the game folder by itself, or the player clicks game_scarlett_master.exe once.
   - It registers `onlinebattles://` for the Windows user and puts an Online Battles shortcut on the desktop.

## What the server catches (each one tested, and each test proven by breaking the rule on purpose)
| Cheat | How it is caught |
|---|---|
| Mod menu or any extra file in the game's mods folder | Only our VI-MP client's SHA-256 is allowed. Any other "would be refused" line in the server log for a fighter is a cheat, and no countdown starts without an "ok" line for both. |
| Extra health / god mode | More than 600 recorded damage taken in one life without dying. |
| Modified damage | One hit above the gun's maximum. |
| Modified fire rate | More hits in 1 s than the gun can fire. |
| Aimbot across the map / impossible hits | Hits from farther away than the arena. |
| Other weapons | Any weapon other than the fight gun. |
| Teleport | Moving more than 35 m in half a second. |
| Speed hack | More than 13 m/s averaged over 2 s on flat ground. |
| Vehicles | Getting into any vehicle. |
| Leaving the fight | Outside the fence for more than 5 s (after a warning). |
| Jumping the start | Firing or walking off the spot during the frozen countdown. |
| A fake kill (suicide, fall, kill command) | A death without enough recorded damage from the opponent is a self-death. It never gives a round, and two of them lose. |
| A friend helping | A death after damage from anyone outside the fight voids the round. |
| A stand-in playing for you | License pinned at first sight. A different install with the same name is dropped and refused. |
| Disconnecting to dodge a loss | Not back in 30 s = loss. A rejoin mid-round voids that round. |
| Both cheat | Forfeit: the whole pot goes to the fee wallet. |
| Stealing from escrow | Deposits verified on chain, one use per transaction across all games, wallet-signed actions, results only from the fight script, payouts only through HMAC-signed settle. |

The damage and health numbers are first guesses. Set them from the debug log of a real test fight before real
money. The arena coordinates are placeholders until that test.

## Tests
- `node scripts/test-online-battles.js`: 84 checks of the real payout code.
- `node scripts/test-battles-api.js`: 55 checks of the battle service end to end.
- `scripts/test-battles-lua.ps1`: 28 checks of the real fight script inside a real vimp-server.
- `node scripts/mutate-battles-api.js` and `scripts/mutate-battles-lua.ps1` break each rule on purpose and
  confirm a test fails.
- Run the node tests with `NODE_PATH` pointing at a checkout with node_modules.

## Not guaranteed (told to the owner)
Every player runs a modded game to get online at all, so a skilled cheater could defeat checks the server cannot
see. For example, an aim assist that only moves the mouse within normal limits looks like a good player. The
server enforces everything it can see. Real-money PvP may count as gambling in some places.
