'use strict';
const fs = require('node:fs/promises');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
const { createWit, diagnose } = require('./core.cjs')('images');
const { createTileBuilder, readKey } = require('./core.cjs')('tiles');
const { inspectSave } = require('./core.cjs')('saves');
const { stat, safe, space, hash, json, verifiedCopy, probe } = require('./disk.cjs');
const { entries, online, scan, manifest, tileDir, marker } = require('./catalog.cjs');

const roles = ['sd', 'usb', 'library'];
const label = { sd: 'SD', usb: 'USB', library: 'Библиотека' };
const fresh = () => ({
  devices: [],
  notes: {},
  queue: [],
  log: [],
  backups: [],
  manifests: {},
  preferences: {},
  checks: {},
});
const MiB = 1048576;

async function operate(env, action, arg = {}, signal, progress = () => {}) {
  await fs.mkdir(env.home, { recursive: true });
  const { DatabaseSync } = require('node:sqlite');
  const lock = new DatabaseSync(path.join(env.home, 'session.sqlite'));
  try {
    lock.exec('BEGIN EXCLUSIVE');
    return await libraryAction(env, action, arg, signal, progress);
  } finally {
    lock.close();
  }
}
async function libraryAction(env, action, arg, signal, progress) {
  const file = path.join(env.home, 'catalog.json');
  const db = (await stat(file)) ? JSON.parse(await fs.readFile(file, 'utf8')) : fresh();
  const ctx = {
    wit: createWit(env.wit, signal),
    signal,
    progress: (a, b, text) => progress(text || String(a)),
  };
  const persist = () => json(file, db);
  const all = () => db.devices.flatMap((d) => d.games || []);
  const device = (id) => {
    const d = db.devices.find((v) => v.uuid === id);
    if (!d) throw Error('Выбери накопитель.');
    return d;
  };
  const game = (key) => {
    const g = all().find((v) => v.key === key);
    if (!g) throw Error('Игра отсутствует в каталоге. Обнови список.');
    return g;
  };
  async function connected(id) {
    const d = device(id);
    if (!(await online(d))) throw Error('Подключи ' + label[d.role] + ' «' + d.name + '».');
    return d;
  }
  function event(text) {
    db.log.unshift({ time: Date.now(), text });
  }
  async function snapshot() {
    const devices = [];
    for (const d of db.devices) {
      const live = await online(d);
      devices.push({ ...d, root: undefined, live, space: live ? await space(d.root) : null });
    }
    return {
      devices,
      notes: db.notes,
      queue: db.queue,
      backups: db.backups,
      log: db.log,
      checks: db.checks,
      keys: !!db.key,
    };
  }
  async function backup(d, name) {
    if (!/^[^/\\:\0]+\.raw$/i.test(name)) throw Error('Выбери файл карты памяти.');
    const src = await safe(d.root, 'saves/' + name);
    const sha = await hash(src, signal);
    const known = db.backups.find((b) => b.device === d.uuid && b.name === name && b.sha === sha);
    if (
      known &&
      (await stat(await safe(env.home, 'saves/' + sha + '.raw'))) &&
      (await hash(await safe(env.home, 'saves/' + sha + '.raw'), signal)) === sha
    )
      return 0;
    await verifiedCopy(src, env.home, 'saves/' + sha + '.raw', sha, signal, true);
    db.backups.unshift({ key: randomUUID(), device: d.uuid, name, sha, time: Date.now() });
    await persist();
    return 1;
  }
  async function backupAll(d) {
    let count = 0;
    for (const f of await entries(d.root, 'saves'))
      if (f.isFile() && /\.raw$/i.test(f.name)) count += await backup(d, f.name);
    return count;
  }
  async function register(root, role, fixedName) {
    if (!roles.includes(role)) throw Error('Выбери назначение папки.');
    root = await fs.realpath(root);
    if (!(await fs.stat(root)).isDirectory()) throw Error('Выбери папку.');
    let d = db.devices.find((item) => item.root === root && item.role === role);
    let uuid = (role === 'library' && d?.uuid) || randomUUID();
    if (role !== 'library') {
      const tag = await safe(root, marker);
      if ((await stat(tag))?.size > 64) throw Error('Некорректная метка накопителя.');
      if (!(await stat(tag))) await fs.writeFile(tag, uuid, { flag: 'wx', flush: true });
      uuid = (await fs.readFile(tag, 'utf8')).trim();
      if (!/^[a-f0-9-]{36}$/i.test(uuid)) throw Error('Повреждена метка накопителя.');
      d = db.devices.find((item) => item.uuid === uuid);
      if (d && d.root !== root && (await online(d)))
        throw Error('Два подключённых накопителя имеют одинаковую метку. Отключи вторую копию.');
      if (d && d.role !== role) throw Error('Этот накопитель уже связан как ' + label[d.role]);
    }
    if (!d) {
      d = { uuid, role };
      db.devices.push(d);
    }
    Object.assign(d, { root, name: fixedName || path.basename(root) || root });
    await scan(d, ctx);
    await persist();
    return d;
  }
  async function checkFiles(d, targets) {
    for (const f of targets) {
      progress('Читаю обратно ' + f.rel);
      if ((await hash(await safe(d.root, f.rel), signal)) !== f.sha)
        throw Error('Контрольная сумма отличается: ' + f.rel);
    }
  }
  async function installTile(src, dst, g, first, job) {
    const receiver = await connected(job.wadDevice || dst.uuid);
    const sourceWad = src.wads.find((w) => w.id === g.id && w.role === dst.role);
    const originalName = path.posix.basename(g.rel);
    const basename = originalName.endsWith(' [' + g.id + ']')
      ? originalName
      : originalName + ' [' + g.id + ']';
    const rel = tileDir(dst.role) + '/' + basename + '.wad';
    let tileFile, tmp;
    try {
      if (sourceWad) tileFile = await safe(src.root, sourceWad.rel);
      else {
        let sd;
        for (const d of [receiver, ...db.devices]) {
          if (d.role !== 'sd' || !(await online(d))) continue;
          if (
            (await stat(await safe(d.root, 'keys.bin'))) ||
            (await stat(await safe(d.root, 'bootmii/keys.bin')))
          ) {
            sd = d;
            break;
          }
        }
        const builder = await createTileBuilder({
          ...ctx,
          assets: env.tiles,
          key: db.key,
          root: sd?.root || dst.root,
          source: src.root,
          storage: dst.role,
          preferences: db.preferences,
        });
        if (!builder) throw Error('Для сборки плитки выбери keys.bin или подключи SD с ключом.');
        tmp = await fs.mkdtemp(path.join(env.home, '.tile-'));
        const bin = await builder.make(g, g.title.slice(0, 41), first, tmp);
        tileFile = path.join(tmp, 'channel.wad');
        await fs.writeFile(tileFile, bin);
        await builder.save();
        await persist();
      }
      const sha = await hash(tileFile, signal);
      await verifiedCopy(tileFile, receiver.root, rel, sha, signal);
      await checkFiles(receiver, [{ rel, sha }]);
      return { rel, sha, device: receiver.uuid };
    } finally {
      if (tmp) await fs.rm(tmp, { recursive: true, force: true });
    }
  }
  async function transfer(job) {
    const g = game(job.key),
      src = await connected(g.device),
      dst = await connected(job.to);
    if (dst.role === 'library' || src.root === dst.root)
      throw Error('Выбери другой накопитель для игры.');
    await scan(dst, ctx);
    const existing = dst.games.filter((v) => v.id === g.id && v.kind === g.kind);
    if (existing.length > 1) throw Error('На накопителе несколько версий ' + g.id);
    if (!job.files) {
      job.files = await manifest(src, g, signal);
      await persist();
    }
    const targets = job.files.map((f) => {
      const stored = existing[0]?.files.find(
        (v) =>
          path.extname(v.rel).toLowerCase() === path.extname(f.rel).toLowerCase() &&
          (g.kind !== 'gc' || path.basename(v.rel).toLowerCase() === path.basename(f.rel).toLowerCase()),
      );
      return {
        ...f,
        source: f.rel,
        rel: stored?.rel || (existing[0]?.rel || g.rel) + '/' + path.posix.basename(f.rel),
      };
    });
    if (existing[0]?.files.some((f) => !targets.some((t) => t.rel === f.rel)))
      throw Error('На накопителе другая комплектация дисков. Сравни версии.');
    let required = 0;
    for (const f of targets) {
      if (f.size > 0xffffffff) throw Error('Для FAT32 подготовь части WBFS перед переносом.');
      const target = await safe(dst.root, f.rel);
      if (!(await stat(target))) required += f.size;
      else if ((await hash(target, signal)) !== f.sha)
        throw Error('На накопителе другой образ ' + g.id + '. Сравни версии.');
    }
    if (required > (await space(dst.root)).free)
      throw Error('На ' + label[dst.role] + ' недостаточно места.');
    // Install disc 1 (or the WBFS base) last so loaders only discover a complete set.
    const ordered = [...targets.slice(1), targets[0]];
    for (const f of ordered) {
      await connected(dst.uuid);
      progress('Записываю ' + f.rel);
      await verifiedCopy(await safe(src.root, f.source), dst.root, f.rel, f.sha, signal);
    }
    await checkFiles(dst, targets);
    const tile = job.tiles
      ? await installTile(src, dst, g, await safe(dst.root, targets[0].rel), job)
      : null;
    const record = {
      device: dst.uuid,
      id: g.id,
      rel: path.posix.dirname(targets[0].rel),
      files: targets,
      tile,
      time: Date.now(),
    };
    db.manifests[dst.uuid + ':' + record.rel] = record;
    await scan(dst, ctx);
    if (tile && tile.device !== dst.uuid) await scan(await connected(tile.device), ctx);
    job.done = true;
    job.finishedAt = Date.now();
    event(
      g.title +
        ' → ' +
        label[dst.role] +
        ' · SHA-256 совпал' +
        (tile ? '\nYAWM · ' + label[device(tile.device).role] + '/' + tile.rel : ''),
    );
    await persist();
  }
  let message = '',
    details,
    preview;
  switch (action) {
    case 'connections': {
      const media = db.devices.filter((d) => d.role !== 'library');
      return {
        live: (await Promise.all(media.map(async (d) => ((await online(d)) ? d.uuid : null)))).filter(
          Boolean,
        ),
      };
    }
    case 'state':
      break;
    case 'attach': {
      const d = await register(arg.root, arg.role);
      message = 'Игр в каталоге: ' + d.games.length;
      details = [d.uuid];
      break;
    }
    case 'key':
      await readKey(arg.file);
      db.key = arg.file;
      message = 'Ключ выбран.';
      break;
    case 'refresh':
      for (const d of db.devices)
        if (await online(d)) {
          progress(d.name);
          await scan(d, ctx);
        }
      break;
    case 'note': {
      const g = game(arg.key);
      db.notes[g.key] = {
        title: String(arg.title || '').slice(0, 120),
        tags: String(arg.tags || '').slice(0, 300),
      };
      break;
    }
    case 'cover': {
      const g = game(arg.key);
      const rel = 'covers/' + g.id + '.png';
      const local = await safe(env.home, rel);
      if (!(await stat(local))) {
        const region = { E: 'US', J: 'JA' }[g.id[3]] || 'EN';
        const res = await fetch('https://art.gametdb.com/wii/cover/' + region + '/' + g.id + '.png', {
          signal: AbortSignal.timeout(10000),
        });
        if (!res.ok) throw Error('Для этого региона обложка отсутствует в GameTDB.');
        const data = Buffer.from(await res.arrayBuffer());
        if (data.length > 3 * MiB || !data.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex')))
          throw Error('Некорректная обложка.');
        await fs.mkdir(path.dirname(local), { recursive: true });
        await fs.writeFile(local, data, { flag: 'wx' });
      }
      preview = { cover: (await fs.readFile(local)).toString('base64') };
      break;
    }
    case 'compare': {
      const chosen = game(arg.key);
      details = [];
      for (const g of all().filter((x) => x.id === chosen.id && x.kind === chosen.kind)) {
        const d = device(g.device);
        if (await online(d)) {
          const files = await manifest(d, g, signal);
          db.checks[g.key] = { time: Date.now(), sums: files.map((f) => f.sha) };
        }
        details.push(
          [
            db.notes[g.key]?.title || g.title,
            d.name,
            g.id,
            'Регион ' +
              ({
                E: 'США · NTSC',
                J: 'Япония · NTSC',
                P: 'Европа · PAL',
                D: 'Германия · PAL',
                F: 'Франция · PAL',
                K: 'Корея',
              }[g.id[3]] || g.id[3]),
            g.bytes + ' байт',
            ...(db.checks[g.key]?.sums || ['Подключи накопитель для SHA-256']),
            db.checks[g.key] ? new Date(db.checks[g.key].time).toLocaleString('ru') : '',
          ].join('\n'),
        );
      }
      break;
    }
    case 'plan': {
      if (db.queue.some((j) => !j.done)) throw Error('Сначала продолжи или очисти текущую очередь.');
      if (!Array.isArray(arg.jobs) || !arg.jobs.length) throw Error('Отметь игры для переноса.');
      const unique = new Set(),
        channels = new Set();
      const jobs = [];
      for (const item of arg.jobs) {
        const g = game(item.key),
          d = await connected(item.to);
        if (d.role === 'library' || g.device === d.uuid) throw Error('Проверь назначение для ' + g.title);
        const k = d.uuid + ':' + g.id;
        if (unique.has(k)) throw Error('Выбери одну версию ' + g.id + ' для каждого накопителя.');
        unique.add(k);
        if (item.tiles && channels.has(g.id))
          throw Error(
            'Один канал Wii может ссылаться только на один носитель. Выбери одну копию ' +
              g.id +
              ' для плитки.',
          );
        if (item.tiles) channels.add(g.id);
        if (item.tiles && (await connected(item.wadDevice || d.uuid)).role === 'library')
          throw Error('Для WAD выбери SD или USB.');
        jobs.push({
          key: g.key,
          to: d.uuid,
          tiles: !!item.tiles,
          wadDevice: item.wadDevice || d.uuid,
          done: false,
          title: g.title,
        });
      }
      db.queue = jobs;
      message = 'План сохранён. Нажми «Начать / продолжить».';
      break;
    }
    case 'resume':
      for (const job of db.queue) {
        if (job.done) {
          const d = await connected(job.to),
            g = game(job.key);
          const entry = Object.values(db.manifests).find(
            (m) => m.device === d.uuid && m.id === g.id && m.files[0]?.sha === job.files[0]?.sha,
          );
          if (!entry) throw Error('Запись о проверке отсутствует.');
          await checkFiles(d, entry.files);
          if (entry.tile) await checkFiles(await connected(entry.tile.device), [entry.tile]);
        } else {
          try {
            await transfer(job);
          } catch (error) {
            event(
              'Очередь остановлена на «' +
                job.title +
                '». Завершённых игр: ' +
                db.queue.filter((j) => j.done).length +
                '.',
            );
            await persist();
            throw error;
          }
        }
      }
      message = 'Очередь завершена. Файлы для YAWM перечислены в истории.';
      break;
    case 'clear':
      db.queue = [];
      break;
    case 'readback': {
      const d = await connected(arg.device);
      const records = Object.values(db.manifests).filter(
        (m) => m.device === d.uuid || m.tile?.device === d.uuid,
      );
      if (!records.length) throw Error('Для этого накопителя пока нет контрольных сумм переноса.');
      for (const m of records) {
        if (m.device === d.uuid) await checkFiles(d, m.files);
        if (m.tile?.device === d.uuid) await checkFiles(d, [m.tile]);
      }
      message = label[d.role] + ' · контрольные суммы перенесённых файлов совпали.';
      event(message);
      break;
    }
    case 'backup': {
      const d = await connected(arg.device);
      message = 'Новых копий сохранений: ' + (await backupAll(d));
      event(d.name + ' · ' + message);
      break;
    }
    case 'restore': {
      const b = db.backups.find((b) => b.key === arg.backup);
      if (!b) throw Error('Выбери резервную копию.');
      const d = await connected(b.device),
        rel = 'saves/' + b.name;
      if (await stat(await safe(d.root, rel))) await backup(d, b.name);
      await verifiedCopy(
        await safe(env.home, 'saves/' + b.sha + '.raw'),
        d.root,
        rel,
        b.sha,
        signal,
        true,
      );
      await checkFiles(d, [{ rel, sha: b.sha }]);
      event('Восстановлено ' + b.name + ' · ' + d.name);
      break;
    }
    case 'archive': {
      const g = game(arg.key),
        d = await connected(g.device);
      if (d.role === 'library') throw Error('Выбери игру на SD или USB.');
      const copied = await manifest(d, g, signal);
      const root = path.join(env.home, 'archive', randomUUID());
      await fs.mkdir(root, { recursive: true });
      for (const f of copied) await verifiedCopy(await safe(d.root, f.rel), root, f.rel, f.sha, signal);
      await backupAll(d);
      await checkFiles(d, copied);
      await register(root, 'library', 'Архив · ' + g.title);
      for (const f of copied) {
        await connected(d.uuid);
        await fs.unlink(await safe(d.root, f.rel));
      }
      delete db.manifests[d.uuid + ':' + g.rel];
      await scan(d, ctx);
      event('Освобождено ' + g.bytes + ' байт · ' + g.title + ' · образ в архиве компьютера.');
      break;
    }
    case 'support': {
      const g = game(arg.key),
        d = device(g.device);
      const last = db.checks[g.key];
      const diagnostic = db.diagnostics?.[g.key];
      details = [
        'Wii WBFS ' + (env.version || '1.11'),
        g.id + ' · ' + (g.kind === 'gc' ? 'GameCube' : 'Wii') + ' · ' + label[d.role],
        'Симптом: ' +
          (['Чёрный экран', 'Ошибка сохранения', 'Зависание'].includes(arg.symptom)
            ? arg.symptom
            : 'не указан'),
        'Объём: ' + g.bytes + ' байт',
        'WAD в каталоге: ' +
          db.devices.reduce((n, v) => n + v.wads.filter((w) => w.id === g.id).length, 0),
        ...(last ? last.sums.map((h) => 'SHA-256 ' + h) : []),
        ...(diagnostic
          ? ['Проверка ' + new Date(diagnostic.time).toLocaleString('ru') + ' · ' + diagnostic.summary]
          : []),
      ];
      break;
    }
    case 'doctor': {
      const g = game(arg.key),
        d = await connected(g.device);
      details = [g.title + ' · ' + g.id + ' · ' + label[d.role] + ' · ' + String(arg.symptom || '')];
      const outcomes = [];
      for (const f of g.files.filter((f) => !partIsSplit(f.rel))) {
        const findings = await diagnose(await safe(d.root, f.rel), ctx.wit, ctx);
        outcomes.push(...findings.map((v) => v.status));
        details.push(...findings.map((v) => v.title + ' · ' + v.text));
      }
      const sd = db.devices.filter((v) => v.role === 'sd');
      let loader = false;
      for (const media of [d, ...sd])
        if (
          (await online(media)) &&
          (await stat(
            await safe(
              media.root,
              g.kind === 'gc' ? 'apps/nintendont/boot.dol' : 'apps/usbloader_gx/boot.dol',
            ),
          ))
        )
          loader = true;
      const summary =
        'образ ' +
        (outcomes.length && outcomes.every((v) => v === 'ok') ? 'прошёл проверку' : 'требует внимания') +
        ' · загрузчик ' +
        (loader ? 'найден' : 'проверь папку apps');
      db.diagnostics ??= {};
      db.diagnostics[g.key] = { time: Date.now(), summary };
      details.push(
        'Файл загрузчика на подключённых носителях: ' + (loader ? 'найден' : 'проверь папку apps'),
      );
      const wads = db.devices.flatMap((v) =>
        (v.wads || []).filter((w) => w.id === g.id).map((w) => v.name + ' / ' + w.rel),
      );
      details.push('Плитки: ' + (wads.join(', ') || 'готовый WAD отсутствует'));
      if (g.kind === 'gc') {
        let foundSettings = false;
        for (const media of [d, ...sd.filter((m) => m.uuid !== d.uuid)]) {
          if (!(await online(media))) continue;
          for (const dir of ['apps/usbloader_gx', 'config']) {
            const configFile = await safe(media.root, dir + '/GXGlobal.cfg');
            if (!(await stat(configFile))) continue;
            const config = await fs.readFile(configFile, 'utf8');
            const localFile = await safe(media.root, dir + '/GXGameSettings.cfg');
            const local = (await stat(localFile))
              ? (await fs.readFile(localFile, 'utf8'))
                  .split(/\r?\n/)
                  .find((l) => l.startsWith('game:' + g.id + '=')) || ''
              : '';
            for (const setting of ['NINMCEmulation', 'NINMCSize']) {
              const localValue = local.match(new RegExp('(?:=|;)' + setting + ':(-?\\d+)'))?.[1];
              const value =
                localValue && Number(localValue) >= 0
                  ? localValue
                  : config.match(new RegExp('^' + setting + '\\s*=\\s*(\\d+)', 'm'))?.[1];
              if (value !== undefined) {
                details.push(media.name + ' · ' + setting + ' = ' + value);
                foundSettings = true;
              }
            }
          }
        }
        if (!foundSettings)
          details.push('Явные настройки карты памяти в конфигурации USB Loader GX отсутствуют.');
        const rel = 'saves/' + g.id.slice(0, 4) + '.raw';
        const save = await safe(d.root, rel);
        if (await stat(save)) {
          try {
            details.push(await inspectSave(save));
          } catch (e) {
            details.push(e.message);
          }
        } else details.push('Индивидуальная карта отсутствует. Проверь Memcard Emulation в Nintendont.');
      }
      details.push(
        {
          'Ошибка сохранения': 'На Wii проверь режим индивидуальной карты и размер в блоках.',
          'Чёрный экран':
            'Запусти ту же игру напрямую через загрузчик. Если запуск проходит, проверь источник SD/USB у плитки.',
          Зависание:
            'Повтори чтение накопителя после переподключения и сравни SHA-256 с исходной версией.',
        }[arg.symptom] || '',
      );
      break;
    }
    case 'probe': {
      const d = await connected(arg.device);
      if (d.role === 'library') throw Error('Выбери накопитель SD или USB.');
      if (arg.full && path.parse(d.root).root !== d.root && !/^\/Volumes\/[^/]+$/.test(d.root))
        throw Error('Для полного теста выбери корень съёмного накопителя.');
      if (
        arg.full &&
        (d.root === '/' || d.root.toLowerCase() === (process.env.SystemDrive + '\\').toLowerCase())
      )
        throw Error('Выбери съёмный накопитель.');
      const result = await probe(d.root, arg.full ? Number.MAX_SAFE_INTEGER : 32 * MiB, signal, progress);
      const speed = (bytes, ms) => (bytes / MiB / (Math.max(1, ms) / 1000)).toFixed(1);
      message =
        'До теста занято ' +
        result.used +
        ' байт. Записано ' +
        result.written +
        ' байт (' +
        speed(result.written, result.writeMs) +
        ' МиБ/с), прочитано ' +
        result.read +
        ' байт (' +
        speed(result.read, result.readMs) +
        ' МиБ/с).';
      event(d.name + ' · ' + message);
      break;
    }
    case 'preview': {
      const d = await connected(arg.device),
        w = d.wads.find((w) => w.rel === arg.wad);
      if (!w) throw Error('Выбери WAD из каталога.');
      const { wadPreview } = require('./preview.cjs');
      preview = await wadPreview(await safe(d.root, w.rel), env, db, d);
      break;
    }
    default:
      throw Error('Неизвестная операция.');
  }
  if (action !== 'state') await persist();
  return { state: await snapshot(), message, details, preview };
}
function partIsSplit(rel) {
  return /\.wbf\d+$/i.test(rel);
}
module.exports = { operate };
