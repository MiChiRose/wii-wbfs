'use strict';
const fs = require('node:fs/promises');
const { createReadStream } = require('node:fs');
const { createHash, randomBytes, randomUUID } = require('node:crypto');
const path = require('node:path');
const { pipeline } = require('node:stream/promises');
const { createWriteStream } = require('node:fs');

async function stat(file) {
  try {
    return await fs.lstat(file);
  } catch (e) {
    if (e.code !== 'ENOENT') throw e;
    return null;
  }
}
async function safe(root, relative, directory = false) {
  const parts = relative.split(/[\\/]/);
  if (parts.some((p) => !p || p === '.' || p === '..' || /[:\0]/.test(p)))
    throw Error('Некорректный путь.');
  let file = root;
  for (const [i, part] of parts.entries()) {
    file = path.join(file, part);
    const s = await stat(file);
    if (s && (s.isSymbolicLink() || (directory || i < parts.length - 1 ? !s.isDirectory() : !s.isFile())))
      throw Error('Проверь тип файла: ' + part);
  }
  return file;
}
async function hash(file, signal) {
  const h = createHash('sha256');
  for await (const buf of createReadStream(file, { signal, highWaterMark: 1024 * 1024 })) h.update(buf);
  return h.digest('hex');
}
async function space(root) {
  const s = await fs.statfs(root);
  return { free: s.bavail * s.bsize, total: s.blocks * s.bsize, used: (s.blocks - s.bfree) * s.bsize };
}
async function json(file, data) {
  const tmp = file + '.' + randomUUID();
  try {
    await fs.writeFile(tmp, JSON.stringify(data), { flag: 'wx', flush: true, mode: 0o600 });
    await fs.rename(tmp, file);
  } finally {
    await fs.rm(tmp, { force: true });
  }
}
async function verifiedCopy(src, root, rel, expected, signal, replace = false) {
  const dest = await safe(root, rel);
  if (await stat(dest)) {
    if ((await hash(dest, signal)) === expected) return false;
    if (!replace) throw Error('В месте назначения другая версия: ' + rel);
  }
  await fs.mkdir(path.dirname(dest), { recursive: true });
  const tmp = path.join(path.dirname(dest), '.wii-copy-' + randomUUID());
  try {
    signal?.throwIfAborted();
    await pipeline(createReadStream(src), createWriteStream(tmp, { flags: 'wx' }), { signal });
    const handle = await fs.open(tmp, 'r+');
    try {
      await handle.sync();
    } finally {
      await handle.close();
    }
    if ((await hash(tmp, signal)) !== expected) throw Error('Проверка записи не прошла: ' + rel);
    if (!replace && (await stat(dest))) throw Error('Файл появился во время переноса: ' + rel);
    await fs.rename(tmp, dest);
    return true;
  } finally {
    await fs.rm(tmp, { force: true });
  }
}
async function probe(root, requested, signal, progress, reserve = 64 * 1024 ** 2) {
  const initial = await space(root);
  const limit = Math.min(requested, initial.free - reserve);
  if (!(limit > 0)) throw Error('Недостаточно свободного места для теста.');
  const dir = await fs.mkdtemp(path.join(root, '.wii-capacity-'));
  const files = [];
  let written = 0,
    read = 0,
    writeMs = 0,
    readMs = 0;
  const start = Date.now();
  try {
    while (written < limit) {
      const file = path.join(dir, String(files.length));
      const h = createHash('sha256');
      const handle = await fs.open(file, 'wx');
      try {
        const end = Math.min(limit, written + 64 * 1024 ** 2);
        while (written < end) {
          signal?.throwIfAborted();
          const buf = randomBytes(Math.min(1024 ** 2, end - written));
          await handle.writeFile(buf);
          h.update(buf);
          written += buf.length;
        }
        await handle.sync();
      } finally {
        await handle.close();
      }
      files.push({ file, digest: h.digest('hex'), end: written });
      progress('Записано ' + Math.round(written / 1048576) + ' МиБ');
    }
    writeMs = Date.now() - start;
    const t = Date.now();
    for (const entry of files) {
      if ((await hash(entry.file, signal)) !== entry.digest)
        throw Error('Данные отличаются начиная с блока по смещению ' + read + ' байт.');
      read = entry.end;
      progress('Прочитано ' + Math.round(read / 1048576) + ' МиБ');
    }
    readMs = Date.now() - t;
    return { written, read, writeMs, readMs, used: initial.used, free: initial.free };
  } catch (e) {
    throw Error(e.message + ' Записано ' + written + ' байт, подтверждено ' + read + ' байт.');
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
}
module.exports = { stat, safe, hash, space, json, verifiedCopy, probe };
