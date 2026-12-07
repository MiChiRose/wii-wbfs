'use strict';
const { saveNote, inspectSave } = require('./saves.cjs');

const fs = require('node:fs/promises');
const { createReadStream } = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { createHash } = require('node:crypto');
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');

const FAT32_LIMIT = 0xffffffff;
const GAME_ID = /^[A-Z0-9]{6}$/;
const WII_MAGIC = 0x5d1c9ea3;
const GAMECUBE_MAGIC = 0xc2339f3d;
const EXTENSIONS = new Set(['.iso', '.wbfs', '.gcm', '.rvz', '.gcz', '.ciso', '.wdf', '.wia', '.wfbs', '.vbfs']);
const exec = promisify(execFile);
const check = signal => signal?.throwIfAborted();
const extension = file => path.extname(file).toLowerCase();
const partNumber = file => Number(extension(file).match(/^\.wbf([1-9][0-9]*)$/)?.[1] ?? 0);
const stem = file => path.basename(file, path.extname(file));
const imageKey = file => path.join(path.dirname(file), stem(file).toLowerCase());

function createWit(executable, signal) {
  function argument(value) {
    if (process.platform !== 'win32' || !path.isAbsolute(value)) return value;
    const portable = value.replaceAll('\\', '/').replace(/^\/\/\?\/UNC\//i, '//').replace(/^\/\/\?\//, '');
    // The POSIX form keeps non-ASCII paths in Cygwin's UTF-8 locale.
    return portable.replace(/^([a-z]):\//i, (_, drive) => '/cygdrive/' + drive.toLowerCase() + '/');
  }
  return async (...args) => {
    check(signal);
    try {
      const parameters = args.map(argument);
      let cwd;
      const output = args.at(-1);
      if (process.platform === 'win32' && path.isAbsolute(output ?? '')) {
        // WIT rewrites some characters on destination paths. Keep the user's folders out of that rewrite.
        if (args[0] === 'COPY') {
          cwd = path.dirname(output);
          parameters[parameters.length - 1] = './' + path.basename(output);
        } else if (args[0] === 'EXTRACT') {
          cwd = output;
          parameters[parameters.length - 1] = './';
        }
      }
      const { stdout, stderr } = await exec(executable, parameters, {
        cwd, signal, shell: false, windowsHide: true, maxBuffer: 2 * 1024 * 1024,
        env: { ...process.env, LC_ALL: 'C.UTF-8', LANG: 'C.UTF-8', TERM: 'dumb',
          ...(process.platform === 'win32' ? { CYGWIN: 'noglob' } : {}) }
      });
      return [stdout, stderr].filter(Boolean).join('\n');
    } catch (error) {
      check(signal);
      if (error.code === 'ENOENT') throw new Error('Не удалось запустить Wiimms ISO Tools. Проверь комплект приложения.');
      const output = [error.stdout, error.stderr].filter(Boolean).join('\n').trim();
      throw new Error(output.split(/\r?\n/).slice(-6).join('\n') || error.message);
    }
  };
}

async function readAt(handle, length, offset = 0) {
  const buffer = Buffer.alloc(length);
  for (let n = 0; n < length;) {
    const result = await handle.read(buffer, n, length - n, offset + n);
    if (!result.bytesRead) throw new Error('Образ заканчивается раньше заголовка или таблицы файлов.');
    n += result.bytesRead;
  }
  return buffer;
}

async function readHeader(file) {
  const handle = await fs.open(file, 'r');
  try {
    let decodedSize;
    if (extension(file) === '.rvz') {
      const prefix = await readAt(handle, 0x58);
      const digest = createHash('sha1').update(prefix.subarray(0, 0x34)).digest();
      if (!prefix.subarray(0, 4).equals(Buffer.from([0x52, 0x56, 0x5a, 1])) ||
          !digest.equals(prefix.subarray(0x34, 0x48)) ||
          prefix.readBigUInt64BE(0x2c) !== BigInt((await handle.stat()).size)) {
        throw new Error('Повреждён или неполон заголовок RVZ.');
      }
      decodedSize = Number(prefix.readBigUInt64BE(0x24));
      if (decodedSize < 0x440 || decodedSize > 8511160320) throw new Error('Недопустимый размер диска в RVZ.');
    }
    const header = await readAt(handle, 96, decodedSize ? 0x58 : 0);
    const id = header.subarray(0, 6).toString('ascii');
    const gameCube = header.readUInt32BE(28) === GAMECUBE_MAGIC;
    if (!GAME_ID.test(id) || (!gameCube && header.readUInt32BE(24) !== WII_MAGIC)) {
      throw new Error('Файл не распознан как образ диска Wii или GameCube.');
    }
    const title = header.subarray(32).toString('utf8').split('\0')[0].trim();
    return { id, title, decodedSize, kind: gameCube ? 'gc' : 'wii', disc: gameCube ? header[6] : 0 };
  } finally {
    await handle.close();
  }
}

async function withISO(image, { nodtool, signal }, use) {
  if (image.ext !== '.rvz') return use(image);
  if (!nodtool) throw new Error('В комплекте приложения отсутствует конвертер RVZ.');
  check(signal);
  const scratch = await fs.mkdtemp(path.join(os.tmpdir(), 'wii-wbfs-rvz-'));
  try {
    const disk = await fs.statfs(scratch);
    if (disk.bavail * disk.bsize < image.decodedSize) throw new Error('Для распаковки RVZ освободи место на диске временных файлов.');
    const file = path.join(scratch, 'game.iso');
    const args = ['convert'];
    if (image.kind === 'wii') args.push('--encrypt');
    await exec(nodtool, [...args, image.file, file], { signal, windowsHide: true, maxBuffer: 8 * 1024 * 1024 });
    const decoded = await readHeader(file);
    if (image.decodedSize !== (await fs.stat(file)).size || decoded.id !== image.id ||
        decoded.kind !== image.kind || decoded.disc !== image.disc) throw new Error('Результат распаковки отличается от заголовка RVZ.');
    return await use({ ...image, file, sizes: [image.decodedSize], ext: '.iso' });
  } finally {
    await fs.rm(scratch, { recursive: true, force: true });
  }
}

async function listFiles(root, signal) {
  const files = [];
  async function visit(folder) {
    for (const entry of await fs.readdir(folder, { withFileTypes: true })) {
      check(signal);
      if (entry.name.startsWith('.') || entry.isSymbolicLink()) continue;
      const item = path.join(folder, entry.name);
      if (entry.isDirectory()) await visit(item);
      if (entry.isFile()) files.push(item);
    }
  }
  await visit(root);
  return files.sort((a, b) => a.localeCompare(b, 'ru', { numeric: true }));
}

async function imageEntries(selection, signal) {
  const selected = await fs.stat(selection);
  const root = selected.isDirectory() ? selection : path.dirname(selection);
  let files;
  if (selected.isDirectory()) {
    files = await listFiles(root, signal);
  } else if (extension(selection) === '.wbfs' || partNumber(selection)) {
    files = (await fs.readdir(root, { withFileTypes: true }))
      .filter(entry => entry.isFile())
      .map(entry => path.join(root, entry.name))
      .filter(file => imageKey(file) === imageKey(selection));
  } else {
    files = [selection];
  }

  const bases = new Set(files.filter(file => extension(file) === '.wbfs').map(imageKey));
  const splits = new Map();
  for (const file of files.filter(partNumber)) {
    const key = imageKey(file);
    if (!splits.has(key)) splits.set(key, []);
    splits.get(key).push(file);
  }
  const images = files.filter(file => EXTENSIONS.has(extension(file)) || (partNumber(file) && !bases.has(imageKey(file))));
  return { root, files, images: images.map(file => ({
    file,
    parts: extension(file) === '.wbfs'
      ? (splits.get(imageKey(file)) ?? []).sort((a, b) => partNumber(a) - partNumber(b)) : []
  })) };
}

async function wbfsSize(entry) {
  if (!entry.parts.every((file, index) => partNumber(file) === index + 1)) {
    throw new Error('В наборе WBFS пропущена часть .wbf1, .wbf2 или следующая по номеру.');
  }
  const handle = await fs.open(entry.file, 'r');
  let header;
  try {
    header = await readAt(handle, 12);
  } finally {
    await handle.close();
  }
  if (header.toString('ascii', 0, 4) !== 'WBFS' || header[8] < 9 || header[8] > 16) {
    throw new Error('Некорректный заголовок WBFS.');
  }
  const expected = header.readUInt32BE(4) * 2 ** header[8];
  const sizes = await Promise.all([entry.file, ...entry.parts].map(async file => (await fs.stat(file)).size));
  if (!expected || sizes.some(size => size <= 0) || sizes.reduce((a, b) => a + b, 0) < expected) {
    throw new Error('Образ WBFS неполный. Проверь загрузку и наличие всех частей.');
  }
  return sizes;
}

async function titleFromWit(wit, file, id) {
  const output = await wit('LIST', '--sections', '--no-header', file);
  const title = output.match(/^name=(.*)$/m)?.[1]?.trim();
  return title || (stem(file).toUpperCase() === id ? path.basename(path.dirname(file)) : stem(file));
}

async function describe(entry, wit) {
  const ext = extension(entry.file);
  if (partNumber(entry.file)) throw new Error('Рядом с частью отсутствует основной файл .wbfs.');
  if (ext === '.wfbs' || ext === '.vbfs') throw new Error('Проверь расширение. Для готового образа Wii используется .wbfs.');
  if (!['.iso', '.gcm', '.wbfs', '.rvz'].includes(ext) || entry.file.toLowerCase().endsWith('.nkit.iso')) {
    return { ...entry, skip: 'Для проверки и подготовки нужен ISO, RVZ, GCM для GameCube или WBFS.' };
  }
  if (ext === '.wbfs') {
    const sizes = await wbfsSize(entry);
    const response = await wit('ID6', entry.file);
    const ids = response.split(/\s+/).filter(value => GAME_ID.test(value));
    if (ids.length !== 1) throw new Error('Не удалось определить код игры в WBFS.');
    return { ...entry, id: ids[0], title: await titleFromWit(wit, entry.file, ids[0]), sizes, kind: 'wii', disc: 0, ext };
  }
  const header = await readHeader(entry.file);
  if (header.kind === 'wii' && ext === '.gcm') throw new Error('Для игр Wii используй ISO или WBFS.');
  if (header.disc > 1) throw new Error('Поддерживаются первый и второй диски GameCube.');
  return { ...entry, ...header, sizes: [(await fs.stat(entry.file)).size], ext };
}

async function verifyGameCube(file, length, signal) {
  const handle = await fs.open(file, 'r');
  try {
    const disc = await readAt(handle, 0x440);
    const dolOffset = disc.readUInt32BE(0x420);
    const fstOffset = disc.readUInt32BE(0x424);
    const fstSize = disc.readUInt32BE(0x428);
    if (dolOffset < 0x440 || dolOffset + 256 > length || fstOffset < 0x440 ||
        fstSize < 12 || fstSize > 32 * 1024 * 1024 || fstOffset + fstSize > length) {
      throw new Error('В образе обрезан загрузочный файл или повреждена таблица файлов.');
    }
    const dol = await readAt(handle, 256, dolOffset);
    let hasCode = false;
    for (let section = 0; section < 18; section++) {
      const offset = dol.readUInt32BE(section * 4);
      const size = dol.readUInt32BE(0x90 + section * 4);
      if (!size) continue;
      if (offset < 256 || dolOffset + offset + size > length) throw new Error('В образе отсутствует часть загрузочного файла.');
      hasCode ||= section < 7;
    }
    if (!hasCode) throw new Error('В загрузочном файле GameCube нет исполняемого кода.');
    const fst = await readAt(handle, fstSize, fstOffset);
    const count = fst.readUInt32BE(8);
    if (fst[0] !== 1 || fst.readUInt32BE(4) || count < 1 || count * 12 > fst.length) {
      throw new Error('Корневая запись GameCube повреждена.');
    }
    const directories = [{ index: 0, end: count }];
    const lastTerminator = fst.lastIndexOf(0);
    for (let item = 1; item < count; item++) {
      if (item % 256 === 0) check(signal);
      const base = item * 12;
      const kind = fst[base];
      const name = count * 12 + (fst.readUInt32BE(base) & 0x00ffffff);
      const offset = fst.readUInt32BE(base + 4);
      const end = fst.readUInt32BE(base + 8);
      if (name >= lastTerminator) throw new Error('В таблице GameCube повреждено имя файла.');
      while (item >= directories.at(-1).end) directories.pop();
      const parent = directories.at(-1);
      if (kind === 1) {
        if (offset !== parent.index || end <= item || end > parent.end) throw new Error('Повреждена структура папок GameCube.');
        directories.push({ index: item, end });
      } else if (kind || (end && offset + end > length)) {
        throw new Error('Файл из таблицы GameCube выходит за пределы образа.');
      }
    }
  } finally {
    await handle.close();
  }

  let bytes = 0;
  for await (const chunk of createReadStream(file, { signal, highWaterMark: 4 * 1024 * 1024 })) bytes += chunk.length;
  if (bytes !== length) throw new Error('Не удалось прочитать образ GameCube целиком.');
}

async function verify(image, wit, signal) {
  check(signal);
  if (image.kind === 'gc') {
    await verifyGameCube(image.file, image.sizes[0], signal);
    return 'GameCube · Структура диска в порядке. Файл прочитан целиком.';
  }
  const answer = await wit('VERIFY', '--psel', 'DATA', '--limit', '3', image.file);
  if (!/^\+OK[^\r\n]*\bDATA\b/m.test(answer)) throw new Error('Целостность игрового раздела DATA не подтверждена.');
  return 'Wii · Контрольные суммы игрового раздела совпали.';
}

async function diagnose(selection, wit, context = {}) {
  const { progress = () => {}, signal } = context;
  const { root, files, images } = await imageEntries(selection, signal);
  if (extension(selection) === '.raw' || path.basename(selection).toLowerCase() === 'saves') {
    const raw = files.filter(file => extension(file) === '.raw');
    const results = [];
    for (const file of raw) {
      check(signal);
      const name = path.relative(root, file);
      progress(results.length, raw.length, name);
      try { results.push({ title: name, file: name, status: 'ok', text: await inspectSave(file), notes: [] }); }
      catch (error) { results.push({ title: name, file: name, status: 'error', text: error.message, notes: [] }); }
    }
    if (results.length) return results;
    if (!images.length) throw new Error('В папке нет виртуальных карт памяти (.raw).');
  }
  if (!images.length) throw new Error('Здесь нет образов Wii или GameCube.');
  const findings = [];
  for (const [index, entry] of images.entries()) {
    check(signal);
    const file = path.relative(root, entry.file);
    progress(index, images.length, `Проверяю ${file}`);
    try {
      const image = await describe(entry, wit);
      if (image.skip) {
        findings.push({ title: stem(file), file, status: 'skipped', text: image.skip, notes: [] });
        continue;
      }
      const notes = [];
      if ('EJK'.includes(image.id[3])) notes.push('Регион NTSC. На европейской Wii может потребоваться настройка видеорежима.');
      if (/^(SOU|RZT|SP2)/.test(image.id)) notes.push('Для игры нужен Wii MotionPlus или Wii Remote Plus.');
      if (image.sizes.some(size => size > FAT32_LIMIT)) notes.push('Образ превышает предел размера файла FAT32.');
      const text = await withISO(image, context, decoded => verify(decoded, wit, signal));
      if (image.kind === 'gc') {
        const note = await saveNote(image);
        if (note) notes.push(note);
      }
      findings.push({ title: image.title || image.id, file, status: 'ok', text, notes });
    } catch (error) {
      check(signal);
      findings.push({ title: stem(file), file, status: 'error', text: error.message, notes: [] });
    }
  }
  progress(images.length, images.length, 'Проверка завершена');
  return findings;
}

module.exports = { FAT32_LIMIT, check, createWit, describe, diagnose, extension, imageEntries, partNumber, stem, verify, withISO };
