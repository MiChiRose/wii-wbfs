'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { createWit } = require('./images.cjs');
const { runLibrary } = require('./library.cjs');
const { allocateID } = require('./tiles.cjs');

const unusedWit = () => assert.fail('GameCube does not require WIT.');
const image = (id, title, disc = 0) => {
  const bytes = Buffer.alloc(0x600);
  bytes.write(id);
  bytes[6] = disc;
  bytes.writeUInt32BE(0xc2339f3d, 0x1c);
  bytes.write(title, 0x20);
  bytes.writeUInt32BE(0x440, 0x420);
  bytes.writeUInt32BE(0x550, 0x424);
  bytes.writeUInt32BE(12, 0x428);
  bytes.writeUInt32BE(256, 0x440);
  bytes.writeUInt32BE(4, 0x4d0);
  bytes.writeUInt32BE(0x01000000, 0x550);
  bytes.writeUInt32BE(1, 0x558);
  return bytes;
};

async function folders(t) {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), 'Wii WBFS тест '));
  t.after(() => fs.rm(root, { force: true, recursive: true }));
  const [source, destination, card] = ['Исходники', 'Результат', 'SD card'].map(name => path.join(root, name));
  for (const folder of [source, destination, card]) await fs.mkdir(folder);
  await fs.writeFile(path.join(source, 'test.gcm'), image('TEST01', 'Fixture Game'));
  return { source, destination, card };
}

test('prepare, duplicate folder, merge and doctor preserve the sources', async t => {
  const { source, destination } = await folders(t);
  const task = { mode: 'prepare', source, destination, verifyImages: true };
  const context = { wit: unusedWit };
  const prepared = await runLibrary(task, context);
  assert.equal(prepared.written, 1);
  const disc = path.join(prepared.root, 'games', 'Fixture Game [TEST01]', 'game.iso');
  assert.deepEqual(await fs.readFile(disc), await fs.readFile(path.join(source, 'test.gcm')));
  const conflict = await runLibrary(task, context);
  assert.equal(conflict.status, 'conflict');
  assert.match(conflict.next, / WBFS 2$/);
  await fs.writeFile(path.join(source, 'second.iso'), image('TEST01', 'Fixture Game', 1));
  const merged = await runLibrary({ ...task, choice: 'merge' }, context);
  assert.equal(merged.preserved, 1);
  assert.equal(merged.written, 1);
  assert.equal((await fs.readFile(path.join(path.dirname(disc), 'disc2.iso')))[6], 1);
  assert.match((await runLibrary({ ...task, choice: 'new' }, context)).root, / WBFS 2$/);
  await fs.writeFile(path.join(source, 'broken.iso'), image('TEST02', 'Broken Game').subarray(0, 96));
  const report = await runLibrary({ mode: 'doctor', source }, context);
  assert.equal(report.findings.filter(finding => finding.status === 'ok').length, 2);
  assert.equal(report.findings.find(finding => finding.file === 'broken.iso').status, 'error');
});

test('capacity choice, WAD-only, transfer and sync preserve unrelated folders', async t => {
  const { source, destination, card } = await folders(t);
  const marker = path.join(card, 'apps', 'user.txt');
  await fs.mkdir(path.dirname(marker));
  await fs.writeFile(marker, 'keep me');
  const context = { wit: unusedWit };
  const prepared = await runLibrary({ mode: 'prepare', source, destination, verifyImages: true }, context);
  const task = { mode: 'transfer', source: prepared.root, destination: card };
  assert.equal((await runLibrary(task, { ...context, availableBytes: 120 })).status, 'capacity');
  const preview = await runLibrary(task, context);
  assert.equal(preview.status, 'capacity');
  assert.equal(preview.overCapacity, false);
  assert.deepEqual(preview.games.map(game => game.id), ['gc:TEST01']);
  assert.deepEqual(await fs.readdir(card), ['apps']);
  const tilesTask = { mode: 'tiles', source: prepared.root };
  assert.equal((await runLibrary(tilesTask, context)).status, 'key');
  const tileContext = { ...context, makeTileBuilder: async () => ({
    make: async (game, title) => Buffer.from(game.id + ': ' + title),
    save: async () => {}
  }) };
  const tiles = await runLibrary(tilesTask, tileContext);
  assert.equal(tiles.written, 0);
  assert.equal(tiles.tiles, 1);
  const transfer = await runLibrary({ ...task, selected: ['gc:TEST01'] }, context);
  assert.equal(transfer.written, 1);
  assert.equal(transfer.tiles, 1);
  const tile = path.join(card, 'wad', 'Wii Game Tiles', 'Fixture Game [TEST01].wad');
  assert.equal(await fs.readFile(tile, 'utf8'), 'TEST01: Fixture Game');
  const iso = path.join(source, 'test.gcm');
  const changed = await fs.readFile(iso);
  changed[0x5ff] = 1;
  await fs.writeFile(iso, changed);
  const sync = await runLibrary({ mode: 'sync', source, destination: card, selected: ['gc:TEST01'] }, context);
  assert.equal(sync.written, 1);
  assert.deepEqual(await fs.readFile(path.join(card, 'games', 'Fixture Game [TEST01]', 'game.iso')), changed);
  assert.equal(await fs.readFile(marker, 'utf8'), 'keep me');
  assert.equal((await runLibrary({ mode: 'sync', source, destination: card, selected: ['gc:TEST01'] }, context)).preserved, 1);
});

test('cancellation removes staging before publishing and keeps sources', async t => {
  const { source, destination } = await folders(t);
  const controller = new AbortController();
  await assert.rejects(runLibrary({ mode: 'prepare', source, destination, verifyImages: true }, {
    wit: unusedWit, signal: controller.signal,
    progress(_, __, label) { if (label === 'Fixture Game') controller.abort(); }
  }), { name: 'AbortError' });
  assert.deepEqual(await fs.readdir(destination), []);
  assert.equal((await fs.stat(path.join(source, 'test.gcm'))).size, 0x600);
});

test('a transfer copies only the selected game, including both of its discs', async t => {
  const { source, destination, card } = await folders(t);
  const ctx = { wit: unusedWit };
  await fs.writeFile(path.join(source, 'disc2.iso'), image('TEST01', 'Fixture Game', 1));
  await fs.writeFile(path.join(source, 'other.iso'), image('TEST02', 'Other Game'));
  const { root } = await runLibrary({ mode: 'prepare', source, destination }, ctx);
  const transfer = { mode: 'transfer', source: root, destination: card };
  const preview = await runLibrary(transfer, ctx);
  assert.equal(preview.games.length, 2);
  assert.deepEqual(await fs.readdir(card), []);
  await runLibrary({ ...transfer, selected: ['gc:TEST01'] }, ctx);
  assert.deepEqual(await fs.readdir(path.join(card, 'games')), ['Fixture Game [TEST01]']);
  assert.deepEqual((await fs.readdir(path.join(card, 'games', 'Fixture Game [TEST01]'))).sort(), ['disc2.iso', 'game.iso']);
});

test('a different installed disc is excluded while another game transfers normally', async t => {
  const { source, destination, card } = await folders(t);
  const ctx = { wit: unusedWit };
  await fs.writeFile(path.join(source, 'other.iso'), image('TEST02', 'Other Game'));
  const { root } = await runLibrary({ mode: 'prepare', source, destination }, ctx);
  const task = { mode: 'transfer', source: root, destination: card };
  await runLibrary({ ...task, selected: ['gc:TEST01'] }, ctx);
  const installed = path.join(card, 'games', 'Fixture Game [TEST01]', 'game.iso');
  const changed = await fs.readFile(installed);
  changed[0x5ff] ^= 1;
  await fs.writeFile(installed, changed);
  const preview = await runLibrary(task, ctx);
  assert.equal(preview.games.find(game => game.id === 'gc:TEST01').differentImage, true);
  assert.equal(preview.games.find(game => game.id === 'gc:TEST02').differentImage, false);
  await assert.rejects(runLibrary({ ...task, selected: ['gc:TEST01'] }, ctx), /другой образ/);
  const result = await runLibrary({ ...task, selected: ['gc:TEST02'] }, ctx);
  assert.equal(result.written, 1);
  assert.deepEqual(await fs.readFile(installed), changed);
  assert.equal((await runLibrary(task, ctx)).games.find(game => game.id === 'gc:TEST02').bytes, 0);
});

test('GameCube RVZ decodes, verifies and rejects a damaged header', {
  skip: !process.env.WII_WBFS_TEST_NOD || !process.env.WII_WBFS_TEST_WIT
}, async t => {
  const { source, destination } = await folders(t);
  const nodtool = process.env.WII_WBFS_TEST_NOD;
  const ctx = { wit: createWit(process.env.WII_WBFS_TEST_WIT), nodtool };
  const exec = require('node:util').promisify(require('node:child_process').execFile);
  const gc = Buffer.alloc(0x8000);
  image('TEST01', 'Fixture Game').copy(gc);
  const iso = path.join(source, 'test.gcm');
  const rvz = path.join(source, 'test.rvz');
  await fs.writeFile(iso, gc);
  await exec(nodtool, ['convert', iso, rvz]);
  await fs.unlink(iso);
  const before = await fs.readFile(rvz);
  const prepared = await runLibrary({ mode: 'prepare', source, destination }, ctx);
  assert.equal(prepared.written, 1);
  assert.deepEqual(await fs.readFile(path.join(prepared.root, 'games', 'Fixture Game [TEST01]', 'game.iso')), gc);
  const report = await runLibrary({ mode: 'doctor', source: rvz }, ctx);
  assert.equal(report.findings[0].status, 'ok', report.findings[0].text);
  assert.deepEqual(await fs.readFile(rvz), before);
  await fs.writeFile(rvz, before.subarray(0, before.length - 1));
  const broken = await runLibrary({ mode: 'doctor', source: rvz }, ctx);
  assert.equal(broken.findings[0].status, 'error');
});

test('channel IDs stay stable and avoid previously allocated IDs', () => {
  const ids = new Map();
  const first = allocateID(ids, 'TEST01');
  assert.match(first, /^9[A-Z0-9]{3}$/);
  assert.equal(first, allocateID(ids, 'TEST01'));
  const otherIDs = new Map([['TEST02', first]]);
  assert.notEqual(first, allocateID(otherIDs, 'TEST01'));
});

test('packaged WIT converts a synthetic Wii ISO into WBFS in a Unicode path', {
  skip: !process.env.WII_WBFS_TEST_WIT
}, async t => {
  const { source, destination } = await folders(t);
  const wit = createWit(process.env.WII_WBFS_TEST_WIT);
  const bytes = Buffer.alloc(512 * 1024);
  bytes.write('WIIT01');
  bytes.writeUInt32BE(0x5d1c9ea3, 0x18);
  bytes.write('Fixture Wii', 0x20);
  await fs.writeFile(path.join(source, 'Образ Wii.iso'), bytes);
  const prepared = await runLibrary({ mode: 'prepare', source, destination }, { wit });
  assert.equal(prepared.written, 2);
  const wbfs = path.join(prepared.root, 'wbfs', 'Fixture Wii [WIIT01]', 'WIIT01.wbfs');
  assert.match(await wit('ID6', wbfs), /WIIT01/);
  const task = { mode: 'tiles', source: prepared.root };
  const ctx = { wit, makeTileBuilder: async (_key, _root, _source, route) => ({
    make: async game => { assert.equal(game.kind, 'wii'); return Buffer.from(route); },
    save: async () => {}
  }) };
  const old = path.join(prepared.root, 'wad', 'Wii Game Tiles', 'Fixture Wii [WIIT01].wad');
  await fs.mkdir(path.dirname(old), { recursive: true });
  await fs.writeFile(old, 'GX');
  for (const [storage, folder] of [['cfg-sd','CFG SD'], ['cfg-usb','CFG USB']]) {
    const outcome = await runLibrary({ ...task, storage }, ctx);
    assert.equal(outcome.tiles, 1);
    assert.equal(await fs.readFile(path.join(prepared.root, 'wad', folder, path.basename(old)), 'utf8'), storage);
    assert.equal((await runLibrary({ ...task, storage }, ctx)).tiles, 0);
    assert.equal(await fs.readFile(old, 'utf8'), 'GX');
  }
  await assert.rejects(runLibrary({ ...task, storage: 'typo' }, ctx), /загрузчик/);
});

test('packaged WIT sees standalone Windows ISO filenames', {
  skip: process.platform !== 'win32' || !process.env.WII_WBFS_TEST_WIT
}, async t => {
  const wit = createWit(process.env.WII_WBFS_TEST_WIT);
  const folder = await fs.mkdtemp(path.join(os.tmpdir(), 'wit-'));
  t.after(() => fs.rm(folder, { force: true, recursive: true }));
  const bytes = Buffer.alloc(512 * 1024);
  bytes.write('WITI01');
  bytes.writeUInt32BE(0x5d1c9ea3, 0x18);
  const result = [];
  for (const name of ['single.iso', 'with spaces [test] ~.iso', 'образы.iso']) {
    const iso = path.join(folder, name);
    const out = path.join(folder, 'target.wbfs');
    await fs.writeFile(iso, bytes);
    for (const args of [['ID6', iso], ['COPY', '--wbfs', '--esc=', iso, out]]) {
      try { result.push([name, args[0], (await wit(...args)).trim(), true]); }
      catch (error) { result.push([name, args[0], error.message, false]); }
    }
    await fs.rm(out, { force: true });
  }
  assert.ok(result.every(([, , , ok]) => ok), JSON.stringify(result, null, 2));
});

test('GameCube tiles refresh in place, keep the other device separate and refuse a different channel', async t => {
  const { source, destination, card } = await folders(t);
  const { root } = await runLibrary({ mode: 'prepare', source, destination }, { wit: unusedWit });
  function fixtureWad(device, art, channel) {
    const bytes = Buffer.alloc(640);
    bytes.writeUInt32BE(32);
    bytes.writeUInt32BE(556, 20);
    bytes.writeUInt32BE(0x10001, 64);
    bytes.writeUInt32BE(0x10001, 64 + 0x18c);
    bytes.write(channel, 64 + 0x190);
    bytes.writeUInt16BE(2, 64 + 0x1de);
    bytes.writeUInt16BE(1, 64 + 0x1e4 + 36 + 4);
    bytes.write(device, 64 + 0x1e4 + 36 + 16);
    bytes[639] = art;
    return bytes;
  }
  let channel = '9ABC', art = 0;
  const ctx = { wit: unusedWit, makeTileBuilder: async (_key, _root, _source, storage) => ({
    make: async () => fixtureWad(storage, art, channel), save: async () => {}
  }) };
  const task = { source: root, mode: 'tiles' };
  const transfer = { source: root, destination: card, mode: 'transfer', selected: ['gc:TEST01'] };
  await runLibrary(task, ctx);
  await runLibrary(transfer, ctx);
  art = 1;
  const update = await runLibrary(task, ctx);
  assert.equal(update.written, 0);
  assert.equal(update.tiles, 1);
  const rel = path.join('wad', 'Wii Game Tiles', 'Fixture Game [TEST01].wad');
  assert.deepEqual(await fs.readFile(path.join(root, rel)), fixtureWad('sd', 1, channel));
  assert.equal((await runLibrary(transfer, ctx)).tiles, 1);
  assert.deepEqual(await fs.readFile(path.join(card, rel)), fixtureWad('sd', 1, channel));
  await runLibrary({ ...task, storage: 'usb' }, ctx);
  assert.deepEqual(await fs.readFile(path.join(root, rel.replace('Wii Game Tiles', 'Wii Game Tiles USB'))), fixtureWad('usb', 1, channel));
  channel = '9XYZ';
  await assert.rejects(runLibrary(task, ctx), /Старая плитка сохранена/);
  assert.deepEqual(await fs.readFile(path.join(root, rel)), fixtureWad('sd', 1, '9ABC'));
});

test('doctor checks individual RAW files, saves folders and saves alongside games without writing', async t => {
  const { source, destination } = await folders(t);
  const ctx = { wit: unusedWit };
  const { root } = await runLibrary({ mode: 'prepare', source, destination }, ctx);
  const folder = path.join(root, 'saves');
  await fs.mkdir(folder);
  const file = path.join(folder, 'TEST.raw');
  const checkSave = async location => (await runLibrary({ source: location, mode: 'doctor' }, ctx)).findings;
  for (const blocks of [59, 251]) {
    const bytes = Buffer.alloc((blocks + 5) * 8192);
    bytes.writeUInt16BE(bytes.length / 131072, 0x22);
    for (const [start, end, offset] of [[0, 508, 508], [8192, 16380, 16380], [16384, 24572, 24572],
      [24580, 32768, 24576], [32772, 40960, 32768]]) {
      const sum = start === 0 ? bytes.length / 131072 : 0;
      bytes.writeUInt16BE(sum, offset);
      bytes.writeUInt16BE((((end - start) / 2) * 65535 - sum) & 65535, offset + 2);
    }
    await fs.writeFile(file, bytes);
    assert.match((await checkSave(file))[0].text, new RegExp(blocks + ' блоков'));
    assert.equal((await checkSave(folder))[0].status, 'ok');
    assert.match((await checkSave(root))[0].notes.join(' '), /TEST.raw/);
    bytes[0x2100] ^= 1;
    await fs.writeFile(file, bytes);
    assert.match((await checkSave(file))[0].text, /каталога 1\/2/);
    assert.equal((await checkSave(root))[0].status, 'error');
    assert.deepEqual(await fs.readFile(file), bytes);
  }
});
