'use strict';
// Proves scripts/test-battles-api.js catches broken rules in api/battles.js: each entry breaks it one way and
// expects the test to fail. SURVIVED means a rule is untested. The file is restored after every break.
const fs = require('fs'), path = require('path'), { execFileSync } = require('child_process');
const file = path.join(__dirname, '..', 'api', 'battles.js');
const orig = fs.readFileSync(file, 'utf8');
const breaks = [
  ['signatures not checked', 'if (!signedBy(b, act)) return', 'if (false) return'],
  ['fight link reusable', "    await kvDel('ob:tk:' + ticket);\n", ''],
  ['late stake kept', '      if (!side || !stillValid) return { refund: true };', '      if (!side) return { refund: true };'],
  ['winner swapped', "      const w = bt[res.winner].addr;", "      const w = bt[res.winner === 'a' ? 'b' : 'a'].addr;"],
  ['cheaters not banned', "await kvSet('ob:ban:' + bt[f.side].addr", "void (0, 'ob:ban:' + bt[f.side].addr"],
  ['bans ignored', "if (await kvGet('ob:ban:' + me)) return", 'if (false) return'],
  ['host never refunded', 'if (now - seen > HOST_GONE_MS)', 'if (false)'],
  ['file flags dropped', '        if (v && v.flag) cmd.flags.push(', '        if (false) cmd.flags.push('],
  ['no file report called cheating', "flag: m[3] !== 'ok' && !noReport", "flag: m[3] !== 'ok'"],
  ['files always ok', '        if (v && v.ok) files[s] = true;', '        files[s] = true;'],
  ['forfeit paid as a draw', "    } else if (res.outcome === 'forfeit') {", "    } else if (false) {"],
  ['own challenge acceptable', "      if (bt.a.addr === me) return { err: 'You cannot fight yourself.', code: 409 };", ''],
  ['two takers', "      if (bt.status !== 'open') return { err: 'Someone else took this battle.', code: 409 };", ''],
  ['anyone can cancel', "      if (bt.a.addr !== me) return { err: 'Only the host can cancel.', code: 403 };", ''],
  ['outsider gets a link', "      if (!side) return { err: 'Not your battle.', code: 403 };", "      if (!side) return { ticket: 'x' };"],
  ['minimum stake off', "if (!(usd >= MIN_USD) || usd > MAX_USD) return res.status(400)", 'if (false) return res.status(400)'],
  ['unlinked never refunded', "if (bt0.status === 'ready' && now - bt0.readyAt > LINK_MS)", 'if (false)'],
  // (Not listed: settleResult's own "status !== live" guard. It is the third layer — the bridge only hands it live
  //  battles, and settle.js's pay flags refuse a second payout, tested in test-online-battles.js — so breaking it
  //  alone cannot change what anyone is paid. A break that cannot change the outcome cannot fail a test.)
  ['expired challenge just dropped', "if (bt.status === 'funding') { bt.status = 'cancelled';", "if (false) { bt.status = 'cancelled';"],
  ['replaced challenge left open', "if (bt.status === 'funding' && !bt.a.funded) { bt.status = 'cancelled'; note(bt, 'replaced", "if (false) { bt.status = 'cancelled'; note(bt, 'replaced"],
  ['host in server not counted', "if (bt0.a.fightName && serverState.players.some((p) => p.name === bt0.a.fightName))", "if (false)"],
  ['taker linked before staking', ": side === 'b' && ['ready', 'live'].includes(bt.status);", ": side === 'b';"],
  ['host linked before staking', "? !!bt.a.funded && ['open',", "? ['funding', 'open',"],
  ['waiting host not parked', "        else waitIn(bt0);\n", ''],
  ['hold never expires', "if (bt0.status === 'accepting' && bt0.holdUntil < now", "if (false && bt0.status === 'accepting'"],
  ['larp line with a mod file accepted', "why.trim() === LARP_ONLY_VERDICT", "why.includes(LARP_ONLY_VERDICT)"],
  ['larp layout refused', "const larpLayout = m[3] !== 'ok' && why.trim() === LARP_ONLY_VERDICT;", 'const larpLayout = false;'],
  ['in-game key not checked', "const side = bt.game ? keySide(bt, String(b.k || '')) : null;", "const side = bt.game ? (keySide(bt, String(b.k || '')) || 'a') : null;"],
  ['one wallet both sides', 'if (bt[other(side)].addr === me) return', 'if (false) return'],
  ['in-game side taken over', 'if (bt[side].addr && bt[side].addr !== me) return', 'if (false) return'],
  ['in-game challenge never expires', 'if (now > bt0.inviteUntil) await withBattle', 'if (false) await withBattle'],
  ['in-game live on one stake', "if (bt.game && bt.status === 'invite' && bt.a.funded && bt.b.funded)", "if (bt.game && bt.status === 'invite' && (bt.a.funded || bt.b.funded))"],
  ['late in-game stake kept', "bt.b.funded || (bt.game && bt.status === 'invite'))", 'bt.b.funded || bt.game)'],
  ['in-game challenge listed publicly', "      if (bt.status === 'invite' && !(b.address", "      if (false && !(b.address"],
  ['in-game stake under minimum', 'if (!(usd >= MIN_USD) || usd > MAX_USD) { cmd.invites[gid]', 'if (false) { cmd.invites[gid]'],
  ['self-challenge in game', '|| inv.a.name === inv.b.name) continue;', ') continue;'],
  ['in-game challenge made twice', "let id = await kvGet('ob:gi:' + gid);", 'let id = null;'],
];
let survived = 0;
try {
  for (const [name, a, b] of breaks) {
    if (orig.split(a).length !== 2) { console.log('NOMATCH  ' + name); survived++; continue; }
    fs.writeFileSync(file, orig.replace(a, () => b));
    let out = '';
    try { out = execFileSync(process.execPath, [path.join(__dirname, 'test-battles-api.js')], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], timeout: 240000 }); }
    catch (e) { out = String(e.stdout || '') + String(e.stderr || ''); }
    const caught = /^\s+FAIL /m.test(out);   // a real failed check; a bare crash with no failed check does not count
    if (!caught) survived++;
    console.log((caught ? 'CAUGHT   ' : 'SURVIVED ') + name);
  }
} finally { fs.writeFileSync(file, orig); }
console.log((breaks.length - survived) + ' of ' + breaks.length + ' breaks caught');
