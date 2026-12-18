'use strict';
/*
 * ONE DEPOSIT TRANSACTION PAYS FOR ONE THING, IN ONE GAME. (2026-12-18)
 *
 * Every paid action in this codebase proves a payment the same way: "this wallet's transaction moved at
 * least X into escrow". Nothing about that check says WHAT the payment was for, so each game kept its own
 * list of spent transactions — and some kept none:
 *
 *   blackjack (bj-deposit)  keyed per hand+wallet only: one ante transaction registered for hand 1, then
 *                           hand 2, then hand 3 … each adding its stake to a pot and to the liability.
 *   coinflip (cf-deposit)   the same, per flip+wallet.
 *   kart / wagers / snake   their own lists (karttx:, wgtx:, join's 24h key), blind to each other, and the
 *                           snake list expires after 24h, so an old deposit could be presented again.
 *
 * Measured on the real settle.js with only the network faked: ONE payment registered as blackjack hand 1,
 * hand 2 and an Online Battle stake — three times the money in liability for one transfer.
 *
 * So every deposit path now claims the transaction here first, under one key for the whole platform,
 * naming what it paid for. The same owner asking again (a retry, a lost response) is fine; anyone or
 * anything else is refused. Together with the age limit in the verifiers (a deposit must be recent),
 * a transaction can never be spent twice: not inside one game, not across games, not after a key expires.
 */
const { kvGet, kvSetNX, kvDel } = require('./kv');

const TTL = 30 * 86400;                  // far longer than MAX_DEPOSIT_AGE_SEC, so a claim always outlives the window
const MAX_DEPOSIT_AGE_SEC = 6 * 3600;    // verifiers refuse a deposit transaction older than this

// { ok: true } — this transaction is now (or already was) spent on `owner`.
// { ok: false, owner } — it already paid for something else.
async function claimDepositTx(sig, owner) {
  sig = String(sig || ''); owner = String(owner || '');
  if (!sig || !owner) return { ok: false, owner: null };
  if (await kvSetNX('deptx:' + sig, owner, TTL)) return { ok: true, fresh: true };
  const cur = await kvGet('deptx:' + sig);
  if (cur === owner) return { ok: true, fresh: false };
  // A key that vanished between the two calls: try once more.
  if (cur === null && await kvSetNX('deptx:' + sig, owner, TTL)) return { ok: true, fresh: true };
  return { ok: false, owner: cur };
}
// Give the transaction back — ONLY when verification proved it was not a valid deposit (nothing was credited).
async function releaseDepositTx(sig, owner) {
  if ((await kvGet('deptx:' + sig).catch(() => null)) === String(owner)) await kvDel('deptx:' + sig).catch(() => {});
}
// For verifiers: true when the transaction's block time is too old to be a fresh payment.
function depositTooOld(tx) {
  const bt = tx && Number(tx.blockTime);
  return !!bt && (Date.now() / 1000 - bt) > MAX_DEPOSIT_AGE_SEC;
}

module.exports = { claimDepositTx, releaseDepositTx, depositTooOld, MAX_DEPOSIT_AGE_SEC };
