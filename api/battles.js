'use strict';
/*
 * ONLINE BATTLES — matchmaking, the no-typing link to the game, and the bridge to the game server.
 * See ONLINE_BATTLES.md. Money moves ONLY through settle.js's ob-* actions; this file never sends SOL.
 *
 *   browser  ──► /pac/api/battles  list | poll | create | fund | accept | cancel | ticket
 *   PC app   ──► /pac/api/battles  claim   (one-time ticket → a secret fight name for this battle)
 *   bridge   (runs inside this process every 2 s, only on the box that hosts the game server):
 *            reads  <DATA>/state.json   — who is on the server, each battle's progress, finished results
 *            writes <DATA>/commands.json — the battles to run, file-check verdicts, acknowledgements
 *            reads  the game server's log — its game-file check for each fighter
 *            turns each result into ob-settle (GAME_SECRET-signed here; the secret never reaches the game).
 *
 * Every browser action that touches a battle is SIGNED by the wallet (ed25519, same message format as
 * settle.js's verifyPlayerSig), because the address a browser claims proves nothing by itself: without
 * this, an opponent could take your fight link and put a friend who loses on purpose into your slot.
 */
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const nacl = require('tweetnacl');
const { kvGet, kvSet, kvSetNX, kvDel, kvZadd, kvZrem, kvZrevrange } = require('../lib/kv');

const GAME_SECRET = (process.env.GAME_SECRET || '').trim();
const DATA = process.env.BATTLES_DATA || '/opt/vimp-server/server/resources/vimp-battles/data';
const VIMP_LOG_DIR = process.env.VIMP_LOG_DIR || '/opt/vimp-server/logs';
const SERVER_ADDR = process.env.BATTLES_SERVER || '64.177.126.216:7788';
// The game server's join password. Handed ONLY to a PC app redeeming a valid one-time Fight link, so it never
// has to ship inside the public download. Set on the box in the backend's environment file, never in git.
const SERVER_PASSWORD = (process.env.BATTLES_SERVER_PASSWORD || '').trim();
const MIN_USD = 0.25;
const MAX_USD = Number(process.env.BATTLES_MAX_USD || 50);
const TTL = 7 * 86400;
const HOLD_MS = 3 * 60 * 1000;          // an accepter has this long to send their stake
const HOST_GONE_MS = 90 * 1000;         // an open challenge whose host closed the page is cancelled + refunded
const FUND_MS = 10 * 60 * 1000;         // a challenge never funded is dropped (no money involved)
const LINK_MS = 15 * 60 * 1000;         // both fighters must have their game linked in this time, or both refunded
const RESULT_MS = 45 * 60 * 1000;
const INVITE_MS = 5 * 60 * 1000;        // a challenge made IN the game: both stakes must be in by then, or all refunded
const SITE = (process.env.BATTLES_SITE || 'https://snakepot.com').replace(/\/+$/, '');       // a live battle with no result from the server after this: both refunded

// ── helpers ─────────────────────────────────────────────────────────────────────────────────────────
const B58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
function b58Decode(str) {
  let n = 0n;
  for (const c of String(str)) { const i = B58.indexOf(c); if (i < 0) throw new Error('bad base58'); n = n * 58n + BigInt(i); }
  let hex = n.toString(16); if (hex.length % 2) hex = '0' + hex;
  const lead = /^1*/.exec(String(str))[0].length;
  return Buffer.concat([Buffer.alloc(lead), Buffer.from(n ? hex : '', 'hex')]);
}
const isAddr = (a) => { try { return b58Decode(a).length === 32; } catch (_) { return false; } };
// The message a wallet signs: 'pac-arena:ob-<action>:<address>:<battle id or 0>:<unix seconds>'.
function signedBy(b, action) {
  try {
    const addr = String(b.address || ''), ts = Number(b.ts || 0), sig = String(b.sig || '');
    if (!isAddr(addr) || !sig || Math.abs(Date.now() / 1000 - ts) > 120) return false;
    const msg = 'pac-arena:ob-' + action + ':' + addr + ':' + String(b.id || 0) + ':' + ts;
    return nacl.sign.detached.verify(Buffer.from(msg, 'utf8'), Buffer.from(sig, 'base64'), b58Decode(addr));
  } catch (_) { return false; }
}
function mockRes() {
  const r = { code: 200, body: null, headers: {} };
  r.setHeader = (k, v) => { r.headers[k] = v; }; r.getHeader = () => undefined; r.hasHeader = () => false;
  r.status = (c) => { r.code = c; return r; }; r.json = (o) => { r.body = o; return r; }; r.end = () => r; r.send = (o) => { r.body = o; return r; };
  return r;
}
// settle.js in this same process, as a server-to-server call. GAME_SECRET signs it here, never anywhere else.
async function settleCall(body, proofPayload) {
  const settle = require('./settle');
  const headers = {};
  if (proofPayload) {
    const ts = Date.now();
    headers['x-game-ts'] = String(ts);
    headers['x-game-proof'] = crypto.createHmac('sha256', GAME_SECRET).update(proofPayload + ':' + ts).digest('hex');
  }
  const res = mockRes();
  await settle({ method: 'POST', query: {}, headers, body }, res);
  return { code: res.code, body: res.body || {} };
}
async function solPrice() {
  const res = mockRes();
  await require('./price')({ method: 'GET', query: {}, headers: {}, body: undefined }, res);
  const p = Number(res.body && res.body.price);
  return p > 0 ? p : 0;
}
const clientIp = (req) => String(req.headers['cf-connecting-ip'] || req.headers['x-forwarded-for'] || (req.socket && req.socket.remoteAddress) || '').split(',')[0].trim();
const ipv4 = (ip) => { const m = /^(?:::ffff:)?(\d{1,3}(?:\.\d{1,3}){3})$/.exec(ip); return m ? m[1] : ''; };
const cleanName = (s) => String(s || '').replace(/[^A-Za-z0-9_]/g, '').slice(0, 16) || 'Player';

const bKey = (id) => 'ob:b:' + id;
async function load(id) { const raw = await kvGet(bKey(id)); return raw ? JSON.parse(raw) : null; }
async function save(bt) { bt.updated = Date.now(); await kvSet(bKey(bt.id), JSON.stringify(bt), TTL); }
// One writer per battle at a time (browser actions and the bridge both change battles).
async function withBattle(id, fn) {
  for (let i = 0; i < 40; i++) {
    if (await kvSetNX('ob:lk:' + id, '1', 20)) {
      try { const bt = await load(id); if (!bt) return { missing: true }; const out = await fn(bt); return { bt, out }; }
      finally { await kvDel('ob:lk:' + id).catch(() => {}); }
    }
    await new Promise((r) => setTimeout(r, 150));
  }
  return { busy: true };
}
// May this side get (and redeem) a Fight link now?
const linkable = (bt, side) => side === 'a'
  ? !!bt.a.funded && ['open', 'accepting', 'ready', 'live'].includes(bt.status)
  : side === 'b' && ['ready', 'live'].includes(bt.status);
const other = (side) => (side === 'a' ? 'b' : 'a');
// Which side a stake link's key opens (compared in constant time; a key is 32 hex digits).
function keySide(bt, k) {
  if (!/^[0-9a-f]{32}$/.test(k)) return null;
  for (const s of ['a', 'b']) {
    const want = Buffer.from(String((bt[s] && bt[s].key) || ''), 'utf8'), got = Buffer.from(k, 'utf8');
    if (want.length === got.length && crypto.timingSafeEqual(want, got)) return s;
  }
  return null;
}
const note = (bt, text) => { bt.log = (bt.log || []).concat([{ t: Date.now(), text }]).slice(-40); };

function view(bt, me) {
  const side = me && bt.a.addr === me ? 'a' : me && bt.b && bt.b.addr === me ? 'b' : null;
  return {
    id: bt.id, status: bt.status, usd: bt.usd, stake: bt.stake, created: bt.created, toWin: bt.toWin === 2 ? 2 : 1,
    host: { name: bt.a.name, funded: !!bt.a.funded, linked: !!bt.a.fightName, here: !!bt.a.here },
    rival: bt.b ? { name: bt.b.name, funded: !!bt.b.funded, linked: !!bt.b.fightName, here: !!bt.b.here } : null,
    you: side, phase: bt.phase || null, round: bt.round || 0, score: bt.score || [0, 0],
    result: bt.result ? { outcome: bt.result.outcome, winner: bt.result.winner ? bt[bt.result.winner].name : null,
                          reason: bt.result.reason, paid: bt.paid || null } : null,
    holdLeft: bt.status === 'accepting' ? Math.max(0, bt.holdUntil - Date.now()) : 0,
    server: side ? SERVER_ADDR : undefined,
    inGame: !!bt.game,
    inviteLeft: bt.status === 'invite' ? Math.max(0, bt.inviteUntil - Date.now()) : 0,
  };
}

// ── the game server's view, refreshed by the bridge ───────────────────────────────────────────────────
let serverState = { players: [], battles: [], results: [], at: 0 };
async function online() {
  // The bridge runs only next to the game server; anywhere else the list comes from the last snapshot it saved.
  if (Date.now() - serverState.at < 10000) return serverState.players.map((p) => p.name);
  const raw = await kvGet('ob:online').catch(() => null);
  try { const o = JSON.parse(raw || '{}'); return Date.now() - (o.at || 0) < 30000 ? o.names || [] : []; } catch (_) { return []; }
}

// ── the HTTP handler ───────────────────────────────────────────────────────────────────────────────────
module.exports = async function handler(req, res) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
  if (req.method === 'OPTIONS') return res.status(200).end();
  let b = req.body;
  if (typeof b === 'string') { try { b = JSON.parse(b); } catch (_) { b = {}; } }
  b = b || {};
  if (req.method === 'GET') b = { action: 'list', ...(req.query || {}) };
  const act = String(b.action || '');

  if (act === 'list') {
    const ids = ((await kvZrevrange('ob:idx', 0, 79)) || []).filter((_, i) => i % 2 === 0);
    const out = [];
    for (const id of ids) {
      const bt = await load(id);
      if (!bt) { await kvZrem('ob:idx', id).catch(() => {}); continue; }
      if (['funding'].includes(bt.status)) continue;
      if (bt.status === 'invite' && !(b.address && (bt.a.addr === b.address || (bt.b && bt.b.addr === b.address)))) continue;
      if (['done', 'cancelled', 'refunded', 'held'].includes(bt.status) && Date.now() - bt.updated > 10 * 60 * 1000) continue;
      out.push(view(bt, String(b.address || '')));
    }
    return res.status(200).json({ ok: true, online: await online(), battles: out, minUsd: MIN_USD, maxUsd: MAX_USD });
  }

  // The host's page calls this every few seconds while it is open; a host who leaves is noticed by its absence.
  if (act === 'poll') {
    const bt = await load(String(b.id || ''));
    if (!bt) return res.status(404).json({ error: 'not found' });
    const me = String(b.address || '');
    if (me && (bt.a.addr === me || (bt.b && bt.b.addr === me))) await kvSet('ob:seen:' + bt.id + ':' + me, String(Date.now()), 3600);
    return res.status(200).json({ ok: true, battle: view(bt, me) });
  }

  // ── signed actions ──
  const me = String(b.address || '');
  if (['create', 'accept', 'cancel', 'fund', 'ticket', 'invite'].includes(act)) {
    if (!signedBy(b, act)) return res.status(401).json({ error: 'Your wallet signature did not check out — try again.' });
    if (await kvGet('ob:ban:' + me)) return res.status(403).json({ error: 'This wallet is banned from Online Battles for breaking the rules.' });
  }

  if (act === 'create') {
    const usd = Math.round(Number(b.usd) * 100) / 100;
    if (!(usd >= MIN_USD) || usd > MAX_USD) return res.status(400).json({ error: 'Stake must be $' + MIN_USD.toFixed(2) + ' to $' + MAX_USD });
    const price = await solPrice();
    if (!price) return res.status(503).json({ error: 'SOL price unavailable — try again in a moment.', retry: true });
    // Only one open challenge per wallet.
    const ids = ((await kvZrevrange('ob:idx', 0, 79)) || []).filter((_, i) => i % 2 === 0);
    for (const id of ids) {
      const o = await load(id);
      if (!o || o.a.addr !== me) continue;
      // Your own challenge that was never paid for (wallet prompt closed): replace it. It is cancelled, so a payment
      // for it that lands later is refunded instead of opening it.
      if (o.status === 'funding' && !o.a.funded) {
        await withBattle(o.id, async (bt) => { if (bt.status === 'funding' && !bt.a.funded) { bt.status = 'cancelled'; note(bt, 'replaced by a new challenge'); await save(bt); } });
        continue;
      }
      if (['funding', 'open', 'accepting', 'ready', 'live'].includes(o.status)) return res.status(409).json({ error: 'You already have a battle going.', id: o.id });
    }
    const id = 'ob-' + crypto.randomBytes(6).toString('hex');
    // First to 1 kill (the default) or first to 2: anything else is first to 1.
    const toWin = Number(b.kills) === 2 ? 2 : 1;
    const bt = { id, usd, stake: Math.floor((usd / price) * 1e9), price, created: Date.now(), status: 'funding', toWin,
                 a: { addr: me, name: cleanName(b.name) }, b: null, log: [] };
    note(bt, 'created by ' + bt.a.name + ' for $' + usd + ', first to ' + toWin);
    await save(bt); await kvZadd('ob:idx', Date.now(), id);
    return res.status(200).json({ ok: true, battle: view(bt, me), deposit: { lamports: bt.stake, memo: 'ob:' + id, to: require('./settle').escrowAddress() } });
  }

  if (act === 'accept') {
    const r = await withBattle(String(b.id || ''), async (bt) => {
      if (bt.a.addr === me) return { err: 'You cannot fight yourself.', code: 409 };
      if (bt.status === 'accepting' && bt.holdUntil < Date.now() && !(bt.b && bt.b.funded)) { bt.status = 'open'; bt.b = null; }
      if (bt.status !== 'open') return { err: 'Someone else took this battle.', code: 409 };
      bt.status = 'accepting'; bt.holdUntil = Date.now() + HOLD_MS;
      bt.b = { addr: me, name: cleanName(b.name) };
      note(bt, bt.b.name + ' accepted');
      await save(bt);
    });
    if (r.busy) return res.status(429).json({ error: 'busy — try again', retry: true });
    if (r.missing) return res.status(404).json({ error: 'not found' });
    if (r.out && r.out.err) return res.status(r.out.code).json({ error: r.out.err });
    return res.status(200).json({ ok: true, battle: view(r.bt, me), deposit: { lamports: r.bt.stake, memo: 'ob:' + r.bt.id, to: require('./settle').escrowAddress() } });
  }

  // fund {id, depositSig}: the stake has been sent to escrow; register it (verified on-chain by ob-deposit).
  if (act === 'fund') {
    const id = String(b.id || ''), dsig = String(b.depositSig || '');
    const bt0 = await load(id);
    if (!bt0) return res.status(404).json({ error: 'not found' });
    const dep = await settleCall({ action: 'ob-deposit', battleId: id, address: me, sig: dsig, lamports: bt0.stake });
    if (dep.code === 202 || dep.code === 503) return res.status(202).json({ ok: false, pending: true, retry: true, error: dep.body.error });
    if (!dep.body.ok) return res.status(400).json({ ok: false, error: dep.body.error || 'deposit not accepted' });
    const r = await withBattle(id, async (bt) => {
      const side = bt.a.addr === me ? 'a' : bt.b && bt.b.addr === me ? 'b' : null;
      // A stake that arrives for a slot that is no longer this wallet's (hold ran out, battle cancelled) goes
      // straight back: it is registered, so it can be refunded, and nothing else can spend it.
      const stillValid = side === 'a' ? ['funding', 'open', 'accepting'].includes(bt.status) || bt.a.funded || (bt.game && bt.status === 'invite')
                       : side === 'b' ? (bt.status === 'accepting' || bt.b.funded || (bt.game && bt.status === 'invite')) : false;
      if (!side || !stillValid) return { refund: true };
      if (!bt[side].funded) { bt[side].funded = true; note(bt, bt[side].name + ' staked'); }
      if (side === 'a' && bt.status === 'funding') { bt.status = 'open'; await kvSet('ob:seen:' + bt.id + ':' + me, String(Date.now()), 3600); }
      if (bt.a.funded && bt.b && bt.b.funded && ['open', 'accepting'].includes(bt.status)) { bt.status = 'ready'; bt.readyAt = Date.now(); note(bt, 'both staked'); }
      // Made in the game: both players are already in it under the names the server gave, so it goes live at once.
      if (bt.game && bt.status === 'invite' && bt.a.funded && bt.b.funded) { bt.status = 'live'; bt.readyAt = bt.liveAt = Date.now(); note(bt, 'both staked: sent to the game server'); }
      await save(bt);
    });
    if (r.out && r.out.refund) {
      const rf = await settleCall({ action: 'ob-refund', battleId: id, address: me }, 'ob-refund:' + id + ':' + me);
      return res.status(409).json({ ok: false, refunded: !!rf.body.ok, error: 'That battle was no longer yours to join — your stake ' + (rf.body.ok ? 'has been sent back.' : 'is being returned.') });
    }
    if (r.busy) return res.status(429).json({ error: 'busy — try again', retry: true });
    return res.status(200).json({ ok: true, battle: view(r.bt, me) });
  }

  if (act === 'cancel') {
    const r = await withBattle(String(b.id || ''), async (bt) => {
      if (bt.a.addr !== me) return { err: 'Only the host can cancel.', code: 403 };
      if (!['funding', 'open', 'accepting'].includes(bt.status) || (bt.b && bt.b.funded)) return { err: 'The battle is already on.', code: 409 };
      return cancelOpen(bt, 'cancelled by the host');
    });
    if (r.busy) return res.status(429).json({ error: 'busy — try again', retry: true });
    if (r.missing) return res.status(404).json({ error: 'not found' });
    if (r.out && r.out.err) return res.status(r.out.code).json({ error: r.out.err });
    return res.status(200).json({ ok: true, battle: view(r.bt, me) });
  }

  // ── a challenge made in the game ──
  // invite-view {id, k}: what the stake link shows before the wallet signs anything. k is that side's one-time key,
  // sent only to that player's game; without it nothing is shown.
  if (act === 'invite-view') {
    const bt = await load(String(b.id || ''));
    const side = bt && bt.game ? keySide(bt, String(b.k || '')) : null;
    if (!side) return res.status(404).json({ error: 'This challenge link is not valid. Send the challenge again in the game.' });
    const o = other(side);
    return res.status(200).json({ ok: true, side, status: bt.status, usd: bt.usd, stake: bt.stake,
      me: bt[side].gameName, them: bt[o].gameName, claimedByOther: !!bt[side].addr && bt[side].addr !== String(b.address || ''),
      left: bt.status === 'invite' ? Math.max(0, bt.inviteUntil - Date.now()) : 0, battle: view(bt, String(b.address || '')) });
  }
  // invite {id, k, name} (signed): this wallet stakes for that side. Returns the deposit to send, like accept.
  if (act === 'invite') {
    const r = await withBattle(String(b.id || ''), async (bt) => {
      const side = bt.game ? keySide(bt, String(b.k || '')) : null;
      if (!side) return { err: 'This challenge link is not valid. Send the challenge again in the game.', code: 404 };
      if (bt.status !== 'invite' || Date.now() > bt.inviteUntil) return { err: 'This challenge has ended. Send a new one in the game.', code: 409 };
      if (bt[other(side)].addr === me) return { err: 'You cannot fight yourself.', code: 409 };
      if (bt[side].addr && bt[side].addr !== me) return { err: 'Another wallet is already staking for this side.', code: 409 };
      if (!bt[side].addr) { bt[side].addr = me; bt[side].name = cleanName(b.name); note(bt, bt[side].gameName + ' stakes from ' + bt[side].name); await save(bt); }
      return { side };
    });
    if (r.busy) return res.status(429).json({ error: 'busy — try again', retry: true });
    if (r.missing) return res.status(404).json({ error: 'This challenge link is not valid. Send the challenge again in the game.' });
    if (r.out && r.out.err) return res.status(r.out.code).json({ error: r.out.err });
    return res.status(200).json({ ok: true, battle: view(r.bt, me), deposit: { lamports: r.bt.stake, memo: 'ob:' + r.bt.id, to: require('./settle').escrowAddress() } });
  }

  // ticket: the Fight button. A one-time code the browser hands to the PC app through onlinebattles://.
  if (act === 'ticket') {
    const r = await withBattle(String(b.id || ''), async (bt) => {
      const side = bt.a.addr === me ? 'a' : bt.b && bt.b.addr === me ? 'b' : null;
      if (!side) return { err: 'Not your battle.', code: 403 };
      // The host may go into the server as soon as their own stake is in, and wait there for an opponent; the
      // fight starts by itself once both have staked and both are in. The other player links after staking.
      if (!linkable(bt, side)) return { err: side === 'a' ? 'Your stake has not arrived yet.' : 'Stake first, then press Fight.', code: 409 };
      const ticket = crypto.randomBytes(16).toString('hex');
      await kvSet('ob:tk:' + ticket, JSON.stringify({ id: bt.id, side }), 15 * 60);
      return { ticket };
    });
    if (r.busy) return res.status(429).json({ error: 'busy — try again', retry: true });
    if (r.missing) return res.status(404).json({ error: 'not found' });
    if (r.out && r.out.err) return res.status(r.out.code).json({ error: r.out.err });
    return res.status(200).json({ ok: true, ticket: r.out.ticket, link: 'onlinebattles://fight/' + r.out.ticket });
  }

  // claim {ticket, name}: from the PC app. Returns the secret fight name the app must use, and the server.
  // play: free roam on the server for anyone with the Online Battles app (the owner opened the server up, 19 Dec).
  if (act === 'play') return res.status(200).json({ ok: true, server: SERVER_ADDR, password: SERVER_PASSWORD });

  if (act === 'claim') {
    const ticket = String(b.ticket || '');
    if (!/^[0-9a-f]{32}$/.test(ticket)) return res.status(400).json({ error: 'bad ticket' });
    const raw = await kvGet('ob:tk:' + ticket);
    if (!raw) return res.status(404).json({ error: 'This fight link has expired — press Fight again on the website.' });
    await kvDel('ob:tk:' + ticket);
    const t = JSON.parse(raw);
    const r = await withBattle(t.id, async (bt) => {
      if (!linkable(bt, t.side)) return { err: 'This battle is over.', code: 409 };
      const f = bt[t.side];
      // here: the fighter's game is already on the server (free roam). The fight takes that player over where they
      // are: the one player connected from this internet address (by name if there are several), as an in-game
      // challenge does. The server pins that game install's licence at first sight, as for any fighter.
      if (b.here === true) {
        const ip = ipv4(clientIp(req));
        const fresh = Date.now() - serverState.at < 30 * 1000;
        const mine = fresh && ip ? serverState.players.filter((p) => p && p.ip === ip && !p.fighting) : [];
        const want = String(b.name || '').toLowerCase();
        const p = mine.length === 1 ? mine[0] : mine.find((x) => String(x.name || '').replace(/_[0-9a-f]{6}$/, '').toLowerCase() === want);
        const other = bt[t.side === 'a' ? 'b' : 'a'];
        if (!p || !p.name) return { err: 'Your game is open but not on the Online Battles server. Close it, then press Fight again.', code: 409 };
        if (other && other.fightName === String(p.name)) return { err: 'You cannot fight yourself.', code: 409 };
        f.fightName = String(p.name); f.ip = ip; f.inPlace = true;
        note(bt, f.name + ' linked their game, already on the server as ' + f.fightName);
        if (bt.status === 'ready' && bt.a.fightName && bt.b.fightName) { bt.status = 'live'; bt.liveAt = Date.now(); note(bt, 'sent to the game server'); }
        await save(bt);
        return { name: f.fightName, here: true };
      }
      // A secret suffix nobody else can know before the fighter appears with it. Fixed per fighter per battle,
      // so pressing Fight again after a crash gives the same name.
      if (!f.fightName) {
        f.secret = f.secret || crypto.randomBytes(3).toString('hex');
        f.fightName = cleanName(b.name).slice(0, 11) + '_' + f.secret;
      }
      f.ip = ipv4(clientIp(req));
      note(bt, f.name + ' linked their game as ' + f.fightName);
      if (bt.status === 'ready' && bt.a.fightName && bt.b.fightName) { bt.status = 'live'; bt.liveAt = Date.now(); note(bt, 'sent to the game server'); }
      await save(bt);
      return { name: f.fightName };
    });
    if (r.busy) return res.status(429).json({ error: 'busy — try again', retry: true });
    if (r.missing) return res.status(404).json({ error: 'not found' });
    if (r.out && r.out.err) return res.status(r.out.code).json({ error: r.out.err });
    return res.status(200).json({ ok: true, name: r.out.name, here: !!r.out.here, server: SERVER_ADDR, password: SERVER_PASSWORD, battle: t.id });
  }

  return res.status(400).json({ error: 'unknown action' });
};

// Cancel a challenge nobody fought: refund every registered stake in it. Runs under the battle's lock.
async function cancelOpen(bt, why) {
  bt.status = 'cancelled'; note(bt, why);
  await save(bt);
  for (const s of ['a', 'b']) {
    const f = bt[s];
    if (!f || !f.funded) continue;
    const r = await settleCall({ action: 'ob-refund', battleId: bt.id, address: f.addr }, 'ob-refund:' + bt.id + ':' + f.addr);
    f.refund = r.body.ok ? (r.body.tx || 'done') : ('FAILED: ' + (r.body.error || r.code));
    if (!r.body.ok && !r.body.already) { bt.status = 'held'; note(bt, 'refund for ' + f.name + ' did not go through: ' + (r.body.error || r.code)); }
  }
  await save(bt);
}
module.exports._internals = { signedBy, cancelOpen, settleCall };

// ── the bridge ───────────────────────────────────────────────────────────────────────────────────────────
// Integrity: the game server's own game-file check, read from its log. A fighter must have an "ok" verdict
// (their game reported its files, and only the installer's are loaded) before the countdown, and any
// "would be refused" verdict during the battle loses it.
const LARP_ONLY_VERDICT = 'the report does not name a loaded mods\\vimp.asi';
const integrity = new Map();   // name -> { ok: bool, why, t }
let logPos = {};
function readIntegrity() {
  let files = [];
  try { files = fs.readdirSync(VIMP_LOG_DIR).filter((f) => /\.log$|\.txt$/.test(f)).map((f) => path.join(VIMP_LOG_DIR, f)); } catch (_) { return; }
  for (const f of files) {
    let st; try { st = fs.statSync(f); } catch (_) { continue; }
    const from = logPos[f] !== undefined && logPos[f] <= st.size ? logPos[f] : Math.max(0, st.size - 2_000_000);
    if (st.size === from) continue;
    const fd = fs.openSync(f, 'r');
    const buf = Buffer.alloc(st.size - from);
    fs.readSync(fd, buf, 0, buf.length, from); fs.closeSync(fd);
    logPos[f] = st.size;
    for (const line of buf.toString('utf8').split(/\r?\n/)) {
      const m = /integrity: (\S+) \(id (\d+)\) (ok|would be refused)(?::\s*(.*))?$/.exec(line);
      if (!m) continue;
      const why = (m[4] || '').replace(/\s*\(nobody is put out.*$/, '');
      // 'sent no report' / 'cannot be read' are not mods: such a game just cannot start a fight (no 'ok' line), which
      // ends in a full refund if it never clears. Anything else (a file that is not VI:MP's) is cheating.
      const noReport = /sent no report|cannot be read/i.test(why);
      // Under larp (how every Online Battles player runs) VI:MP's client is loaded as the layer's mods\vimp.dll, and
      // the server finds its own file by the NAME vimp.asi only, so it always says this, and nothing else when the
      // rest of the report is clean. That one reason ALONE is the larp layout, not a mod. Anything more on the line
      // (another file, a changed one, a blocked one) is still cheating.
      const larpLayout = m[3] !== 'ok' && why.trim() === LARP_ONLY_VERDICT;
      integrity.set(m[1], { ok: m[3] === 'ok' || larpLayout, flag: m[3] !== 'ok' && !noReport && !larpLayout, why, t: Date.now(), id: Number(m[2]) });
    }
  }
}

let bridgeBusy = false;
async function bridgeTick() {
  if (bridgeBusy) return; bridgeBusy = true;
  try {
    let state = null;
    try { state = JSON.parse(fs.readFileSync(path.join(DATA, 'state.json'), 'utf8')); } catch (_) {}
    if (state) {
      serverState = { players: state.players || [], battles: state.battles || [], results: state.results || [], at: Date.now() };
      await kvSet('ob:online', JSON.stringify({ at: Date.now(), names: serverState.players.map((p) => String(p.name || '').replace(/_[0-9a-f]{6}$/, '')) }), 120).catch(() => {});
    }
    readIntegrity();
    const ids = ((await kvZrevrange('ob:idx', 0, 199)) || []).filter((_, i) => i % 2 === 0);
    const cmd = { battles: [], ack: [], flags: [], filesOk: {}, cancel: [], invites: {} };
    const now = Date.now();
    // A host who linked their game before an opponent arrived: the game server parks them in the arena. The
    // opponent's name follows once they link too (the battle then turns live and is sent in full below).
    // No cheat flags here: there is nobody to award a win to until the battle is live.
    const waitIn = (bt) => {
      if (!bt.a.fightName) return;
      cmd.battles.push({ id: bt.id, a: { name: bt.a.fightName, ip: bt.a.ip || '', shown: bt.a.name || '' }, b: { name: '', ip: '' }, stake: bt.stake, usd: bt.usd, toWin: bt.toWin === 2 ? 2 : 1 });
      const v = integrity.get(bt.a.fightName);
      cmd.filesOk[bt.id] = v && v.ok ? { a: true } : {};
    };
    for (const id of ids) {
      const bt0 = await load(id);
      if (!bt0) continue;
      // ── housekeeping that needs no game server ──
      // Never funded: cancelled, NOT just dropped from the list. A stake that lands later then finds a cancelled
      // battle and is refunded at once; dropping it alone left an invisible 'open' battle nothing would ever refund.
      if (bt0.status === 'funding' && now - bt0.created > FUND_MS) {
        await withBattle(id, async (bt) => { if (bt.status === 'funding') { bt.status = 'cancelled'; note(bt, 'never staked'); await save(bt); } });
        continue;
      }
      // Made in the game and not fully staked in time: every stake paid is refunded.
      if (bt0.status === 'invite') {
        if (now > bt0.inviteUntil) await withBattle(id, async (bt) => { if (bt.status === 'invite') await cancelOpen(bt, 'both stakes were not in within ' + (INVITE_MS / 60000) + ' minutes'); });
        continue;
      }
      if (bt0.status === 'accepting' && bt0.holdUntil < now && !(bt0.b && bt0.b.funded)) {
        await withBattle(id, async (bt) => { if (bt.status === 'accepting' && bt.holdUntil < Date.now() && !(bt.b && bt.b.funded)) { note(bt, bt.b.name + ' did not stake in time'); bt.status = 'open'; bt.b = null; await save(bt); } });
        continue;
      }
      if (bt0.status === 'open') {
        // A host waiting IN the game server counts as here, even with the web page closed or asleep.
        if (bt0.a.fightName && serverState.players.some((p) => p.name === bt0.a.fightName)) await kvSet('ob:seen:' + id + ':' + bt0.a.addr, String(now), 3600);
        const seen = Number(await kvGet('ob:seen:' + id + ':' + bt0.a.addr)) || bt0.created;
        if (now - seen > HOST_GONE_MS) await withBattle(id, async (bt) => { if (bt.status === 'open') await cancelOpen(bt, 'the host left before anyone joined'); });
        else waitIn(bt0);
        continue;
      }
      if (bt0.status === 'ready' && now - bt0.readyAt > LINK_MS) {
        await withBattle(id, async (bt) => { if (bt.status === 'ready') await cancelOpen(bt, 'both games were not linked in time'); });
        continue;
      }
      if (bt0.status === 'accepting' || bt0.status === 'ready') { waitIn(bt0); continue; }
      if (bt0.status !== 'live') continue;
      // ── a live battle: hand it to the game server and watch it ──
      const res = (serverState.results || []).find((r) => r.id === id);
      if (res) { await settleResult(id, res); cmd.ack.push(id); continue; }
      if (now - bt0.liveAt > RESULT_MS) {
        await withBattle(id, async (bt) => { if (bt.status === 'live') { await refundBoth(bt, 'the game server never reported a result'); } });
        cmd.cancel.push(id);
        continue;
      }
      cmd.battles.push({ id, a: { name: bt0.a.fightName, ip: bt0.a.ip || '', shown: bt0.a.name || '' }, b: { name: bt0.b.fightName, ip: bt0.b.ip || '', shown: bt0.b.name || '' }, stake: bt0.stake, usd: bt0.usd, toWin: bt0.toWin === 2 ? 2 : 1 });
      const files = {};
      for (const s of ['a', 'b']) {
        const v = integrity.get(bt0[s].fightName);
        if (v && v.ok) files[s] = true;
        if (v && v.flag) cmd.flags.push({ battle: id, side: s, what: 'game files outside the installer: ' + v.why });
      }
      cmd.filesOk[id] = files;
      const live = (serverState.battles || []).find((x) => x.id === id);
      if (live) await withBattle(id, async (bt) => {
        bt.phase = live.phase; bt.round = live.round; bt.score = live.score;
        bt.a.here = !!(live.here && live.here.a); bt.b.here = !!(live.here && live.here.b);
        await save(bt);
      });
    }
    // Results the server still lists that are already settled: acknowledge them so they are dropped.
    for (const r of serverState.results || []) if (!cmd.ack.includes(r.id)) { const bt = await load(r.id); if (bt && bt.status !== 'live') cmd.ack.push(r.id); }
    // In-game challenges last, so a refund made above this tick is what the game server hears now.
    if (state) await takeInvites(state.invites, cmd);
    const tmp = path.join(DATA, 'commands.json.tmp');
    fs.writeFileSync(tmp, JSON.stringify(cmd));
    fs.renameSync(tmp, path.join(DATA, 'commands.json'));
  } catch (e) { console.error('[battles] bridge', e && e.message); }
  finally { bridgeBusy = false; }
}

// A challenge one player sent another IN the game and the other accepted, as the game server reports it. Each
// becomes a battle once (ob:gi:<the server's id>); each side gets a one-time key for its stake link, which only the
// game server sees (commands.json, on this box) and sends to that player's game alone. The names and addresses are
// the game server's own, so the fight is between the two players who are in the game.
async function takeInvites(list, cmd) {
  for (const inv of Array.isArray(list) ? list : []) {
    const gid = String((inv && inv.id) || '');
    if (!/^[0-9a-z]{6,24}$/.test(gid) || !inv.a || !inv.b || !inv.a.name || !inv.b.name || inv.a.name === inv.b.name) continue;
    let id = await kvGet('ob:gi:' + gid);
    if (!id) {
      const usd = Math.round(Number(inv.usd) * 100) / 100;
      if (!(usd >= MIN_USD) || usd > MAX_USD) { cmd.invites[gid] = { status: 'cancelled', why: 'The stake must be $' + MIN_USD.toFixed(2) + ' to $' + MAX_USD + '.' }; continue; }
      const price = await solPrice();
      if (!price) continue;                            // try again on the next tick
      id = 'ob-' + crypto.randomBytes(6).toString('hex');
      const side = (x) => ({ addr: '', name: '', gameName: String(x.name).replace(/_[0-9a-f]{6}$/, '').slice(0, 24),
                             fightName: String(x.name), ip: ipv4(String(x.ip || '')), key: crypto.randomBytes(16).toString('hex') });
      const bt = { id, game: gid, usd, stake: Math.floor((usd / price) * 1e9), price, created: Date.now(), status: 'invite',
                   inviteUntil: Date.now() + INVITE_MS, a: side(inv.a), b: side(inv.b), log: [] };
      note(bt, 'challenge in the game: ' + bt.a.gameName + ' vs ' + bt.b.gameName + ' for $' + usd);
      if (!(await kvSetNX('ob:gi:' + gid, id, TTL))) continue;   // another tick made it first
      await save(bt); await kvZadd('ob:idx', Date.now(), id);
    }
    const bt = await load(id);
    if (!bt) continue;
    const link = (s) => SITE + '/games/online-battles?invite=' + bt.id + '&k=' + bt[s].key;
    cmd.invites[gid] = { battle: bt.id, status: bt.status === 'invite' ? 'staking' : bt.status, usd: bt.usd, stake: bt.stake,
                         left: bt.status === 'invite' ? Math.max(0, bt.inviteUntil - Date.now()) : 0,
                         a: { link: link('a'), staked: !!bt.a.funded }, b: { link: link('b'), staked: !!bt.b.funded } };
  }
}

async function refundBoth(bt, why) {
  bt.status = 'settling'; note(bt, why); await save(bt);
  const r = await settleCall({ action: 'ob-settle', battleId: bt.id, a: bt.a.addr, b: bt.b.addr, stake: bt.stake, winner: null },
    'ob-settle:' + bt.id + ':' + bt.a.addr + ':' + bt.b.addr + ':' + bt.stake + ':none');
  bt.paid = r.body; bt.status = r.body.ok ? 'refunded' : (r.body.retry ? 'live' : 'held');
  if (!r.body.ok) note(bt, 'refund did not complete: ' + (r.body.error || r.code));
  await save(bt);
}

// A result from the game server → money. Only the game server writes state.json; the result names a side,
// and the side's wallet comes from OUR record of who staked, never from the game.
async function settleResult(id, res) {
  await withBattle(id, async (bt) => {
    if (bt.status !== 'live') return;
    bt.result = { outcome: res.outcome, winner: res.winner || null, reason: res.reason, score: res.score, flags: res.flags, rounds: (res.rounds || []).length };
    bt.status = 'settling'; await save(bt);
    let body, proof;
    if (res.outcome === 'win' && (res.winner === 'a' || res.winner === 'b')) {
      const w = bt[res.winner].addr;
      body = { action: 'ob-settle', battleId: id, a: bt.a.addr, b: bt.b.addr, stake: bt.stake, winner: w };
      proof = 'ob-settle:' + id + ':' + bt.a.addr + ':' + bt.b.addr + ':' + bt.stake + ':' + w;
    } else if (res.outcome === 'forfeit') {
      body = { action: 'ob-settle', battleId: id, a: bt.a.addr, b: bt.b.addr, stake: bt.stake, outcome: 'forfeit' };
      proof = 'ob-settle:' + id + ':' + bt.a.addr + ':' + bt.b.addr + ':' + bt.stake + ':forfeit';
    } else {
      body = { action: 'ob-settle', battleId: id, a: bt.a.addr, b: bt.b.addr, stake: bt.stake, winner: null };
      proof = 'ob-settle:' + id + ':' + bt.a.addr + ':' + bt.b.addr + ':' + bt.stake + ':none';
    }
    const r = await settleCall(body, proof);
    bt.paid = r.body;
    // retry:true means settle.js proved nothing was sent: try again on the next tick. Anything else that is not
    // ok is HELD for the owner — a payout that may have landed is never sent a second time.
    bt.status = r.body.ok ? 'done' : (r.body.retry ? 'live' : 'held');
    note(bt, r.body.ok ? 'settled: ' + res.outcome : 'payout not completed: ' + (r.body.error || r.code));
    // A fighter the server caught cheating is banned from Online Battles.
    for (const f of res.flags || []) {
      if ((f.side === 'a' || f.side === 'b') && !/outside the fight/.test(f.what || '')) await kvSet('ob:ban:' + bt[f.side].addr, String(f.what || 'cheating'), 365 * 86400).catch(() => {});
    }
    await save(bt);
  });
}
module.exports._internals.bridgeTick = bridgeTick;
module.exports._internals.setServerState = (s) => { serverState = s; };

if (process.env.BATTLES_BRIDGE !== '0' && fs.existsSync(DATA) && GAME_SECRET) {
  setInterval(bridgeTick, 2000).unref();
  console.log('[battles] bridge on: ' + DATA);
}
