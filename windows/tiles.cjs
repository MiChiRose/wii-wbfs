'use strict';

const fs = require('node:fs/promises');
const path = require('node:path');
const vm = require('node:vm');
const { createHash } = require('node:crypto');
const { check } = require('./images.cjs');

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

async function createTileBuilder({ key: file, root, source, assets, preferences, wit, signal }) {
  const key = await locateKey(file, root, source);
  if (!key) return null;
  const encoded = async name => (await fs.readFile(path.join(assets, name))).toString('base64');
  const [base, forwarder, loader, script] = await Promise.all([
    encoded('universal-base.wxd'), encoded('USBLoaderGXForwarderSD.dol'),
    encoded('loader-banner.wad'), fs.readFile(path.join(assets, 'tile-engine.js'), 'utf8')
  ]);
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

  const standard = await invoke('prepareWiiBanner', loader, key);
  const channelIDs = new Map(Object.entries(preferences.ids ?? {}).filter(([game, id]) =>
    /^[A-Z0-9]{6}$/.test(game) && /^9[A-Z0-9]{3}$/.test(id)));
  return {
    async make(game, title, disc, staging) {
      check(signal);
      let banner = standard;
      if (game.kind === 'wii' && !/^(SBL|SSQ)/.test(game.id)) {
        const folder = await fs.mkdtemp(path.join(staging, '.banner-'));
        try {
          await wit('EXTRACT', '--esc=', '--psel', 'DATA', '--flat', '--files', '+/files/opening.bnr', disc, folder);
          const file = path.join(folder, 'opening.bnr');
          if ((await fs.stat(file)).size <= 16 * 1024 * 1024) {
            const custom = (await fs.readFile(file)).toString('base64');
            if (sandbox.checkWiiBanner(custom, title)) banner = custom;
          }
        } catch {
          check(signal);
        } finally {
          await fs.rm(folder, { recursive: true, force: true });
        }
      }
      const result = await invoke('makeWiiTile', game.id, allocateID(channelIDs, game.id), title, banner, base, forwarder, key);
      check(signal);
      return Buffer.from(result, 'base64');
    },
    async save() {
      preferences.ids = Object.fromEntries(channelIDs);
    }
  };
}

module.exports = { createTileBuilder, readKey, allocateID };
