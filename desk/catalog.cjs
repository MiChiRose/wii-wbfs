'use strict';
const fs = require('node:fs/promises');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { imageEntries, describe, partNumber } = require('./core.cjs')('images');
const { stat, safe, hash } = require('./disk.cjs');

const tileDir = (role) => 'wad/Wii Game Tiles' + (role === 'usb' ? ' USB' : '');
const marker = '.wii-wbfs-device';
async function entries(root, rel) {
  const dir = await safe(root, rel, true);
  return (await stat(dir)) ? fs.readdir(dir, { withFileTypes: true }) : [];
}
async function online(device) {
  if (!device) return false;
  try {
    if (device.role === 'library') return (await fs.realpath(device.root)) === device.root;
    const file = await safe(device.root, marker);
    if ((await stat(file))?.size > 64) return false;
    return (await fs.readFile(file, 'utf8')).trim() === device.uuid;
  } catch {
    return false;
  }
}
async function scan(device, ctx) {
  if (!(await online(device))) throw Error('Подключи накопитель ' + device.name);
  const games = [],
    wads = [],
    issues = [];
  for (const role of ['sd', 'usb']) {
    const dir = tileDir(role);
    for (const f of await entries(device.root, dir)) {
      const id = f.name.match(/ \[([A-Z0-9]{6})\]\.wad$/i)?.[1]?.toUpperCase();
      if (id && f.isFile()) wads.push({ id, role, rel: dir + '/' + f.name });
    }
  }
  for (const top of ['games', 'wbfs']) {
    for (const folder of await entries(device.root, top)) {
      if (!folder.isDirectory() || folder.name.startsWith('.')) continue;
      const rel = top + '/' + folder.name;
      const dir = await safe(device.root, rel, true);
      ctx.signal?.throwIfAborted();
      try {
        const { images } = await imageEntries(dir, ctx.signal);
        const files = [];
        let base;
        for (const entry of images) {
          const name = path.basename(entry.file);
          if (path.dirname(entry.file) !== dir) continue;
          if (
            top === 'games'
              ? !/^(game|disc2)\.iso$/i.test(name)
              : !/\.wbfs$/i.test(name) && !partNumber(name)
          )
            continue;
          const g = await describe(entry, ctx.wit);
          if (
            g.skip ||
            (top === 'games') !== (g.kind === 'gc') ||
            (g.kind === 'gc' && g.disc !== (/^disc2/i.test(name) ? 1 : 0))
          )
            throw Error('Проверь тип или номер диска.');
          if (files.some((f) => f.id !== g.id) || (g.disc === 0 && base))
            throw Error('В папке несколько игр.');
          if (!g.disc) base = g;
          for (const [i, part] of [g.file, ...g.parts].entries()) {
            const partRel = rel + '/' + path.basename(part);
            await safe(device.root, partRel);
            files.push({ rel: partRel, size: g.sizes[i], id: g.id });
          }
        }
        if (!base) {
          if (files.length) throw Error('Отсутствует первый диск.');
          continue;
        }
        files.sort((a, b) =>
          top === 'games' ? Number(/disc2\.iso$/i.test(a.rel)) - Number(/disc2\.iso$/i.test(b.rel)) : 0,
        );
        const key = createHash('sha256')
          .update(device.uuid + '\0' + rel + '\0' + base.id)
          .digest('hex');
        games.push({
          key,
          device: device.uuid,
          id: base.id,
          kind: base.kind,
          title: base.title || folder.name,
          rel,
          files,
          bytes: files.reduce((n, f) => n + f.size, 0),
          save: (await stat(await safe(device.root, 'saves/' + base.id.slice(0, 4) + '.raw'))) !== null,
        });
      } catch (e) {
        ctx.signal?.throwIfAborted();
        issues.push(rel + ' — ' + e.message);
      }
    }
  }
  const hasSaves = (await entries(device.root, 'saves')).some(
    (f) => f.isFile() && /\.raw$/i.test(f.name),
  );
  Object.assign(device, { games, wads, issues, hasSaves, seen: Date.now() });
}
async function manifest(device, game, signal) {
  const result = [];
  for (const f of game.files) {
    const src = await safe(device.root, f.rel);
    if ((await fs.stat(src)).size !== f.size) throw Error('Размер образа изменился. Обнови каталог.');
    result.push({ ...f, sha: await hash(src, signal) });
  }
  return result;
}
module.exports = { entries, scan, online, manifest, tileDir, marker };
