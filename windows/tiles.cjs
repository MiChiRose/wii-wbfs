'use strict';

const fs = require('node:fs/promises');
const path = require('node:path');
const vm = require('node:vm');
const { createHash } = require('node:crypto');
const { check } = require('./images.cjs');

const { loadTemplate, personalize } = require('./gamecube-banner.cjs');

const KEY_FINGERPRINT = 'de38aeab4fe0c36d828a47e6fd315100e7ce234d3b00aa25e6ad6f5ff2824af8';
const CHANNEL_COUNT = 36 ** 3;

async function readKey(file) {
  const handle = await fs.open(file, 'r');
  try {
    const { size } = await handle.stat();
    if (size !== 16 && size !== 1024) throw new Error('Выбери keys.bin из резервной копии BootMii для Wii.');
    const key = Buffer.alloc(16);
    const { bytesRead } = await handle.read(key, 0, 16, size === 16 ? 0 : 0x114);
    if (bytesRead !== 16 || createHash('sha256').update(key).digest('hex') !== KEY_FINGERPRINT) {
      throw new Error('Ключ не подходит. Выбери keys.bin из резервной копии BootMii для Wii.');
    }
    return key.toString('base64');
  } finally {
    await handle.close();
  }
}

async function locateKey(saved, card, source) {
  const locations = [card, source].flatMap(folder =>
    [path.join(folder, 'keys.bin'), path.join(folder, 'bootmii', 'keys.bin')]);
  if (saved) locations.push(saved);
  for (const file of locations) {
    try { return await readKey(file); } catch { /* Try other known locations. */ }
  }
  return null;
}

function allocateID(ids, gameID) {
  if (ids.has(gameID)) return ids.get(gameID);
  const start = createHash('sha256').update(gameID).digest().readUIntBE(0, 3) % CHANNEL_COUNT;
  const used = new Set(ids.values());
  for (let i = 0; i < CHANNEL_COUNT; i++) {
    const id = '9' + ((start + i) % CHANNEL_COUNT).toString(36).toUpperCase().padStart(3, '0');
    if (!used.has(id)) {
      ids.set(gameID, id);
      return id;
    }
  }
  throw new Error('Не осталось свободных кодов плиток.');
}

function loadEngine(script) {
  const sandbox = vm.createContext({
    nativeDigest(algorithm, data) {
      if (!['SHA-1', 'SHA-256'].includes(algorithm)) return '';
      return createHash(algorithm.replace('-', '').toLowerCase()).update(Buffer.from(data, 'base64')).digest('base64');
    }
  }, { codeGeneration: { strings: false, wasm: false } });
  vm.runInContext(script, sandbox, { filename: 'tile-engine.js', timeout: 20_000 });

  function invoke(method, ...args) {
    return new Promise((resolve, reject) => {
      sandbox.tileFinished = (result, error) => {
        sandbox.tileFinished = undefined;
        if (error || !result) reject(new Error(error || 'Генератор плиток не вернул результат.'));
        else resolve(result);
      };
      sandbox[method](...args);
    });
  }

  return { sandbox, invoke };
}

async function createTileBuilder({ key: file, root, source, assets, preferences, wit, signal, storage = 'sd' }) {
  const key = await locateKey(file, root, source);
  if (!key) return null;
  const encoded = async name => (await fs.readFile(path.join(assets, name))).toString('base64');
  const [base, forwarder, loader, script] = await Promise.all([
    encoded('universal-base.wxd'), encoded(storage.startsWith('cfg-') ? 'CFGUSBForwarder.dol' : storage === 'usb' ? 'USBLoaderGXForwarder.dol' : 'USBLoaderGXForwarderSD.dol'),
    encoded('loader-banner.wad'), fs.readFile(path.join(assets, 'tile-engine.js'), 'utf8')
  ]);
  const { sandbox, invoke } = loadEngine(script);
  const standard = await invoke('prepareWiiBanner', loader, key);
  const template = loadTemplate(Buffer.from(standard, 'base64'));
  const channelIDs = new Map(Object.entries(preferences.ids ?? {}).filter(([game, id]) =>
    /^[A-Z0-9]{6}$/.test(game) && /^9[A-Z0-9]{3}$/.test(id)));
  return {
    async make(game, title, disc, staging, refreshing = false) {
      check(signal);
      if (storage.startsWith('cfg-') && game.kind === 'gc') throw new Error('Для плиток GameCube выбери USB Loader GX.');
      let banner = standard;
      if (game.kind === 'gc' || !/^(SBL|SSQ)/.test(game.id)) {
        const folder = await fs.mkdtemp(path.join(staging, '.banner-'));
        try {
          await wit('EXTRACT', '--esc=', '--psel', 'DATA', '--flat', '--files', '+/files/opening.bnr', disc, folder);
          const file = path.join(folder, 'opening.bnr');
          if ((await fs.stat(file)).size <= 16 * 1024 * 1024) {
            const opening = await fs.readFile(file);
            const custom = (game.kind === 'gc' ? personalize(template, opening) : opening)?.toString('base64');
            if (custom && sandbox.checkWiiBanner(custom, title)) banner = custom;
          }
        } catch {
          check(signal);
        } finally {
          await fs.rm(folder, { recursive: true, force: true });
        }
      }
      if (refreshing && banner === standard) throw new Error('В образе нет подходящей картинки для обновления ' + game.title + '. Старая плитка сохранена.');
      const result = await invoke('makeWiiTile', game.id, allocateID(channelIDs, game.id), title, banner, base, forwarder, key, storage);
      check(signal);
      return Buffer.from(result, 'base64');
    },
    async save() {
      preferences.ids = Object.fromEntries(channelIDs);
    }
  };
}

function shortcutIdentity(wad) {
  if (wad.length < 32 || wad.readUInt32BE(0) !== 32) return null;
  const tmd = [0, 8, 12, 16].reduce((offset, field) => offset + Math.ceil(wad.readUInt32BE(field) / 64) * 64, 0);
  const length = wad.readUInt32BE(20);
  if (length < 0x1e4 + 72 || tmd + length > wad.length || wad.readUInt32BE(tmd) !== 0x10001 ||
      wad.readUInt32BE(tmd + 0x18c) !== 0x10001 || wad.readUInt16BE(tmd + 0x1de) !== 2) return null;
  for (const record of [tmd + 0x1e4, tmd + 0x1e4 + 36]) {
    if (wad.readUInt16BE(record + 4) === 1) return wad.toString('hex', tmd + 0x18c, tmd + 0x194) + wad.toString('hex', record + 16, record + 36);
  }
  return null;
}

module.exports = { createTileBuilder, readKey, locateKey, loadEngine, allocateID, shortcutIdentity };
