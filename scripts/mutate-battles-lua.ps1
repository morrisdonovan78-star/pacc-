# Proves the fight tests catch broken rules: each line below breaks vimp-battles/server.lua one way, runs
# scripts/test-battles-lua.ps1, and expects at least one FAIL. A break that passes every test is reported as
# SURVIVED: the tests do not cover that rule and must be fixed. The file is restored after each break.
$ErrorActionPreference = 'Stop'
$file = Join-Path $PSScriptRoot '..\vimp-battles\server.lua'
$orig = [IO.File]::ReadAllText($file)
$breaks = @(
  @{ name = 'any death counts as a kill'; edits = @(, @('if L.fromOpp >= B.killMinDamage and #L.hits > 0 then', 'if true then')) },
  @{ name = 'file gate off'; edits = @(, @('local files = not B.requireFileCheck or (bt.filesOk and bt.filesOk.a and bt.filesOk.b)', 'local files = true')) },
  @{ name = 'duplicate name allowed'; edits = @(, @("((f.ip ~= '' and ipOf(source) ~= f.ip) or f.id)", "(f.ip ~= '' and ipOf(source) ~= f.ip)")) },
  @{ name = 'both-cheated pays one (both copies off)'; edits = @(
      @("    if bt.cheaters[other(side)] then`n        return finish(bt, 'forfeit'", "    if false then`n        return finish(bt, 'forfeit'"),
      @("if c.a and c.b then return finish(bt, 'forfeit'", "if false then return finish(bt, 'forfeit'")) },
  @{ name = 'damage cap off'; edits = @(, @('if dmg > B.maxHitDamage then', 'if false then')) },
  @{ name = 'fire-rate cap off'; edits = @(, @('if #S > B.maxHitsPerSecond then', 'if false then')) },
  @{ name = 'god-mode check off'; edits = @(, @('if L.dmgTaken >= B.godModeDamage then', 'if false then')) },
  @{ name = 'vehicle check off'; edits = @(, @('if inVehicle(f.id) then', 'if false then')) },
  @{ name = 'fence off'; edits = @(, @("if t - L.outside > B.outsideGraceSeconds * 1000 then return cheat(bt, side, 'left the fight area') end", '')) },
  @{ name = 'teleport check off'; edits = @(, @('if L.last and dist(p, L.last) > B.teleportMetres then', 'if false then')) },
  @{ name = 'speed check off'; edits = @(, @('if v > B.maxRunSpeed then', 'if false then')) },
  @{ name = 'countdown freeze off'; edits = @(, @('if dist(p, L.frozenAt) > B.countdownMoveMetres then', 'if false then')) },
  @{ name = 'countdown fire allowed'; edits = @(, @("if bt.phase == 'countdown' then return cheat(bt, fs, 'fired during the countdown') end", '')) },
  @{ name = 'other weapon allowed'; edits = @(, @("if weapon and weapon ~= 0 and weapon ~= B.weapon then`n        if not f.otherGunAt then", "if false then`n        if not f.otherGunAt then")) },
  @{ name = 'outside help counts'; edits = @(, @("    if bt.outsideHit then`n        bt.outsideHit = false`n        return endRound(bt, nil, 'someone outside the fight interfered')`n    end", '')) },
  @{ name = 'quitter not punished'; edits = @(, @("return finish(bt, 'win', other(side), f.name .. ' left the fight')", 'return')) },
  @{ name = 'no-show not refunded'; edits = @(, @("return finish(bt, 'refund', nil, 'both players were not on the server in time')", 'return')) },
  @{ name = 'stand-in not dropped'; edits = @(, @('if f.license and lic and lic ~= f.license then', 'if false then')) },
  @{ name = 'kill scored while judging'; edits = @(, @("    if not bt or not live(bt) then return end`n    local dead", "    if not bt or not (live(bt) or bt.phase == 'judging') then return end`n    if bt.phase == 'judging' then bt.phase = 'fighting' end`n    local dead")) },
  @{ name = 'self-death limit off'; edits = @(, @('if bt.selfDeaths[dead] >= B.selfDeathsToLose then', 'if false then')) },
  @{ name = 'no voice between fighters'; edits = @(, @("            TriggerClientEvent('battles:voice', bt.b.id, bt.a.id)", '')) },
  @{ name = 'waiting host not parked'; edits = @(, @('            if f.id and f.ready and not f.parked then', '            if false then')) },
  @{ name = 'waiting host timed out'; edits = @(, @("        if bt.b.name == '' then return end", '')) },
  @{ name = 'withdrawn host kept'; edits = @(, @("            if bt and bt.phase == 'waiting' and bt.b.name == '' and not listed[id] then", '            if false then')) },
  @{ name = 'impostor name let in'; edits = @(, @("Use your own name.')`n                    CancelEvent()", "Use your own name.')")) },
  @{ name = 'outside damage not cancelled'; edits = @(, @('if crossing then CancelEvent() end', '')) },
  @{ name = 'hello not repeated'; edits = @(, @('        if f.id and not f.ready and t - (f.helloAt or 0) > 3000 then', '        if false then')) },
  @{ name = 'other gun grace never ends'; edits = @(, @('if f.otherGunAt and t - f.otherGunAt > B.otherGunGraceSeconds * 1000 then', 'if false then')) },
  @{ name = 'calibration pays out'; edits = @(, @('    if bt.calibrate then', '    if false then')) },
  @{ name = 'same spawns every round'; edits = @(, @('    local spawns = spawnPair(bt.arena)', '    bt.fixedSpawns = bt.fixedSpawns or spawnPair(bt.arena)`n    local spawns = bt.fixedSpawns')) },
  @{ name = 'spawns far apart'; edits = @(, @('    local gap = B.spawnGap.min + math.random() * (B.spawnGap.max - B.spawnGap.min)', '    local gap = 80.0')) },
  @{ name = 'spectators not kept out'; edits = @(, @('            if p and flat(p, bt.arena.center) < bt.arena.radius + B.keepOutMetres then', '            if false then')) },
  @{ name = 'no tracker'; edits = @(, @('            local on = t - bt.fightFrom < B.revealSeconds * 1000 or', '            local on = false and')) },
  @{ name = 'late spawn move taken for a teleport'; edits = @(, @("        elseif bt.phase == 'countdown' then return end", '')) },
  @{ name = 'stake not on screen'; edits = @(, @('local function money(bt) return { stake = bt.stake or 0,', 'local function money(bt) return { stake = 0,')) },
  @{ name = 'round result not shown'; edits = @(, @("TriggerClientEvent('battles:roundover', bt[side].id,", "(function() end)(bt[side].id,")) }
)
$survived = 0
try {
  foreach ($b in $breaks) {
    $t = $orig
    foreach ($e in $b.edits) {
      $parts = $t.Split(@($e[0]), [StringSplitOptions]::None)
      if ($parts.Count -ne 2) { throw "break '$($b.name)': expected one match, found $($parts.Count - 1)" }
      $t = $parts[0] + $e[1] + $parts[1]
    }
    [IO.File]::WriteAllText($file, $t)
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'test-battles-lua.ps1') | Out-String
    $fails = ([regex]::Matches($out, '\[test\] FAIL')).Count
    if ($fails -gt 0) { "CAUGHT   $($b.name)  ($fails failing checks)" } else { $survived++; "SURVIVED $($b.name)" }
  }
} finally { [IO.File]::WriteAllText($file, $orig) }
"$($breaks.Count - $survived) of $($breaks.Count) breaks caught"
