'use strict';
const fs = require('node:fs/promises');
const path = require('node:path');
const os = require('node:os');
const { createHash } = require('node:crypto');
const { promisify } = require('node:util');
const execFile = promisify(require('node:child_process').execFile);
const { entries } = require('./catalog.cjs');
const { safe, space } = require('./disk.cjs');
const { createWit, diagnose, partNumber } = require('./core.cjs')('images');
const { loadEngine } = require('./core.cjs')('tiles');
const { discArt } = require('./core.cjs')('gamecube-banner');
const { texture } = require('./preview.cjs');

const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex');
const stale = () => new Error('Карта или образ изменились. Обнови список игр.');
async function volumeToken(root) {
  const s = await fs.lstat(root);
  if (!s.isDirectory() || s.isSymbolicLink()) throw stale();
  return digest([root, s.dev, s.ino, s.birthtimeMs]);
}
async function gcID(file) {
  const h = await fs.open(file, 'r');
  try {
    const b = Buffer.alloc(32);
    const { bytesRead } = await h.read(b, 0, 32, 0);
    if (bytesRead === 32 && b.readUInt32BE(28) === 0xc2339f3d) return b.toString('ascii', 0, 6);
  } finally {
    await h.close();
  }
}
async function groupRows(root, folder, kind, token) {
  const groups = new Map();
  for (const entry of await entries(root, folder)) {
    if (entry.name.startsWith('.') || !entry.isFile()) continue;
    const name = entry.name;
    if (kind === 'gc' ? !/^(game|disc2)\.iso$/i.test(name) : !/\.wbfs$/i.test(name) && !partNumber(name))
      continue;
    const stem = path.parse(name).name;
    const key = kind === 'gc' ? folder : stem.toUpperCase();
    if (!groups.has(key)) groups.set(key, []);
    const rel = folder + '/' + name;
    const file = await safe(root, rel);
    const s = await fs.lstat(file);
    groups.get(key).push({ rel, size: s.size, ino: s.ino, mtime: s.mtimeMs });
  }
  const rows = [];
  for (const group of groups.values()) {
    group.sort((a, b) => a.rel.localeCompare(b.rel, 'en', { numeric: true }));
    const primary = group.find((f) => /(?:\/game\.iso|\.wbfs)$/i.test(f.rel)) || group[0];
    const label =
      folder === 'wbfs' || groups.size > 1 ? path.parse(primary.rel).name : path.posix.basename(folder);
    const suffix = label.match(/\[([A-Z0-9]{6})\]$/i);
    let code = suffix?.[1] || path.parse(primary.rel).name;
    if (kind === 'gc') {
      const ids = await Promise.all(group.map((f) => gcID(path.join(root, f.rel))));
      if (new Set(ids.filter(Boolean)).size > 1)
        throw Error('В одной папке обнаружены диски разных игр: ' + label);
      code = ids.find(Boolean) || code;
    }
    code = /^[A-Z0-9]{6}$/i.test(code) ? code.toUpperCase() : '';
    const title = label.replace(/\s*\[[A-Z0-9]{6}\]$/i, '').trim() || code || label;
    rows.push({
      key: digest([token, group]),
      folder,
      kind,
      code,
      title,
      primary: primary.rel,
      bytes: group.reduce((n, f) => n + f.size, 0),
      group,
    });
  }
  return rows;
}
async function list(root) {
  const token = await volumeToken(root);
  const games = [],
    issues = [];
  async function add(folder, kind) {
    try {
      games.push(...(await groupRows(root, folder, kind, token)));
    } catch (e) {
      issues.push(folder + ' — ' + e.message);
    }
  }
  for (const top of ['games', 'wbfs']) {
    if (top === 'wbfs') await add(top, 'wii');
    for (const folder of await entries(root, top)) {
      if (folder.isDirectory() && !folder.name.startsWith('.'))
        await add(top + '/' + folder.name, top === 'games' ? 'gc' : 'wii');
    }
  }
  if ((await volumeToken(root)) !== token) throw stale();
  games.sort((a, b) => a.title.localeCompare(b.title, 'ru', { numeric: true }));
  return {
    token,
    games: games.map(({ group, primary, ...g }) => ({
      ...g, images: group.map(f => f.rel).filter(rel => /\.(iso|wbfs)$/i.test(rel)),
    })),
    issues,
    free: (await space(root)).free,
  };
}
async function selected(root, arg) {
  if (
    !/^(?:wbfs(?:\/[^/\\]+)?|games\/[^/\\]+)$/.test(arg.folder) ||
    (await volumeToken(root)) !== arg.token
  )
    throw stale();
  const games = await groupRows(
    root,
    arg.folder,
    arg.folder.startsWith('games/') ? 'gc' : 'wii',
    arg.token,
  );
  const game = games.find((g) => g.key === arg.key);
  if (!game) throw stale();
  return game;
}
async function preview(file, game, env, signal) {
  const tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'wii-card-icon-'));
  try {
    await createWit(env.wit, signal)(
      'EXTRACT',
      '--esc=',
      '--psel',
      'DATA',
      '--flat',
      '--files',
      '+/files/opening.bnr',
      file,
      tmp,
    );
    const bnr = path.join(tmp, 'opening.bnr');
    if ((await fs.stat(bnr)).size > 16 * 1024 * 1024) return null;
    const data = await fs.readFile(bnr);
    if (game.kind === 'gc') {
      const art = discArt(data);
      if (!art) return null;
      const rgba = Buffer.alloc(96 * 32 * 4, 255);
      for (let i = 0; i < 96 * 32; i++) art.pixels.copy(rgba, i * 4, i * 3, i * 3 + 3);
      return { w: 96, h: 32, data: rgba.toString('base64') };
    }
    const { sandbox } = loadEngine(await fs.readFile(path.join(env.tiles, 'tile-engine.js'), 'utf8'));
    const layers = sandbox.artwork(data.toString('base64'))[0];
    const rank = (name) => (/(?:black|white|mask|shadow|back|bg|wii_icon)/i.test(name) ? 0 : 1);
    for (const p of layers.sort((a, b) => rank(b.name) - rank(a.name))) {
      const t = texture(Buffer.from(p.data, 'base64'));
      if (t && t.w > 1 && t.h > 1) return t;
    }
    return null;
  } finally {
    await fs.rm(tmp, { recursive: true, force: true });
  }
}
async function cardAction(env, action, root, arg = {}, signal) {
  if (action === 'list') return list(root);
  const game = await selected(root, arg);
  const first = await safe(root, game.primary);
  if (action === 'preview') return preview(first, game, env, signal);
  if (action === 'check') {
    const wit = createWit(env.wit, signal);
    const checks = [];
    for (const f of game.kind === 'gc' ? game.group : [{ rel: game.primary }])
      checks.push(...(await diagnose(await safe(root, f.rel), wit, { signal })));
    return {
      text: checks
        .map((c) => c.file + ' · ' + c.text + (c.notes.length ? '\n' + c.notes.join('\n') : ''))
        .join('\n'),
    };
  }
  if (action !== 'remove') throw Error('Неизвестное действие.');
  // Never recurse. Unrelated files, save cards and channel packages stay in place.
  for (const part of [...game.group].sort(
    (a, b) => Number(a.rel === game.primary) - Number(b.rel === game.primary),
  )) {
    if ((await volumeToken(root)) !== arg.token) throw stale();
    const file = await safe(root, part.rel);
    const s = await fs.lstat(file);
    if (s.ino !== part.ino || s.size !== part.size || s.mtimeMs !== part.mtime) throw stale();
    try {
      await fs.unlink(file);
    } catch (e) {
      if (e.code !== 'EPERM') throw e;
      if (process.platform === 'darwin') await execFile('/usr/bin/chflags', ['nouchg', file]);
      else if (process.platform === 'win32') await fs.chmod(file, 0o666);
      else throw e;
      await fs.unlink(file);
    }
    const sidecar = path.join(path.dirname(file), '._' + path.basename(file));
    if ((await fs.lstat(sidecar).catch(() => null))?.isFile()) await fs.unlink(sidecar);
  }
  if (game.folder !== 'wbfs') {
    const dir = await safe(root, game.folder, true);
    try {
      await fs.rmdir(dir);
    } catch (e) {
      if (!['ENOTEMPTY', 'EEXIST'].includes(e.code)) throw e;
    }
  }
  return { text: game.title + ' — образ удалён.' };
}
module.exports = { cardAction };
if (require.main === module) {
  const [action, root, options, wit, tiles] = process.argv.slice(2);
  const controller = new AbortController();
  process.on('SIGTERM', () => controller.abort());
  cardAction({ wit, tiles }, action, root, JSON.parse(options), controller.signal)
    .then((result) => process.stdout.write(JSON.stringify(result)))
    .catch((error) => {
      process.stderr.write(error.message);
      process.exitCode = 1;
    });
}
