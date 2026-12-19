// Tests api/story.js against a temporary grants file and save folder: node scripts/test-story-api.js
const fs = require('fs');
const os = require('os');
const path = require('path');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'story-api-'));
process.env.STORY_GRANTS = path.join(tmp, 'grants.json');
process.env.STORY_SAVES_DIR = path.join(tmp, 'saves');
const handler = require('../api/story');

let passed = 0, failed = 0;
const eq = (a, b, what) => { const ok = JSON.stringify(a) === JSON.stringify(b); ok ? passed++ : failed++; console.log((ok ? 'ok   ' : 'FAIL ') + what + (ok ? '' : `  got ${JSON.stringify(a)} want ${JSON.stringify(b)}`)); };
async function call(body, method = 'POST') {
  let code = 0, out = null;
  const res = { status(c) { code = c; return this; }, json(o) { out = o; return this; } };
  await handler({ method, body }, res);
  return { code, body: out };
}
const later = Math.floor(Date.now() / 1000) + 3600, earlier = Math.floor(Date.now() / 1000) - 5;
const H = 'a'.repeat(32), G = 'b'.repeat(32), OLD = 'c'.repeat(32), OTHER = 'd'.repeat(32);
const pair = 'pair-' + '1'.repeat(32) + '-' + '2'.repeat(32);
fs.writeFileSync(process.env.STORY_GRANTS, JSON.stringify({
  [H]: { save: pair, put: true, role: 'host', until: later },
  [G]: { save: pair, put: false, role: 'guest', until: later },
  [OLD]: { save: pair, put: true, role: 'host', until: earlier },
  [OTHER]: { save: 'pair-' + '3'.repeat(32) + '-' + '4'.repeat(32), put: true, role: 'host', until: later },
}));
const zip = (s) => Buffer.concat([Buffer.from('PK\x03\x04'), Buffer.from(s)]).toString('base64');

(async () => {
  eq((await call({ action: 'get', token: H }, 'GET')).code, 405, 'GET refused');
  eq((await call({ action: 'get', token: 'nope' })).code, 403, 'a made-up key is refused');
  eq((await call({ action: 'get', token: 'e'.repeat(32) })).code, 403, 'a key the server never gave is refused');
  eq((await call({ action: 'get', token: OLD })).code, 403, 'a key past its time is refused');
  eq((await call({ action: 'get', token: H })).body, { ok: true, none: true }, 'a new pair has no save yet (a new story)');
  eq((await call({ action: 'put', token: G, data: zip('x') })).code, 403, 'the guest cannot send a save');
  eq((await call({ action: 'put', token: H, data: Buffer.from('hello').toString('base64') })).code, 400, 'something that is not a zip is refused');
  eq((await call({ action: 'put', token: H, data: zip('x'), sha: 'f'.repeat(64) })).code, 400, 'a damaged upload is refused');
  eq((await call({ action: 'put', token: H, data: Buffer.alloc(3 * 1024 * 1024 + 10, 0x50).toString('base64') })).code, 413, 'a save that is too big is refused');
  eq((await call({ action: 'put', token: H, data: zip('first') })).body.ok, true, 'the host sends the save back');
  const g1 = (await call({ action: 'get', token: G })).body;
  eq(Buffer.from(g1.data, 'base64').toString().slice(4), 'first', 'the guest fetches the same save next time');
  eq((await call({ action: 'get', token: OTHER })).body.none, true, 'another pair does not see it');
  await call({ action: 'put', token: H, data: zip('second') });
  eq(Buffer.from((await call({ action: 'get', token: H })).body.data, 'base64').toString().slice(4), 'second', 'a new upload replaces it');
  const files = fs.readdirSync(process.env.STORY_SAVES_DIR);
  eq(files.filter((f) => f.endsWith('.prev')).length, 1, 'and the one it replaced is kept beside it');
  eq(files.some((f) => f.includes(H) || f.includes('1111')), false, 'file names do not show the players\' keys');
  fs.writeFileSync(process.env.STORY_GRANTS, '{ broken');
  eq((await call({ action: 'get', token: H })).code, 403, 'a half-written grants file refuses instead of crashing');
  console.log(`\n${failed ? 'FAILED' : 'ALL PASS'} ${passed} passed, ${failed} failed`);
  process.exit(failed ? 1 : 0);
})();
