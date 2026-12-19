// Co-op story saves (/pac/api/story). Nothing to do with money.
//
// The VI-MP server's vimp-story resource starts a co-op story and writes, for each of the two players, a one-off
// key into its data/grants.json: which save the key may fetch, whether it may send one back (only the host), and
// until when. The player's launcher (story-coop.ps1) calls this with that key:
//   { action: 'get', token }              → { ok, none: true } or { ok, data: <zip, base64>, sha, at }
//   { action: 'put', token, data, sha }   → { ok }   (the host, after the session: the save as it now stands)
// A save is a zip of the game's save slots, kept as one file per save under STORY_SAVES_DIR; the one it replaces
// is kept beside it (.prev), so one bad upload never loses a story.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const GRANTS = process.env.STORY_GRANTS || '/opt/vimp-server/server/resources/vimp-story/data/grants.json';
const DIR = process.env.STORY_SAVES_DIR || '/var/lib/snakepot/story-saves';
const MAX_BYTES = 3 * 1024 * 1024;          // a whole story save is ~1.5 MB; the body limit is 4.5 MB of base64

const sha256 = (b) => crypto.createHash('sha256').update(b).digest('hex');

function grantFor(token) {
  if (typeof token !== 'string' || !/^[0-9a-f]{32}$/.test(token)) return null;
  let all;
  try { all = JSON.parse(fs.readFileSync(GRANTS, 'utf8')); } catch { return null; }
  const g = all && typeof all === 'object' && !Array.isArray(all) ? all[token] : null;
  if (!g || typeof g.save !== 'string' || !/^(pair|solo)-[0-9a-f-]{20,140}$/.test(g.save)) return null;
  if (!(Number(g.until) * 1000 > Date.now())) return null;
  return g;
}

module.exports = async function handler(req, res) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'POST only' });
  const b = req.body || {};
  const g = grantFor(b.token);
  if (!g) return res.status(403).json({ error: 'This story invite has run out. Invite again from the phone.' });
  const file = path.join(DIR, sha256('story-save ' + g.save) + '.zip');

  if (b.action === 'get') {
    let buf;
    try { buf = fs.readFileSync(file); } catch { return res.status(200).json({ ok: true, none: true }); }
    return res.status(200).json({ ok: true, data: buf.toString('base64'), sha: sha256(buf), at: Math.floor(fs.statSync(file).mtimeMs / 1000) });
  }

  if (b.action === 'put') {
    if (!g.put) return res.status(403).json({ error: 'Only the host sends the story save back.' });
    const buf = Buffer.from(typeof b.data === 'string' ? b.data : '', 'base64');
    if (!buf.length || buf.length > MAX_BYTES) return res.status(413).json({ error: 'That save is empty or too big.' });
    if (buf[0] !== 0x50 || buf[1] !== 0x4b) return res.status(400).json({ error: 'That is not a save archive.' });
    if (b.sha && b.sha !== sha256(buf)) return res.status(400).json({ error: 'The save arrived damaged: send it again.' });
    fs.mkdirSync(DIR, { recursive: true });
    const tmp = file + '.' + crypto.randomBytes(4).toString('hex') + '.tmp';
    fs.writeFileSync(tmp, buf);
    if (fs.existsSync(file)) fs.copyFileSync(file, file + '.prev');
    fs.renameSync(tmp, file);
    return res.status(200).json({ ok: true, sha: sha256(buf) });
  }

  return res.status(400).json({ error: 'Unknown action.' });
};
