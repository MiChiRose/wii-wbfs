'use strict';

const fs = require('node:fs/promises');
const { createReadStream, createWriteStream, constants } = require('node:fs');
const { createHash } = require('node:crypto');
const { pipeline } = require('node:stream/promises');
const path = require('node:path');
const { FAT32_LIMIT, check, describe, diagnose, extension, imageEntries, partNumber, stem, verify, withISO } = require('./images.cjs');

const { shortcutIdentity } = require('./tiles.cjs');
const tileFolders = new Map([['sd', 'Wii Game Tiles'], ['usb', 'Wii Game Tiles USB'], ['cfg-sd', 'CFG SD'], ['cfg-usb', 'CFG USB']]);
const tileFolder = storage => tileFolders.get(storage);
const MODES = new Set(['prepare', 'tiles', 'transfer', 'sync', 'doctor']);
const TILE_RESERVE = 18 * 1024 * 1024;
const idSuffix = / \[([A-Z0-9]{6})\]$/i;
const gameKey = game => `${game.kind}:${game.id}`;
const total = entries => entries.reduce((sum, entry) => sum + entry, 0);
const within = (child, parent) => {
  const relative = path.relative(parent, child);
  return relative === '' || (!relative.startsWith(`..${path.sep}`) && relative !== '..' && !path.isAbsolute(relative));
};

async function statItem(file) {
  try {
    return await fs.lstat(file);
  } catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
}

async function inspectPath(root, relative, directory = false) {
  const target = path.resolve(root, relative);
  if (target === root || !within(target, root)) throw new Error('Файл выходит за пределы выбранной папки.');
  const parts = path.relative(root, target).split(path.sep);
  let candidate = root;
  for (const [index, part] of parts.entries()) {
    candidate = path.join(candidate, part);
    const entry = await statItem(candidate);
    if (!entry) continue;
    const expectedFolder = index < parts.length - 1 || directory;
    if (entry.isSymbolicLink() || (expectedFolder ? !entry.isDirectory() : !entry.isFile())) {
      throw new Error(`На месте «${relative}» уже есть несовместимый файл, папка или ссылка.`);
    }
  }
  return target;
}

function cleanTitle(value, id) {
  let name = value.replace(/[:/\\<>|"?*\u0000-\u001f]/g, ' ').replace(idSuffix, '').trim().replace(/[. ]+$/, '');
  if (/^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)/i.test(name)) name = `_${name}`;
  name = [...name].slice(0, 76).join('');
  return name || id;
}

function tileName(title) {
  let value = (title || 'Wii').trim();
  if (value === value.toUpperCase() && /\s/.test(value)) {
    value = value.toLowerCase().replace(/(^|\s)\p{L}/gu, letter => letter.toUpperCase());
  }
  return value.slice(0, 41);
}

async function outputNames(source, parent) {
  const name = [...path.basename(source)].slice(0, 92).join('') + ' WBFS';
  const original = path.join(parent, name);
  let next = original;
  for (let i = 2; await statItem(next); i++) next = path.join(parent, `${name} ${i}`);
  return { original, next };
}

async function catalog(root, wit, signal, readyOnly = false, storage = 'sd') {
  const { files, images } = await imageEntries(root, signal);
  const collection = new Map();
  const wads = new Map();
  for (const file of files) {
    const relative = path.relative(root, file);
    const pieces = relative.split(path.sep);
    if (pieces.length === 3 && pieces[0].toLowerCase() === 'wad' &&
        pieces[1].toLowerCase() === tileFolder(storage).toLowerCase() && extension(file) === '.wad') {
      const id = stem(file).match(idSuffix)?.[1].toUpperCase();
      if (wads.has(id)) throw new Error('Найдено несколько плиток с кодом ' + id);
      if (id) wads.set(id, { file, relative: path.join(pieces[0], pieces[1], pieces[2]), size: (await fs.stat(file)).size });
    }
  }
  for (const entry of images) {
    check(signal);
    const relative = path.relative(root, entry.file);
    const pieces = relative.split(path.sep);
    if (readyOnly && (pieces.length !== 3 || !['wbfs', 'games'].includes(pieces[0].toLowerCase()))) continue;
    let image;
    try {
      image = await describe(entry, wit);
    } catch (error) {
      check(signal);
      throw new Error(`«${relative}»\n${error.message}`);
    }
    if (image.skip) continue;
    const supportedReady = image.kind === 'wii' ? image.ext === '.wbfs' && pieces[0].toLowerCase() === 'wbfs'
      : image.ext === '.iso' && pieces[0].toLowerCase() === 'games';
    if (readyOnly && !supportedReady) continue;
    image.folder = supportedReady && pieces.length === 3 ? pieces[1] : null;
    image.title = cleanTitle(image.title || stem(image.file), image.id);
    const key = gameKey(image);
    if (!collection.has(key)) collection.set(key, { ...image, discs: new Map() });
    const game = collection.get(key);
    const old = game.discs.get(image.disc);
    if (old?.ext === '.wbfs' && image.ext === '.iso') continue;
    if (old && !(old.ext === '.iso' && image.ext === '.wbfs')) {
      throw new Error(`Найдено несколько образов с кодом ${image.id} для одного диска.`);
    }
    game.discs.set(image.disc, image);
  }
  for (const game of collection.values()) {
    const primary = game.discs.get(0);
    if (primary) Object.assign(game, { folder: primary.folder, title: primary.title });
  }
  return { collection, wads };
}

async function estimate(image, wit, context) {
  if (image.ext === '.rvz') {
    if (image.kind === 'gc') return image.decodedSize;
    return withISO(image, context, decoded => estimate(decoded, wit, context));
  }
  if (image.kind === 'wii' && image.ext === '.iso') {
    const output = await wit('ISOSIZE', '-ll', '--no-header', '--unit', 'BYTES', image.file);
    for (const line of output.split(/\r?\n/)) {
      const columns = line.trim().split(/\s+/);
      const size = Number(columns[2]);
      if (columns.length >= 5 && Number.isFinite(size) && size > 0) return size;
    }
  }
  return total(image.sizes);
}

function imagePath(game, disc, extensionOverride = false) {
  if (game.kind === 'gc') return path.join('games', game.folder, disc === 0 ? 'game.iso' : 'disc2.iso');
  const installed = game.discs.get(disc);
  const name = !extensionOverride && installed?.folder ? path.basename(installed.file) : `${game.id}.wbfs`;
  return path.join('wbfs', game.folder, name);
}

async function equalFiles(source, destination, signal) {
  const first = await fs.stat(source);
  const second = await statItem(destination);
  if (first.size !== second?.size || !second?.isFile()) return false;
  const digest = async file => {
    const hasher = createHash('sha256');
    for await (const chunk of createReadStream(file, { signal })) hasher.update(chunk);
    return hasher.digest('hex');
  };
  return (await digest(source)) === (await digest(destination));
}

async function copyFile(source, target, signal) {
  await fs.mkdir(path.dirname(target), { recursive: true });
  await pipeline(createReadStream(source), createWriteStream(target, { flags: 'wx' }), { signal });
}

async function materialize(job, staging, wit, signal) {
  const out = path.join(staging, job.relative);
  await fs.mkdir(path.dirname(out), { recursive: true });
  if (job.image.kind === 'wii' && (job.image.ext === '.iso' ||
      job.image.sizes.some(size => size > FAT32_LIMIT))) {
    const folder = await fs.mkdtemp(path.join(path.dirname(out), '.convert-'));
    try {
      const working = path.join(folder, `${job.image.id}.wbfs`);
      await wit('COPY', '--wbfs', '--esc=', '--split-size', '4000M', job.image.file, working);
      const { images } = await imageEntries(working, signal);
      if (!images.length) throw new Error('Конвертер не создал файл WBFS.');
      const copied = await describe(images[0], wit);
      if (copied.id !== job.image.id || copied.sizes.some(size => size > FAT32_LIMIT)) {
        throw new Error('Результат конвертации имеет другой код игры или часть превышает предел FAT32.');
      }
      const parts = copied.parts.map((_, index) => path.join(path.dirname(out), `${stem(out)}.wbf${index + 1}`));
      await fs.rename(working, out);
      for (const [index, part] of copied.parts.entries()) await fs.rename(part, parts[index]);
      return { ...copied, file: out, parts };
    } finally {
      await fs.rm(folder, { recursive: true, force: true });
    }
  }
  if (job.image.sizes.some(size => size > FAT32_LIMIT)) {
    throw new Error('Образ GameCube превышает предел FAT32.');
  }
  await copyFile(job.image.file, out, signal);
  const parts = [];
  for (const [index, source] of job.image.parts.entries()) {
    const target = path.join(path.dirname(out), `${stem(out)}.wbf${index + 1}`);
    await copyFile(source, target, signal);
    parts.push(target);
  }
  return { ...job.image, file: out, parts };
}

async function removeOldParts(existing, staging, root, relative, signal) {
  const plan = [];
  if (!existing || path.extname(relative).toLowerCase() !== '.wbfs') return plan;
  for (const oldPart of existing.parts) {
    check(signal);
    const old = path.relative(root, oldPart);
    if (!await statItem(path.join(staging, old))) plan.push(old);
  }
  return plan;
}

async function publish(staging, root, paths, removals, update, signal, retain) {
  const prior = path.join(staging, '.previous');
  const undo = [];
  try {
    for (const relative of [...paths, ...removals]) {
      check(signal);
      const target = await inspectPath(root, relative);
      const old = await statItem(target);
      const staged = path.join(staging, relative);
      if (old) {
        if (!update.has(relative)) {
          if (await equalFiles(staged, target, signal)) continue;
          throw new Error(`Файл «${relative}» уже есть и отличается. Для замены выбери «Игры на накопителе».`);
        }
        const backup = path.join(prior, relative);
        await fs.mkdir(path.dirname(backup), { recursive: true });
        await fs.rename(target, backup);
        undo.push(() => fs.rename(backup, target));
      }
      if (await statItem(staged)) {
        await fs.mkdir(path.dirname(target), { recursive: true });
        if (await statItem(target)) throw new Error(`Во время переноса появился файл «${relative}».`);
        await fs.rename(staged, target);
        undo.push(() => fs.rm(target, { force: true }));
      }
    }
  } catch (error) {
    let failed = false;
    for (const rollback of undo.reverse()) {
      try { await rollback(); } catch { failed = true; }
    }
    if (failed) {
      retain();
      throw new Error(`Перенос прерван. Копии файлов, которые не удалось вернуть, находятся в «${prior}».`);
    }
    throw error;
  }
}

async function runLibrary(input, context) {
  const { wit, signal, progress = () => {}, makeTileBuilder, availableBytes } = context;
  const { mode, choice, selected, createTiles, verifyImages } = input;
  if (!MODES.has(mode) || !input.source) throw new Error('Выбери исходную папку или образ.');
  const source = await fs.realpath(input.source);
  if (mode === 'doctor') return { status: 'diagnosed', findings: await diagnose(source, wit, context) };
  if (!(await fs.stat(source)).isDirectory()) throw new Error('Выбери папку с играми.');

  const storage = input.storage ?? 'sd';
  if (!tileFolders.has(storage)) throw new Error('Выбери загрузчик и накопитель.');
  const cfg = storage.startsWith('cfg-');
  const card = mode === 'transfer' || mode === 'sync';
  const tilesOnly = mode === 'tiles';
  const parent = tilesOnly ? source : await fs.realpath(input.destination);
  if (!tilesOnly && within(parent, source)) throw new Error('Папка назначения должна быть за пределами исходной папки.');
  let root = parent;
  let fresh = false;
  if (mode === 'prepare') {
    const names = await outputNames(source, parent);
    const existing = await statItem(names.original);
    if (existing?.isDirectory() && !existing.isSymbolicLink() && !choice) {
      return { status: 'conflict', existing: path.basename(names.original), next: path.basename(names.next) };
    }
    root = choice === 'merge' && existing?.isDirectory() && !existing.isSymbolicLink() ? names.original : names.next;
    fresh = root === names.next;
  }
  if (!tilesOnly && within(source, root)) throw new Error('Исходная папка и папка назначения не должны содержать друг друга.');
  progress(0, 0, 'Ищу образы игр…');
  const sourceGames = await catalog(source, wit, signal, tilesOnly || mode === 'transfer', storage);
  if (!sourceGames.collection.size) throw new Error('В папке не найдено подходящих игр.');
  if (tilesOnly && cfg && ![...sourceGames.collection.values()].some(game => game.kind === 'wii')) {
    throw new Error('В папке только игры GameCube. Для их плиток выбери USB Loader GX.');
  }
  const destinationGames = fresh ? { collection: new Map(), wads: new Map() }
    : tilesOnly ? sourceGames : await catalog(root, wit, signal, true, storage);
  const chosen = Array.isArray(selected) ? new Set(selected) : null;
  const groups = [];
  let preserved = 0;

  for (const [key, game] of sourceGames.collection) {
    check(signal);
    if (chosen && !chosen.has(key)) continue;
    const existing = destinationGames.collection.get(key);
    if (!game.discs.has(0) && !existing?.discs.has(0)) {
      throw new Error(`Для второго диска ${game.title} добавь первый диск.`);
    }
    const supported = !(cfg && game.kind === 'gc');
    const wad = supported && sourceGames.wads.get(game.id);
    const existingWad = destinationGames.wads.get(game.id);
    const folder = existing?.folder ?? game.folder ?? `${game.title} [${game.id}]`;
    if (!folder) throw new Error('Не удалось выбрать папку игры.');
    const plans = [];
    let differentImage = false;
    const existingNames = existing ? { ...existing, folder } : null;
    const proposed = { ...game, folder };
    if (!tilesOnly) {
      for (const [disc, image] of game.discs) {
        const previous = existing?.discs.get(disc);
        if (previous && mode === 'prepare') { preserved++; continue; }
        const relative = imagePath(previous ? existingNames : proposed, disc, !previous && (mode === 'prepare' || mode === 'sync' || !game.folder));
        let equal = false;
        if (previous && (!['.iso', '.rvz'].includes(image.ext) || image.kind === 'gc')) {
          equal = await withISO(image, context, async decoded => {
            const incoming = [decoded.file, ...decoded.parts];
            const stored = [previous.file, ...previous.parts];
            if (incoming.length !== stored.length) return false;
            for (const [i, file] of incoming.entries()) if (!await equalFiles(file, stored[i], signal)) return false;
            return true;
          });
        }
        if (equal) { preserved++; continue; }
        if (previous && mode === 'transfer') {
          if (chosen) throw new Error(`На карте уже есть другой образ ${game.title}. Для замены выбери «Игры на накопителе».`);
          differentImage = true;
          break;
        }
        plans.push({ image, relative, previous, bytes: card ? await estimate(image, wit, context) : 0 });
      }
    }
    if (differentImage) {
      groups.push({ key, game, plans: [], differentImage });
      continue;
    }
    const refresh = Boolean(supported && tilesOnly && existingWad && game.kind === 'gc');
    let carryWad = !tilesOnly && !existingWad ? wad : null;
    let replaceWad = false;
    if (card && game.kind === 'gc' && wad && existingWad && !(await equalFiles(wad.file, existingWad.file, signal))) {
      if (Math.max(wad.size, existingWad.size) > 32 * 1024 * 1024) throw new Error('Слишком большой файл плитки ' + game.title);
      const id = shortcutIdentity(await fs.readFile(wad.file));
      if (!id || shortcutIdentity(await fs.readFile(existingWad.file)) !== id) {
        throw new Error('Старая плитка сохранена. У готового WAD другой код канала или запуска: ' + game.title);
      }
      replaceWad = true;
      carryWad = wad;
    }
    const generate = supported && (tilesOnly || createTiles) && (!existingWad || refresh) && !carryWad &&
      game.discs.has(0) && (tilesOnly || card || plans.length > 0);
    groups.push({ key, game, folder, plans, generate, refresh, replaceWad, existingWad, wad: carryWad });
  }

  if (card) {
    const available = availableBytes ?? await fs.statfs(root).then(disk => disk.bavail * disk.bsize);
    const games = groups.map(group => ({
      id: group.key, title: group.game.title, differentImage: Boolean(group.differentImage),
      bytes: total(group.plans.map(plan => plan.bytes)) + (group.wad?.size ?? 0) + (group.generate ? TILE_RESERVE : 0)
    }));
    const overCapacity = total(games.map(game => game.bytes)) > available;
    if (!chosen || overCapacity) return { status: 'capacity', games, available, overCapacity };
  }

  const totalJobs = groups.reduce((n, group) => n + group.plans.length + (group.generate || group.wad ? 1 : 0), 0);
  const buildTiles = groups.some(group => group.generate);
  const tileBuilder = buildTiles ? await makeTileBuilder?.(input.key, root, source, storage) : null;
  if (buildTiles && !tileBuilder) return { status: 'key' };
  if (!totalJobs) return { status: 'done', root, written: 0, preserved, tiles: 0 };
  const staging = await fs.mkdtemp(path.join(fresh ? parent : root, '.wii-wbfs-'));
  const paths = [];
  const obsolete = [];
  let retainStaging = false;
  let written = 0;
  let tiles = 0;
  let done = 0;
  try {
    for (const group of groups) {
      let stagedDisc;
      for (const job of group.plans) {
        check(signal);
        progress(done++, totalJobs, group.game.title);
        const copied = await withISO(job.image, context, image => materialize({ ...job, image }, staging, wit, signal));
        if (verifyImages && mode === 'prepare') await verify(copied, wit, signal);
        if (copied.disc === 0) stagedDisc = copied.file;
        paths.push(...[copied.file, ...copied.parts].map(file => path.relative(staging, file)));
        if (mode === 'sync') obsolete.push(...await removeOldParts(job.previous, staging, root, job.relative, signal));
        written++;
      }
      if (group.wad || group.generate) {
        check(signal);
        progress(done++, totalJobs, `Плитка · ${group.game.title}`);
        const relative = group.existingWad?.relative ?? group.wad?.relative ?? path.join('wad', tileFolder(storage), `${group.folder}.wad`);
        const target = path.join(staging, relative);
        if (group.wad) {
          await copyFile(group.wad.file, target, signal);
        } else {
          await fs.mkdir(path.dirname(target), { recursive: true });
          const disc = stagedDisc ?? (destinationGames.collection.get(group.key)?.discs.get(0) ?? group.game.discs.get(0)).file;
          const wad = await tileBuilder.make(group.game, tileName(group.game.title), disc, staging, group.refresh);
          if (group.refresh) {
            const id = shortcutIdentity(wad);
            if (!id || group.existingWad.size > 32 * 1024 * 1024 ||
                shortcutIdentity(await fs.readFile(group.existingWad.file)) !== id) {
              throw new Error('Старая плитка сохранена. Проверь код канала и выбор SD или USB для ' + group.game.title);
            }
          }
          await fs.writeFile(target, wad, { flag: 'wx' });
        }
        paths.push(relative);
        tiles++;
      }
    }
    check(signal);
    progress(done, totalJobs, 'Сохраняю результат…');
    if (fresh) {
      if (await statItem(root)) throw new Error('Папка назначения уже появилась. Запусти операцию ещё раз.');
      await fs.rename(staging, root);
    } else {
      const updates = mode === 'sync' ? new Set([...paths, ...obsolete]) : new Set(groups.filter(g => g.refresh || g.replaceWad).map(g => g.existingWad.relative));
      await publish(staging, root, paths, obsolete, updates, signal, () => { retainStaging = true; });
    }
    await tileBuilder?.save();
    return { status: 'done', root, written, preserved, tiles };
  } finally {
    if (!retainStaging) await fs.rm(staging, { recursive: true, force: true });
  }
}

module.exports = { runLibrary };
