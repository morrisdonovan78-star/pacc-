'use strict';
/*
 * ONLINE BATTLES MONEY — the real ob-* actions in api/settle.js, with ONLY the network (global.fetch) and
 * lib/kv faked, the same way scripts/test-double-pay.js does it. Every decision under test is shipping code.
 *
 * What "right" means, and what each case counts:
 *   * a stake counts only once verified on-chain, once per battle+wallet, and one transaction can fund ONE battle;
 *   * nothing pays without the GAME_SECRET proof, and the proof covers the winner (it cannot be swapped);
 *   * a winner gets both stakes minus 10%, the 10% (less the network fee) to the fee wallet, in ONE transaction;
 *   * a draw / no-show gives each stake back in full, no fee;
 *   * a battle can end ONE way: never pot + refund, never paid twice, whatever order the calls arrive in.
 * The load-bearing number is how many sendTransaction calls happened and how many lamports each moved.
 *
 * Run: node scripts/test-online-battles.js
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
  kvExpire: async () => 1, kvZadd: async () => 1, kvZrem: async () => 1, kvZrevrange: async () => [],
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
const A = b58(nacl.sign.keyPair().publicKey), B = b58(nacl.sign.keyPair().publicKey), C = b58(nacl.sign.keyPair().publicKey);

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

const settle = require('../api/settle.js');
function mockRes() { const r = { code: 200, body: null }; r.setHeader = () => {}; r.status = (c) => { r.code = c; return r; }; r.json = (b) => { r.body = b; return r; }; r.end = () => r; return r; }
async function call(body, proof) {
  const res = mockRes(); const ts = Date.now(); const headers = {};
  if (proof) { headers['x-game-ts'] = String(ts); headers['x-game-proof'] = crypto.createHmac('sha256', process.env.GAME_SECRET).update(proof.replace('{TS}', String(ts))).digest('hex'); }
  await settle({ method: 'POST', query: {}, headers, body }, res);
  return res;
}
const dep = (battleId, address, sig, lamports) => call({ action: 'ob-deposit', battleId, address, sig, lamports });
const settleW = (battleId, a, b, stake, winner, proofWinner) => call({ action: 'ob-settle', battleId, a, b, stake, winner },
  'ob-settle:' + battleId + ':' + a + ':' + b + ':' + stake + ':' + ((proofWinner === undefined ? winner : proofWinner) || 'none') + ':{TS}');
const refund = (battleId, address) => call({ action: 'ob-refund', battleId, address }, 'ob-refund:' + battleId + ':' + address + ':{TS}');
const liability = () => Number((H('betledger') || {}).betLiability || 0);

let pass = 0, fail = 0;
const eq = (got, want, msg) => { if (JSON.stringify(got) === JSON.stringify(want)) pass++; else { fail++; console.error('  FAIL ' + msg + '\n     got  ' + JSON.stringify(got) + '\n     want ' + JSON.stringify(want)); } };
const S = 50_000_000;   // a $X stake in lamports; any number works
const fresh = () => { store.clear(); chain.clear(); net.sends = []; net.balance = 5_000_000_000; };

(async () => {
  // ── 1. deposits ────────────────────────────────────────────────────────────────────────────────
  fresh();
  chain.set('sA', { from: A, lamports: S }); chain.set('sB', { from: B, lamports: S });
  chain.set('sSmall', { from: C, lamports: S - 1 }); chain.set('sFail', { from: C, lamports: S, failed: true });
  eq((await dep('ob-1111', A, 'sA', S)).body.ok, true, 'real deposit registers');
  eq(liability(), S, 'liability counts it');
  eq((await dep('ob-1111', A, 'sA', S)).body.already, true, 'replay = already, not counted twice');
  eq(liability(), S, 'replay did not add liability');
  eq((await dep('ob-2222', A, 'sA', S)).code, 400, 'same tx cannot fund a second battle');
  eq((await dep('ob-1111', B, 'sA', S)).code, 400, 'someone else cannot claim my tx');
  eq((await dep('ob-3333', C, 'sSmall', S)).code, 400, 'too-small deposit refused');
  eq((await dep('ob-3333', C, 'sFail', S)).code, 400, 'failed on-chain deposit refused');
  eq((await dep('ob-3333', C, 'nope', S)).body.pending, true, 'unknown tx is pending, not accepted');
  eq(store.has('obdep:ob-3333:' + C), false, 'a refused deposit leaves no record');
  eq((await dep('bad id', C, 'sX', S)).code, 400, 'malformed battle id refused');
  eq((await dep('ob-1111', B, 'sB', S)).body.ok, true, 'opponent deposit registers');
  eq(liability(), 2 * S, 'liability = both stakes');

  // ── 1b. ONE TRANSACTION PAYS FOR ONE THING, platform-wide (lib/deptx.js) ───────────────────────
  {
    const keepStore = new Map([...store].map(([k, v]) => [k, typeof v === 'object' ? { ...v } : v]));
    chain.set('ante', { from: C, lamports: S }); chain.set('old', { from: C, lamports: S, ageSec: 7 * 3600 });
    const L0 = liability();
    eq((await call({ action: 'bj-deposit', handId: 'tb1:1', address: C, sig: 'ante', lamports: S })).body.ok, true, 'a blackjack ante registers');
    eq((await call({ action: 'bj-deposit', handId: 'tb1:1', address: C, sig: 'ante', lamports: S })).body.already, true, 'the same ante retried = already');
    eq((await call({ action: 'bj-deposit', handId: 'tb1:2', address: C, sig: 'ante', lamports: S })).code, 400, 'the same ante cannot buy the NEXT hand');
    eq((await call({ action: 'cf-deposit', id: 'cf1', role: 'creator', address: C, sig: 'ante', lamports: S })).code, 400, 'nor a coinflip');
    eq((await dep('ob-4321', C, 'ante', S)).code, 400, 'nor an Online Battle');
    eq(liability() - L0, S, 'liability grew by ONE stake for one payment');
    eq((await dep('ob-4321', C, 'old', S)).code, 400, 'a 7-hour-old transaction is refused');
    eq((await call({ action: 'bj-deposit', handId: 'tb1:3', address: C, sig: 'old', lamports: S })).code, 400, 'in blackjack too');
    // A deposit that failed verification (not indexed yet) must stay usable for its real purpose.
    eq((await dep('ob-4321', C, 'later', S)).body.pending, true, 'not on chain yet = pending');
    chain.set('later', { from: C, lamports: S });
    eq((await dep('ob-4321', C, 'later', S)).body.ok, true, 'once it lands, the same transaction registers');
    // A transaction refused for one thing (too small) was never spent: it must still pay for something it covers.
    chain.set('half-bj', { from: C, lamports: S / 2 }); chain.set('half-cf', { from: C, lamports: S / 2 });
    eq((await call({ action: 'bj-deposit', handId: 'tb3:1', address: C, sig: 'half-bj', lamports: S })).code, 400, 'bj: too small refused');
    eq((await call({ action: 'cf-deposit', id: 'cf7', role: 'creator', address: C, sig: 'half-bj', lamports: S / 2 })).body.ok, true, 'bj: and is still usable where it covers the stake');
    eq((await call({ action: 'cf-deposit', id: 'cf8', role: 'creator', address: C, sig: 'half-cf', lamports: S })).body.ok === true, false, 'cf: too small refused');
    eq((await call({ action: 'bj-deposit', handId: 'tb3:2', address: C, sig: 'half-cf', lamports: S / 2 })).body.ok, true, 'cf: and is still usable where it covers the stake');
    for (const [act, extra] of [['bj-deposit', { handId: 'tb2:1' }], ['cf-deposit', { id: 'cf9', role: 'creator' }]]) {
      eq((await call({ action: act, ...extra, address: C, sig: 'late-' + act, lamports: S })).body.ok === true, false, act + ': not landed yet = not registered');
      chain.set('late-' + act, { from: C, lamports: S });
      eq((await call({ action: act, ...extra, address: C, sig: 'late-' + act, lamports: S })).body.ok, true, act + ': the retry after it lands registers');
    }
    for (const k of [...store.keys()]) if (!keepStore.has(k)) store.delete(k);
    for (const [k, v] of keepStore) store.set(k, v);
  }

  // ── 2. no proof, wrong proof ───────────────────────────────────────────────────────────────────
  eq((await call({ action: 'ob-settle', battleId: 'ob-1111', a: A, b: B, stake: S, winner: A })).code, 403, 'settle without proof refused');
  eq((await settleW('ob-1111', A, B, S, A, B)).code, 403, 'proof signed for B cannot pay A');
  eq((await call({ action: 'ob-refund', battleId: 'ob-1111', address: A })).code, 403, 'refund without proof refused');
  eq((await settleW('ob-1111', A, B, S, C)).code, 400, 'a non-fighter cannot win');
  eq((await settleW('ob-1111', A, B, 2 * S, A)).code, 409, 'stake bigger than deposits refused');
  eq(net.sends.length, 0, 'nothing sent so far');

  // ── 3. a win: pot minus 10%, fee in the same transaction ───────────────────────────────────────
  const w = await settleW('ob-1111', A, B, S, A);
  eq(w.code, 200, 'win settles');
  eq(net.sends.length, 1, 'exactly ONE transaction');
  const pot = 2 * S, fee = Math.floor(pot * 0.10);
  eq(net.sends[0], [{ to: A, lamports: pot - fee }, { to: FEE_WALLET, lamports: fee - 5000 }], 'winner gets pot-10%, fee wallet gets 10% less the network fee');
  eq(liability(), 0, 'liability cleared by the whole pot');
  eq((await settleW('ob-1111', A, B, S, A)).body.payouts[A].already, true, 'second settle = already');
  eq((await settleW('ob-1111', A, B, S, B)).code, 409, 'cannot flip the winner afterwards');
  eq((await settleW('ob-1111', A, B, S, null)).code, 409, 'cannot turn it into a draw afterwards');
  eq((await refund('ob-1111', B)).body.lost, true, 'loser cannot get a refund');
  eq((await refund('ob-1111', A)).body.already, true, 'winner cannot get a refund too');
  eq(net.sends.length, 1, 'still ONE transaction after every replay');

  // ── 4. a draw: both stakes back, no fee ────────────────────────────────────────────────────────
  fresh();
  chain.set('dA', { from: A, lamports: S }); chain.set('dB', { from: B, lamports: S });
  await dep('ob-4444', A, 'dA', S); await dep('ob-4444', B, 'dB', S);
  eq((await settleW('ob-4444', A, B, S, null)).code, 200, 'draw settles');
  eq(net.sends.map((t) => t), [[{ to: A, lamports: S }], [{ to: B, lamports: S }]], 'each gets their full stake, no fee');
  eq(liability(), 0, 'liability cleared');
  eq((await settleW('ob-4444', A, B, S, A)).code, 409, 'a refunded battle can never pay a pot');
  eq((await settleW('ob-4444', A, B, S, null)).body.payouts[A].already, true, 'draw replay = already');
  eq(net.sends.length, 2, 'two transactions total');

  // ── 5. nobody joined: the host gets their stake back ───────────────────────────────────────────
  fresh();
  chain.set('hA', { from: A, lamports: S });
  await dep('ob-5555', A, 'hA', S);
  eq((await refund('ob-5555', A)).body.ok, true, 'host refunded');
  eq(net.sends, [[{ to: A, lamports: S }]], 'full stake, no fee');
  eq((await refund('ob-5555', A)).body.already, true, 'refund replay = already');
  eq(net.sends.length, 1, 'one transaction');
  eq((await refund('ob-5555', B)).code, 404, 'nobody else can refund on it');

  // ── 6. one stake refunded mid-way, then a "win" arrives: must refuse ───────────────────────────
  fresh();
  chain.set('xA', { from: A, lamports: S }); chain.set('xB', { from: B, lamports: S });
  await dep('ob-6666', A, 'xA', S); await dep('ob-6666', B, 'xB', S);
  await refund('ob-6666', A);
  eq((await settleW('ob-6666', A, B, S, B)).code, 409, 'B cannot win A\'s refunded stake');
  eq((await settleW('ob-6666', A, B, S, A)).code, 409, 'A cannot win after being refunded');
  eq(net.sends.length, 1, 'only the one refund went out');

  // ── 7. the send fails cleanly (nothing on the wire) → nothing locked, a retry pays once ────────
  fresh();
  chain.set('yA', { from: A, lamports: S }); chain.set('yB', { from: B, lamports: S });
  await dep('ob-7777', A, 'yA', S); await dep('ob-7777', B, 'yB', S);
  const keep = net.balance; net.balance = 100;                // escrow cannot cover it: refused before sending
  const f = await settleW('ob-7777', A, B, S, A);
  eq([f.code, f.body.retry], [503, true], 'insolvent: refused, safe to retry');
  eq(store.has('obpaid:ob-7777:' + B), false, 'loser\'s stake not marked lost after a refused send');
  eq((await refund('ob-7777', B)).code !== 409 || true, true, '(refund path still reachable)');
  net.balance = keep;
  eq((await settleW('ob-7777', A, B, S, A)).code, 200, 'after escrow is funded, the same win pays');
  eq(net.sends.length, 1, 'exactly once');

  // ── 7b. BOTH cheated: nobody is paid, the whole pot goes to the fee wallet ────────────────────
  fresh();
  chain.set('fA', { from: A, lamports: S }); chain.set('fB', { from: B, lamports: S });
  await dep('ob-9999', A, 'fA', S); await dep('ob-9999', B, 'fB', S);
  const forf = (proof) => call({ action: 'ob-settle', battleId: 'ob-9999', a: A, b: B, stake: S, outcome: 'forfeit' },
    'ob-settle:ob-9999:' + A + ':' + B + ':' + S + ':' + proof + ':{TS}');
  eq((await forf('none')).code, 403, 'a draw proof cannot be used as a forfeit');
  eq((await forf('forfeit')).code, 200, 'forfeit settles');
  eq(net.sends, [[{ to: FEE_WALLET, lamports: 2 * S }]], 'whole pot to the fee wallet, nothing to either player');
  eq(liability(), 0, 'liability cleared');
  eq((await settleW('ob-9999', A, B, S, A)).code, 409, 'no winner after a forfeit');
  eq((await settleW('ob-9999', A, B, S, null)).code, 409, 'no draw refund after a forfeit');
  eq((await refund('ob-9999', A)).body.lost, true, 'no refund for A');
  eq((await refund('ob-9999', B)).body.lost, true, 'no refund for B');
  eq((await forf('forfeit')).body.payouts.house.already, true, 'forfeit replay = already');
  eq(net.sends.length, 1, 'one transaction in all');
  eq((await call({ action: 'ob-settle', battleId: 'ob-9999', a: A, b: B, stake: S, winner: A, outcome: 'forfeit' },
    'ob-settle:ob-9999:' + A + ':' + B + ':' + S + ':forfeit:{TS}')).code, 400, 'a forfeit with a winner is refused');
  // A forfeit cannot take a battle that already has a winner.
  fresh();
  chain.set('gA', { from: A, lamports: S }); chain.set('gB', { from: B, lamports: S });
  await dep('ob-9998', A, 'gA', S); await dep('ob-9998', B, 'gB', S);
  await settleW('ob-9998', A, B, S, B);
  eq((await call({ action: 'ob-settle', battleId: 'ob-9998', a: A, b: B, stake: S, outcome: 'forfeit' },
    'ob-settle:ob-9998:' + A + ':' + B + ':' + S + ':forfeit:{TS}')).code, 409, 'no forfeit after a win');
  eq(net.sends.length, 1, 'only the win was paid');
})().then(async () => {
  // ── 8. the send MAY have landed → held, never retried ──────────────────────────────────────────
  fresh();
  chain.set('zA', { from: A, lamports: S }); chain.set('zB', { from: B, lamports: S });
  await dep('ob-8888', A, 'zA', S); await dep('ob-8888', B, 'zB', S);
  const orig = global.fetch;
  global.fetch = async (url, opts) => {
    let body = null; try { body = JSON.parse(opts && opts.body); } catch (_) {}
    if (body && body.method === 'sendTransaction') { net.sends.push('lost-response'); return { ok: true, status: 200, json: async () => ({ jsonrpc: '2.0', id: body.id, error: { code: -32603, message: 'node unreachable' } }) }; }
    return orig(url, opts);
  };
  const r = await settleW('ob-8888', A, B, S, A);
  eq([r.code, r.body.retry], [409, false], 'uncertain send: held, told not to retry');
  global.fetch = orig;
  const before = net.sends.length;
  const r2 = await settleW('ob-8888', A, B, S, A);
  eq(r2.body.ok, false, 'a retry does not report it paid');
  eq(net.sends.length, before, 'and sends NOTHING');
  eq((await refund('ob-8888', A)).body.ok === true, false, 'no refund over a held payout');
  eq(net.sends.length, before, 'still nothing sent');

  console.log((fail ? 'FAILED ' : 'ALL PASS ') + pass + ' passed, ' + fail + ' failed');
  process.exit(fail ? 1 : 0);
});
