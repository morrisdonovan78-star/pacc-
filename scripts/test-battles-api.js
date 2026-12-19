'use strict';
/*
 * ONLINE BATTLES SERVICE — api/battles.js end to end, run for real: wallet signatures, create, stake, accept,
 * the one-time Fight link, the bridge to the game server (commands.json / state.json / the server log), and
 * every result turned into money through the REAL settle.js. Only the network and lib/kv are faked.
 * Run: node scripts/test-battles-api.js
 */
const nacl = require('tweetnacl');
const crypto = require('crypto');

const store = new Map();
const H = (k) => { const h = store.get(k); return (h && typeof h === 'object') ? h : null; };
const kvPath = require.resolve('../lib/kv.js');
require.cache[kvPath] = { id: kvPath, filename: kvPath, loaded: true, exports: {
  kvPing: async () => true,
  kvGet: async (k) => (store.has(k) && typeof store.get(k) !== 'object' ? store.get(k) : null),
  kvGetDel: async (k) => { const v = store.get(k) ?? null; store.delete(k); return v; },
  kvSet: async (k, v) => { store.set(k, String(v)); return 'OK'; },
  kvSetPerm: async (k, v) => { store.set(k, String(v)); return 'OK'; },
  kvSetNX: async (k, v) => { if (store.has(k)) return null; store.set(k, String(v)); return 'OK'; },
  kvDel: async (k) => { store.delete(k); return 1; },
  kvIncrby: async (k, d) => { const n = (Number(store.get(k)) || 0) + Number(d); store.set(k, String(n)); return n; },
  kvExpire: async () => 1,
  kvZadd: async (k, sc, m) => { const z = store.get(k) instanceof Map ? store.get(k) : new Map(); z.set(String(m), Number(sc)); store.set(k, z); return 1; },
  kvZrem: async (k, m) => { const z = store.get(k); if (z instanceof Map) z.delete(String(m)); return 1; },
  kvZrevrange: async (k, s0, e0) => { const z = store.get(k); if (!(z instanceof Map)) return []; const arr = [...z].sort((x, y) => y[1] - x[1]).slice(s0, e0 + 1); return arr.flatMap(([m, sc]) => [m, String(sc)]); },
  kvHincrby: async (k, f, d) => { const h = H(k) || {}; h[f] = String((Number(h[f]) || 0) + Number(d)); store.set(k, h); return Number(h[f]); },
  kvHget: async (k, f) => { const h = H(k); return h && h[f] !== undefined ? h[f] : null; },
  kvHset: async (k, f, v) => { const h = H(k) || {}; h[f] = String(v); store.set(k, h); return 1; },
  kvHsetnx: async () => 1,
  kvHgetall: async (k) => { const h = H(k); return h ? { ...h } : null; },
  kvLpush: async () => 1, kvLtrim: async () => 'OK', kvLrange: async () => [],
  kvMget: async (keys) => keys.map((k) => (store.has(k) && typeof store.get(k) !== 'object' ? store.get(k) : null)),
  kvScan: async () => [],
}};

const kp = nacl.sign.keyPair();
process.env.ESCROW_SECRET = JSON.stringify(Array.from(kp.secretKey));
process.env.SOLANA_RPC_URL = 'https://rpc.test.invalid';
process.env.GAME_SECRET = 'test-game-secret';
process.env.ADMIN_SECRET = 'test-admin-secret';

const B58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
function b58(u8) { let n = BigInt('0x' + Buffer.from(u8).toString('hex')); let s = ''; while (n > 0n) { s = B58[Number(n % 58n)] + s; n /= 58n; } for (const b of u8) { if (b) break; s = '1' + s; } return s; }
const ESCROW = b58(kp.publicKey);
const FEE_WALLET = '2ZLqQww5koLr2J7PU54UwA7yNX4DRmMHMLAQjm411E7a';
const kA = nacl.sign.keyPair(), kB = nacl.sign.keyPair(), kC = nacl.sign.keyPair();

// deposit transactions the fake chain knows: sig -> { from, lamports, failed }
const chain = new Map();
const net = { balance: 5_000_000_000, sends: [] };
// A SystemProgram transfer's data is [2,0,0,0] + u64 lamports; read every transfer out of the signed bytes,
// and the recipient from the account list (the instruction's second account index).
function transfersIn(b64) {
  const buf = Buffer.from(b64, 'base64');
  let o = 1 + 64;                                              // 1 signature
  o += 3;                                                      // header
  const nKeys = buf[o++]; const keys = [];
  for (let i = 0; i < nKeys; i++) { keys.push(b58(buf.subarray(o, o + 32))); o += 32; }
  o += 32;                                                     // blockhash
  const nIx = buf[o++]; const out = [];
  for (let i = 0; i < nIx; i++) {
    o++;                                                       // program id index
    const nAcc = buf[o++]; const acc = [...buf.subarray(o, o + nAcc)]; o += nAcc;
    const dl = buf[o++]; const data = buf.subarray(o, o + dl); o += dl;
    if (dl >= 12 && data.readUInt32LE(0) === 2) out.push({ to: keys[acc[1]], lamports: Number(data.readBigUInt64LE(4)) });
  }
  return out;
}
global.fetch = async (url, opts) => {
  const u = String(url);
  const json = (o) => ({ ok: true, status: 200, json: async () => o });
  if (!u.includes('rpc.test.invalid')) return json({ data: { amount: '150.00' } });
  let body = null; try { body = JSON.parse(opts && opts.body); } catch (_) {}
  const answer = (r) => {
    const m = r.method;
    if (m === 'getBalance') return { value: net.balance };
    if (m === 'getLatestBlockhash') return { value: { blockhash: '9'.repeat(43) } };
    if (m === 'sendTransaction') { const t = transfersIn(r.params[0]); net.sends.push(t); for (const x of t) net.balance -= x.lamports; return 'SiG' + net.sends.length + 'x'.repeat(40); }
    if (m === 'getSignatureStatuses') return { value: [{ err: null, confirmationStatus: 'confirmed' }] };
    if (m === 'getTransaction') {
      const d = chain.get(r.params[0]); if (!d) return null;
      return { blockTime: Math.floor(Date.now() / 1000) - (d.ageSec || 5), meta: { err: d.failed ? { x: 1 } : null, preBalances: [10e9, 1e9], postBalances: [10e9 - d.lamports, 1e9 + d.lamports] },
               transaction: { message: { accountKeys: [d.from, ESCROW] } } };
    }
    return null;
  };
  if (Array.isArray(body)) return json(body.map((r) => ({ jsonrpc: '2.0', id: r.id, result: answer(r) })));
  return json({ jsonrpc: '2.0', id: body && body.id, result: answer(body || {}) });
};


const { kvGet, kvSet } = require('../lib/kv.js');
function mockRes() { const r = { code: 200, body: null }; r.setHeader = () => {}; r.status = (c) => { r.code = c; return r; }; r.json = (b) => { r.body = b; return r; }; r.end = () => r; return r; }
let pass = 0, fail = 0;
const eq = (got, want, msg) => { if (JSON.stringify(got) === JSON.stringify(want)) pass++; else { fail++; console.error('  FAIL ' + msg + '\n     got  ' + JSON.stringify(got) + '\n     want ' + JSON.stringify(want)); } };
const fresh = () => { store.clear(); chain.clear(); net.sends = []; net.balance = 5_000_000_000; };

// ── the battle service, run for real against the fakes above ────────────────────────────────────────
const os = require('os'), fs = require('fs'), path = require('path');
const DATA = fs.mkdtempSync(path.join(os.tmpdir(), 'ob-data-'));
const LOGS = fs.mkdtempSync(path.join(os.tmpdir(), 'ob-logs-'));
process.env.BATTLES_SERVER_PASSWORD = 'test-pass'; process.env.BATTLES_DATA = DATA; process.env.VIMP_LOG_DIR = LOGS; process.env.BATTLES_BRIDGE = '0';
const battles = require('../api/battles.js');
const { bridgeTick } = battles._internals;
const KP = { A: kA, B: kB, C: kC };
async function api(body, ip) {
  const res = mockRes();
  await battles({ method: 'POST', query: {}, headers: { 'cf-connecting-ip': ip || '203.0.113.9' }, body }, res);
  return res;
}
function signed(who, action, id, extra, tsShift) {
  const kp = KP[who]; const address = b58(kp.publicKey); const ts = Math.floor(Date.now() / 1000) + (tsShift || 0);
  const msg = 'pac-arena:ob-' + action + ':' + address + ':' + String(id || 0) + ':' + ts;
  const sig = Buffer.from(nacl.sign.detached(Buffer.from(msg), kp.secretKey)).toString('base64');
  return { action, address, ts, sig, id, ...(extra || {}) };
}
const addrOf = (w) => b58(KP[w].publicKey);
let depN = 0;
function payTx(who, lamports) { const s = 'tx' + (++depN); chain.set(s, { from: addrOf(who), lamports }); return s; }
const readCmd = () => JSON.parse(fs.readFileSync(path.join(DATA, 'commands.json'), 'utf8'));
const writeState = (st) => fs.writeFileSync(path.join(DATA, 'state.json'), JSON.stringify(st));
const log = (line) => fs.appendFileSync(path.join(LOGS, 'server.log'), '[12:00:00] ' + line + '\n');
const sentTo = (addr) => net.sends.flat().filter((t) => t.to === addr).reduce((n, t) => n + t.lamports, 0);

// One full battle up to "live": A hosts, B joins, both stake and link. Returns { id, stake, nameA, nameB }.
async function liveBattle(usd, nameA, nameB, kills) {
  const c = await api(signed('A', 'create', 0, { usd, name: nameA, kills }));
  const id = c.body.battle.id, stake = c.body.deposit.lamports;
  await api(signed('A', 'fund', id, { depositSig: payTx('A', stake) }));
  await api({ action: 'poll', id, address: addrOf('A') });
  await api(signed('B', 'accept', id, { name: nameB }));
  await api(signed('B', 'fund', id, { depositSig: payTx('B', stake) }));
  const ta = (await api(signed('A', 'ticket', id))).body.ticket, tb = (await api(signed('B', 'ticket', id))).body.ticket;
  const na = (await api({ action: 'claim', ticket: ta, name: nameA }, '198.51.100.1')).body.name;
  const nb = (await api({ action: 'claim', ticket: tb, name: nameB }, '198.51.100.2')).body.name;
  return { id, stake, nameA: na, nameB: nb };
}

(async () => {
  fresh();
  // ── signatures ──
  eq((await api({ action: 'create', address: addrOf('A'), usd: 1 })).code, 401, 'create without a wallet signature refused');
  const forged = signed('C', 'create', 0, { usd: 1 }); forged.address = addrOf('A');
  eq((await api(forged)).code, 401, 'C cannot sign as A');
  eq((await api(signed('A', 'create', 0, { usd: 1 }, -600))).code, 401, 'a 10-minute-old signature refused');
  eq((await api(signed('A', 'create', 0, { usd: 0.10 }))).code, 400, 'under $0.25 refused');

  // ── create → stake → open ──
  const c = await api(signed('A', 'create', 0, { usd: 0.5, name: 'Alice' }));
  eq(c.code, 200, 'a $0.50 challenge is created');
  const id = c.body.battle.id, stake = c.body.deposit.lamports;
  eq(stake, Math.floor((0.5 / 150) * 1e9), 'stake = $0.50 in SOL at the server\'s price');
  eq(c.body.deposit.to, b58(kp.publicKey), 'the page is told to pay the real escrow wallet');
  eq((await api(signed('A', 'fund', id, { depositSig: payTx('A', stake - 1) }))).code, 400, 'a short stake is refused');
  const sA = payTx('A', stake);
  eq((await api(signed('A', 'fund', id, { depositSig: sA }))).body.ok, true, 'the host\'s stake registers');
  eq((await api(signed('A', 'create', 0, { usd: 1 }))).code, 409, 'one paid battle per host at a time');
  eq((await api({ action: 'list' })).body.battles.find((b) => b.id === id).status, 'open', 'it shows as an open challenge');
  await api({ action: 'poll', id, address: addrOf('A') });

  // ── accept: only one taker, never the host ──
  eq((await api(signed('A', 'accept', id, { name: 'Alice' }))).code, 409, 'the host cannot accept their own');
  eq((await api(signed('B', 'accept', id, { name: 'Bob' }))).body.ok, true, 'B accepts');
  eq((await api(signed('C', 'accept', id, { name: 'Cat' }))).code, 409, 'C cannot take it while B holds it');
  eq((await api(signed('C', 'fund', id, { depositSig: payTx('C', stake) }))).body.refunded, true, 'C staking anyway gets the stake straight back');
  eq(sentTo(addrOf('C')), stake, 'C refunded in full');
  eq((await api(signed('B', 'fund', id, { depositSig: sA }))).code, 400, 'B cannot use A\'s deposit');
  eq((await api(signed('B', 'fund', id, { depositSig: payTx('B', stake) }))).body.battle.status, 'ready', 'both staked = ready');
  eq((await api(signed('A', 'cancel', id))).code, 409, 'no cancelling once both staked');

  // ── the Fight link ──
  eq((await api(signed('C', 'ticket', id))).code, 403, 'an outsider gets no fight link');
  const tA = (await api(signed('A', 'ticket', id))).body.ticket;
  const cl = await api({ action: 'claim', ticket: tA, name: 'Alice' }, '198.51.100.1');
  eq(/^Alice_[0-9a-f]{6}$/.test(cl.body.name), true, 'the app gets a secret fight name');
  eq(cl.body.password, 'test-pass', 'the PC app gets the server password with a valid link');
  eq((await api({ action: 'claim', ticket: tA, name: 'Mallory' })).code, 404, 'a fight link works once');
  const tA2 = (await api(signed('A', 'ticket', id))).body.ticket;
  eq((await api({ action: 'claim', ticket: tA2, name: 'Alice' })).body.name, cl.body.name, 'pressing Fight again gives the same name');
  const tB = (await api(signed('B', 'ticket', id))).body.ticket;
  const nB = (await api({ action: 'claim', ticket: tB, name: 'Bob' }, '198.51.100.2')).body.name;
  eq((await api({ action: 'list' })).body.battles.find((b) => b.id === id).status, 'live', 'both linked = live');

  // ── the bridge hands it to the game server, with the game-file verdicts ──
  await bridgeTick();
  let cmd = readCmd();
  const sent = cmd.battles.find((b) => b.id === id);
  eq([sent && sent.a.name, sent && sent.b.name], [cl.body.name, nB], 'the game server is told the two secret names');
  eq([sent && sent.stake > 0, sent && sent.usd > 0], [true, true], 'and the stake, for the players\' screens');
  eq(cmd.filesOk[id], {}, 'no file verdicts yet = not cleared to start');
  log('integrity: ' + cl.body.name + ' (id 7) ok: 3 files');
  log('integrity: ' + nB + ' (id 8) ok: 3 files');
  await bridgeTick(); cmd = readCmd();
  eq(cmd.filesOk[id], { a: true, b: true }, 'both clean = cleared to start');
  log('integrity: ' + cl.body.name + ' (id 7) would be refused: the game sent no report of its files (nobody is put out for their game files for now)');
  await bridgeTick(); cmd = readCmd();
  eq(cmd.filesOk[id].a === true, false, 'a game with no file report is not cleared to start');
  eq(cmd.flags.some((f) => f.battle === id && f.side === 'a'), false, 'but it is not called a cheater (it is not a mod)');
  // The line every larp player gets (copied from the live server log, 2026-12-18): VI:MP's client is the layer's
  // vimp.dll, and the server finds it by the name vimp.asi only. Alone it is the larp layout, not a mod.
  log('integrity: ' + cl.body.name + ' (id 7) would be refused: the report does not name a loaded mods\\vimp.asi (nobody is put out for their game files for now)');
  log('integrity: ' + nB + ' (id 8) ok: 3 files');
  await bridgeTick(); cmd = readCmd();
  eq(cmd.filesOk[id], { a: true, b: true }, 'the larp layout alone is cleared to start');
  eq(cmd.flags.some((f) => f.battle === id), false, 'and nobody is called a cheater for it');
  log('integrity: ' + cl.body.name + ' (id 7) would be refused: mods\\menu.asi (abc) is not part of VI:MP; the report does not name a loaded mods\\vimp.asi (nobody is put out for their game files for now)');
  await bridgeTick(); cmd = readCmd();
  eq(cmd.flags.some((f) => f.battle === id && f.side === 'a' && /menu\.asi/.test(f.what)), true, 'the larp line with a mod file on it is still cheating');
  eq(cmd.filesOk[id].a === true, false, 'and is not cleared to start');
  log('integrity: ' + cl.body.name + ' (id 7) ok: 3 files');
  log('integrity: ' + nB + ' (id 8) would be refused: mods\\menu.asi (abc) is not part of VI:MP (nobody is put out for their game files for now)');
  await bridgeTick(); cmd = readCmd();
  eq(cmd.flags.some((f) => f.battle === id && f.side === 'b' && /menu\.asi/.test(f.what)), true, 'a mod file in B\'s game is reported as cheating');

  // ── the game server's result → the money ──
  const before = net.sends.length;
  writeState({ seq: 1, players: [{ name: cl.body.name }, { name: nB }], battles: [],
               results: [{ id, outcome: 'win', winner: 'a', reason: 'Bob broke the rules', flags: [{ side: 'b', what: 'game files outside the installer' }] }] });
  await bridgeTick();
  const pot = 2 * stake, fee = Math.floor(pot * 0.10);
  eq(net.sends.length - before, 1, 'one payout transaction');
  eq(net.sends[net.sends.length - 1], [{ to: addrOf('A'), lamports: pot - fee }, { to: FEE_WALLET, lamports: fee - 5000 }], 'A gets the pot minus 10%, the fee goes to the fee wallet');
  eq((await api({ action: 'list' })).body.battles.find((b) => b.id === id).status, 'done', 'battle done');
  cmd = readCmd();
  eq(cmd.ack.includes(id), true, 'the result is acknowledged to the game server');
  eq(cmd.battles.some((b) => b.id === id), false, 'and the battle is no longer sent');
  await bridgeTick(); await bridgeTick();
  eq(net.sends.length - before, 1, 'the same result seen again pays nothing more');
  eq((await api(signed('B', 'create', 0, { usd: 1 }))).code, 403, 'the cheater is banned from Online Battles');
  eq((await api({ action: 'online' })).code, 400, '(unknown action refused)');

})().then(async () => {
  // A new pair of wallets for the rest (B is banned now).
  KP.B = nacl.sign.keyPair();
  // ── both cheated: the whole pot to the fee wallet ──
  const b = await liveBattle(1, 'Alice', 'Dan');
  writeState({ players: [], battles: [], results: [] }); await bridgeTick();
  eq((readCmd().battles.find((x) => x.id === b.id) || {}).toWin, 1, 'first to 1 kill when the host picks nothing');
  const fwBefore = sentTo(FEE_WALLET);
  writeState({ players: [], battles: [], results: [{ id: b.id, outcome: 'forfeit', reason: 'both', flags: [] }] });
  await bridgeTick();
  eq(sentTo(FEE_WALLET) - fwBefore, 2 * b.stake, 'forfeit: the whole pot to the fee wallet');
  eq(sentTo(addrOf('A')) > 0 && net.sends[net.sends.length - 1].length === 1, true, 'and nothing to either player in that transaction');

  // ── a draw / no-show from the server: both refunded in full ──
  const d = await liveBattle(1, 'Alice', 'Dan', 2);
  writeState({ players: [], battles: [], results: [] }); await bridgeTick();
  eq((readCmd().battles.find((x) => x.id === d.id) || {}).toWin, 2, 'first to 2 kills when the host picks it');
  eq((await api({ action: 'list' })).body.battles.find((x) => x.id === d.id).toWin, 2, 'and the site shows it');
  const aBefore = sentTo(addrOf('A')), bBefore = sentTo(addrOf('B'));
  writeState({ players: [], battles: [], results: [{ id: d.id, outcome: 'refund', reason: 'both players were not on the server in time', flags: [] }] });
  await bridgeTick();
  eq([sentTo(addrOf('A')) - aBefore, sentTo(addrOf('B')) - bBefore], [d.stake, d.stake], 'no-show: each gets their full stake back');

  // ── the host leaves before anyone joins → refunded (like blackjack) ──
  const h = await api(signed('A', 'create', 0, { usd: 2, name: 'Alice' }));
  const hid = h.body.battle.id, hs = h.body.deposit.lamports;
  await api(signed('A', 'fund', hid, { depositSig: payTx('A', hs) }));
  const a0 = sentTo(addrOf('A'));
  await bridgeTick();
  eq(sentTo(addrOf('A')) - a0, 0, 'a host still on the page is not refunded');
  await kvSet('ob:seen:' + hid + ':' + addrOf('A'), String(Date.now() - 120000));
  await bridgeTick();
  eq(sentTo(addrOf('A')) - a0, hs, 'a host gone for 2 minutes with nobody joined is refunded in full');
  eq((await api({ action: 'list' })).body.battles.find((x) => x.id === hid).status, 'cancelled', 'and the challenge is gone');

  // ── the host cancels ──
  const k = await api(signed('A', 'create', 0, { usd: 1, name: 'Alice' }));
  await api(signed('A', 'fund', k.body.battle.id, { depositSig: payTx('A', k.body.deposit.lamports) }));
  const a1 = sentTo(addrOf('A'));
  eq((await api(signed('B', 'cancel', k.body.battle.id))).code, 403, 'only the host can cancel');
  eq((await api(signed('A', 'cancel', k.body.battle.id))).body.battle.status, 'cancelled', 'the host cancels');
  eq(sentTo(addrOf('A')) - a1, k.body.deposit.lamports, 'and gets the stake back in full');

  // ── an accepter who never stakes loses the slot; staking late is refunded ──
  const m = await api(signed('A', 'create', 0, { usd: 1, name: 'Alice' }));
  const mid = m.body.battle.id, ms = m.body.deposit.lamports;
  await api(signed('A', 'fund', mid, { depositSig: payTx('A', ms) }));
  await api({ action: 'poll', id: mid, address: addrOf('A') });
  await api(signed('B', 'accept', mid, { name: 'Dan' }));
  const raw = JSON.parse(await kvGet('ob:b:' + mid)); raw.holdUntil = Date.now() - 1; await kvSet('ob:b:' + mid, JSON.stringify(raw));
  await bridgeTick();
  eq((await api({ action: 'list' })).body.battles.find((x) => x.id === mid).status, 'open', 'an unpaid hold runs out and the challenge reopens');
  const b0 = sentTo(addrOf('B'));
  eq((await api(signed('B', 'fund', mid, { depositSig: payTx('B', ms) }))).body.refunded, true, 'staking after the hold ran out is refunded');
  eq(sentTo(addrOf('B')) - b0, ms, 'in full');

  eq((await api(signed('A', 'cancel', mid))).body.ok, true, 'the host cancels the reopened challenge');
  // ── the host cancels while someone holds the slot; that person's stake, arriving after, goes back ──
  {
    const q = await api(signed('A', 'create', 0, { usd: 1, name: 'Alice' }));
    const qid = q.body.battle.id, qs = q.body.deposit.lamports;
    await api(signed('A', 'fund', qid, { depositSig: payTx('A', qs) }));
    await api({ action: 'poll', id: qid, address: addrOf('A') });
    await api(signed('B', 'accept', qid, { name: 'Dan' }));
    eq((await api(signed('A', 'cancel', qid))).body.battle.status, 'cancelled', 'the host can cancel while the taker has not staked');
    const bq = sentTo(addrOf('B'));
    eq((await api(signed('B', 'fund', qid, { depositSig: payTx('B', qs) }))).body.refunded, true, 'the taker staking after the cancel is refunded');
    eq(sentTo(addrOf('B')) - bq, qs, 'in full');
  }
  // ── both staked but the games never link → both refunded ──
  const n = await api(signed('A', 'create', 0, { usd: 1, name: 'Alice' }));
  const nid = n.body.battle.id, ns = n.body.deposit.lamports;
  await api(signed('A', 'fund', nid, { depositSig: payTx('A', ns) }));
  await api({ action: 'poll', id: nid, address: addrOf('A') });
  await api(signed('B', 'accept', nid, { name: 'Dan' }));
  await api(signed('B', 'fund', nid, { depositSig: payTx('B', ns) }));
  const rr = JSON.parse(await kvGet('ob:b:' + nid)); rr.readyAt = Date.now() - 16 * 60000; await kvSet('ob:b:' + nid, JSON.stringify(rr));
  const a2 = sentTo(addrOf('A')), b2 = sentTo(addrOf('B'));
  await bridgeTick();
  eq([sentTo(addrOf('A')) - a2, sentTo(addrOf('B')) - b2], [ns, ns], 'never linked in 15 minutes: both refunded');

  // ── a challenge never staked expires; a stake that lands after that comes straight back ──
  {
    const e = await api(signed('A', 'create', 0, { usd: 1, name: 'Alice' }));
    const eid = e.body.battle.id, es = e.body.deposit.lamports;
    const raw = JSON.parse(await kvGet('ob:b:' + eid)); raw.created = Date.now() - 11 * 60000; await kvSet('ob:b:' + eid, JSON.stringify(raw));
    await bridgeTick();
    const a3 = sentTo(addrOf('A'));
    eq((await api(signed('A', 'fund', eid, { depositSig: payTx('A', es) }))).body.refunded, true, 'a stake after the challenge expired is refunded');
    eq(sentTo(addrOf('A')) - a3, es, 'in full');
    eq((await api(signed('A', 'create', 0, { usd: 1, name: 'Alice' }))).code, 200, 'and the host can start a new one');
  }
  // ── closing the wallet prompt does not lock the host out; a late payment for the old one comes back ──
  {
    const k1 = await api(signed('C', 'create', 0, { usd: 1, name: 'Cat' }));
    const k2 = await api(signed('C', 'create', 0, { usd: 2, name: 'Cat' }));
    eq((await api(signed('C', 'ticket', k2.body.battle.id))).code, 409, 'a host whose stake has not arrived gets no Fight link');
    eq(k2.code, 200, 'an unpaid challenge does not block a new one');
    const c0 = sentTo(addrOf('C'));
    eq((await api(signed('C', 'fund', k1.body.battle.id, { depositSig: payTx('C', k1.body.deposit.lamports) }))).body.refunded, true, 'a late payment for the replaced one is refunded');
    eq(sentTo(addrOf('C')) - c0, k1.body.deposit.lamports, 'in full');
    await api(signed('C', 'fund', k2.body.battle.id, { depositSig: payTx('C', k2.body.deposit.lamports) }));
    eq((await api(signed('C', 'create', 0, { usd: 1, name: 'Cat' }))).code, 409, 'a PAID challenge still blocks a second one');
    // The host goes into the game right away and waits there.
    const kid = k2.body.battle.id;
    const tk = await api(signed('C', 'ticket', kid));
    eq(tk.body.ok, true, 'a staked host gets a Fight link while waiting for an opponent');
    const cn = (await api({ action: 'claim', ticket: tk.body.ticket, name: 'Cat' })).body.name;
    eq(/^Cat_[0-9a-f]{6}$/.test(cn || ''), true, 'and redeems it while the challenge is open');
    eq((await api({ action: 'list' })).body.battles.find((x) => x.id === kid).status, 'open', 'which stays open');
    // Page closed, but in the server: not gone.
    await kvSet('ob:seen:' + kid + ':' + addrOf('C'), String(Date.now() - 300000));
    writeState({ players: [{ name: cn }], battles: [], results: [] });
    await bridgeTick();
    eq((await api({ action: 'list' })).body.battles.find((x) => x.id === kid).status, 'open', 'a host waiting in the game server is not treated as gone');
    let wb = readCmd().battles.find((x) => x.id === kid);
    eq(wb && [wb.a.name, wb.b.name], [cn, ''], 'the game server is told to park the waiting host (no opponent yet)');
    eq(wb && wb.stake > 0, true, 'with the stake, for the waiting screen');
    eq(readCmd().flags.some((f) => f.battle === kid), false, 'no cheat flags for a battle that has no opponent yet');
    // Accepting: the taker gets no link before staking.
    await api(signed('A', 'accept', kid, { name: 'Alice' }));
    eq((await api(signed('A', 'ticket', kid))).code, 409, 'the taker gets no Fight link before staking');
    await api(signed('A', 'fund', kid, { depositSig: payTx('A', k2.body.deposit.lamports) }));
    const ta2 = (await api(signed('A', 'ticket', kid))).body.ticket;
    await api({ action: 'claim', ticket: ta2, name: 'Alice' });
    eq((await api({ action: 'list' })).body.battles.find((x) => x.id === kid).status, 'live', 'the host already in + the taker linking = live at once');
    writeState({ players: [{ name: cn }], battles: [], results: [] });
    await bridgeTick();
    wb = readCmd().battles.find((x) => x.id === kid);
    eq(!!(wb && wb.a.name === cn && /^Alice_/.test(wb.b.name)), true, 'then it is sent with the opponent filled in');
    writeState({ players: [], battles: [], results: [{ id: kid, outcome: 'refund', reason: 'test', flags: [] }] });
    await bridgeTick();
  }
  // ── a challenge made IN the game: the game server reports it, each player stakes through their own link ──
  {
    const gi = (id, usd, an, bn) => ({ id, usd, a: { name: an, ip: '198.51.100.7' }, b: { name: bn, ip: '198.51.100.8' } });
    writeState({ players: [{ name: 'Rico' }, { name: 'Vee' }], battles: [], results: [], invites: [gi('g1abcdef', 0.5, 'Rico', 'Vee')] });
    await bridgeTick();
    let ci = readCmd().invites.g1abcdef;
    eq(!!(ci && ci.status === 'staking' && ci.a.link && ci.b.link && ci.a.link !== ci.b.link), true, 'each player gets their own stake link');
    const bid = ci.battle, ka = /k=([0-9a-f]{32})/.exec(ci.a.link)[1], kb = /k=([0-9a-f]{32})/.exec(ci.b.link)[1];
    eq(ci.a.link.startsWith('https://snakepot.com/games/online-battles?invite=' + bid + '&k='), true, 'the link opens that challenge on snakepot');
    await bridgeTick();
    eq((readCmd().invites.g1abcdef || {}).battle, bid, 'the same challenge reported again is one battle, not two, and its links are still sent');
    eq((await api({ action: 'list' })).body.battles.some((x) => x.id === bid), false, 'it is not listed for everyone while it is being staked');
    eq((await api({ action: 'invite-view', id: bid, k: '0'.repeat(32) })).code, 404, 'a wrong key shows nothing');
    const v = await api({ action: 'invite-view', id: bid, k: ka });
    eq([v.body.side, v.body.me, v.body.them, v.body.usd], ['a', 'Rico', 'Vee', 0.5], 'the link shows who, against whom, for how much');
    eq((await api({ action: 'invite', id: bid, k: ka, address: addrOf('A'), name: 'Alice' })).code, 401, 'staking needs a wallet signature');
    eq((await api(signed('A', 'invite', bid, { k: 'f'.repeat(32), name: 'Alice' }))).code, 404, 'and the right key');
    const ia = await api(signed('A', 'invite', bid, { k: ka, name: 'Alice' }));
    eq(ia.body.ok && ia.body.deposit.lamports > 0, true, 'A\'s wallet is asked for the stake');
    eq((await api(signed('A', 'invite', bid, { k: kb, name: 'Alice' }))).code, 409, 'one wallet cannot stake both sides');
    eq((await api(signed('C', 'invite', bid, { k: ka, name: 'Cat' }))).code, 409, 'another wallet cannot take a side already being staked');
    const gst = ia.body.deposit.lamports;
    await api(signed('A', 'fund', bid, { depositSig: payTx('A', gst) }));
    eq((await api({ action: 'invite-view', id: bid, k: ka, address: addrOf('A') })).body.status, 'invite', 'one stake in: still waiting for the other');
    await bridgeTick();
    eq(readCmd().battles.some((x) => x.id === bid), false, 'the game server is not told to fight before both stakes are in');
    eq(readCmd().invites.g1abcdef.a.staked, true, 'but it knows A has staked');
    await api(signed('B', 'invite', bid, { k: kb, name: 'Bob' }));
    const fb = await api(signed('B', 'fund', bid, { depositSig: payTx('B', gst) }));
    eq(fb.body.battle && fb.body.battle.status, 'live', 'both stakes in: live at once (both are already in the game)');
    eq(fb.body.battle.inGame, true, 'and the page knows it was made in the game');
    await bridgeTick();
    const sb = readCmd().battles.find((x) => x.id === bid);
    eq(sb && [sb.a.name, sb.a.ip, sb.b.name, sb.b.ip], ['Rico', '198.51.100.7', 'Vee', '198.51.100.8'], 'the fight is between the two players the game server named');
    const s1 = net.sends.length;
    writeState({ players: [], battles: [], results: [{ id: bid, outcome: 'win', winner: 'b', reason: 'test', flags: [] }], invites: [gi('g1abcdef', 0.5, 'Rico', 'Vee')] });
    await bridgeTick();
    const pot = 2 * gst, fee = Math.floor(pot * 0.10);
    eq(net.sends.length - s1, 1, 'one payout');
    eq(net.sends[net.sends.length - 1], [{ to: addrOf('B'), lamports: pot - fee }, { to: FEE_WALLET, lamports: fee - 5000 }], 'the wallet that staked for the winner gets the pot minus 10%');

    // Not fully staked in time: what was staked comes back, and a stake after that too.
    writeState({ players: [], battles: [], results: [], invites: [gi('g2abcdef', 1, 'Rico', 'Vee')] });
    await bridgeTick();
    ci = readCmd().invites.g2abcdef;
    const bid2 = ci.battle, ka2 = /k=([0-9a-f]{32})/.exec(ci.a.link)[1], kb2 = /k=([0-9a-f]{32})/.exec(ci.b.link)[1];
    const st2 = (await api(signed('A', 'invite', bid2, { k: ka2, name: 'Alice' }))).body.deposit.lamports;
    const a0 = sentTo(addrOf('A'));
    await api(signed('A', 'fund', bid2, { depositSig: payTx('A', st2) }));
    await api(signed('B', 'invite', bid2, { k: kb2, name: 'Bob' }));   // B opens the stake but pays too late
    const r2 = JSON.parse(await kvGet('ob:b:' + bid2)); r2.inviteUntil = Date.now() - 1; await kvSet('ob:b:' + bid2, JSON.stringify(r2));
    await bridgeTick();
    eq(sentTo(addrOf('A')) - a0, st2, 'not both staked in time: the stake paid is refunded in full');
    eq(readCmd().invites.g2abcdef.status, 'cancelled', 'and the game server is told it is off');
    eq((await api(signed('B', 'invite', bid2, { k: kb2, name: 'Bob' }))).code, 409, 'the other side cannot stake after that');
    const bLate = sentTo(addrOf('B'));
    eq((await api(signed('B', 'fund', bid2, { depositSig: payTx('B', st2) }))).body.refunded, true, 'a stake that lands after the deadline comes straight back');
    eq(sentTo(addrOf('B')) - bLate, st2, 'in full');

    // Bad reports from the game server make nothing.
    writeState({ players: [], battles: [], results: [], invites: [gi('g3abcdef', 0.10, 'Rico', 'Vee'), gi('g4abcdef', 1, 'Rico', 'Rico')] });
    await bridgeTick();
    eq(readCmd().invites.g3abcdef.status, 'cancelled', 'an in-game challenge under $0.25 is refused');
    eq(readCmd().invites.g4abcdef, undefined, 'a player cannot challenge themself');
  }

  // ── a result for a battle the service does not run is ignored ──
  const s0 = net.sends.length;
  writeState({ players: [], battles: [], results: [{ id: 'ob-000000000000', outcome: 'win', winner: 'a', flags: [] }] });
  await bridgeTick();
  eq(net.sends.length, s0, 'a result for an unknown battle pays nothing');

  // ── free roam, and FIGHT pressed while already on the server ──
  fresh();
  eq((await api({ action: 'play' })).body.password, 'test-pass', 'play: anyone with the app gets the server for free roam');
  {
    const c2 = await api(signed('A', 'create', 0, { usd: 0.5, name: 'Alice' }));
    const id2 = c2.body.battle.id, st2 = c2.body.deposit.lamports;
    await api(signed('A', 'fund', id2, { depositSig: payTx('A', st2) }));
    await api({ action: 'poll', id: id2, address: addrOf('A') });
    await api(signed('B', 'accept', id2, { name: 'Bob' }));
    await api(signed('B', 'fund', id2, { depositSig: payTx('B', st2) }));
    writeState({ players: [{ id: 3, name: 'Alice', ip: '198.51.100.1' }, { id: 4, name: 'Zed', ip: '198.51.100.7' }, { id: 9, name: 'Kim', ip: '198.51.100.9', fighting: true }], battles: [], results: [] });
    await bridgeTick();
    const h = await api({ action: 'claim', ticket: (await api(signed('A', 'ticket', id2))).body.ticket, name: 'Alice', here: true }, '198.51.100.1');
    eq(h.body.name, 'Alice', 'FIGHT from free roam: the fight takes the player already on the server, own name kept');
    eq(h.body.here, true, 'and the app is told not to restart the game');
    eq((await api({ action: 'claim', ticket: (await api(signed('B', 'ticket', id2))).body.ticket, name: 'Bob', here: true }, '198.51.100.2')).body.error, 'Your game is open but not on the Online Battles server. Close it, then press Fight again.', 'a game open but not on the server is told to close it');
    eq((await api({ action: 'claim', ticket: (await api(signed('B', 'ticket', id2))).body.ticket, name: 'Bob', here: true }, '198.51.100.1')).body.error, 'You cannot fight yourself.', 'nobody takes the other side with the same player');
    eq((await api({ action: 'claim', ticket: (await api(signed('B', 'ticket', id2))).body.ticket, name: 'Kim', here: true }, '198.51.100.9')).body.error, 'Your game is open but not on the Online Battles server. Close it, then press Fight again.', 'a player already in another fight is not taken');
    writeState({ players: [{ id: 3, name: 'Alice', ip: '198.51.100.1' }, { id: 5, name: 'Bobby', ip: '198.51.100.2' }], battles: [], results: [] });
    await bridgeTick();
    eq((await api({ action: 'claim', ticket: (await api(signed('B', 'ticket', id2))).body.ticket, name: 'Bob', here: true }, '198.51.100.2')).body.name, 'Bobby', 'the one player from that address is taken, whatever their game name');
    eq((await api({ action: 'list' })).body.battles.find((b) => b.id === id2).status, 'live', 'both linked from free roam = live');
    await bridgeTick();
    const sent = readCmd().battles.find((b) => b.id === id2);
    eq(sent && sent.a.name + '@' + sent.a.ip + ' ' + sent.b.name + '@' + sent.b.ip, 'Alice@198.51.100.1 Bobby@198.51.100.2', 'the game server is told each fighter by name and address');
  }

  console.log((fail ? 'FAILED ' : 'ALL PASS ') + pass + ' passed, ' + fail + ' failed');
  process.exit(fail ? 1 : 0);
}).catch((e) => { console.error(e); process.exit(1); });
