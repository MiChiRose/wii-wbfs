'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const execFile = require('node:util').promisify(require('node:child_process').execFile);
const { cardAction } = require('./card.cjs');

test('card actions verify and remove only the selected game and preserve saves and siblings', async (t) => {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), 'wii-card-test-'));
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  const put = async (name, data) => {
    const file = path.join(root, name);
    await fs.mkdir(path.dirname(file), { recursive: true });
    await fs.writeFile(file, data);
  };
  const args = (g) => ({ ...g, token: list.token });
  for (const [title, id] of [
    ['Underground', 'GNDE69'],
    ['Underground 2', 'GUGE69'],
  ]) {
    const header = Buffer.alloc(128);
    header.write(id);
    header.writeUInt32BE(0xc2339f3d, 28);
    await put('games/' + title + '/game.iso', header);
    if (id === 'GNDE69') {
      header[6] = 1;
      await put('games/' + title + '/disc2.iso', header);
    }
  }
  await put('games/Underground/notes.txt', 'keep');
  await put('saves/GNDE.raw', 'save');
  await put('wad/Wii Game Tiles/Underground.wad', 'wad');
  for (const ext of ['.wbfs', '.wbf1', '.wbf2']) await put('wbfs/ABCE01' + ext, 'split');
  const act = (op, arg) => cardAction({ wit: process.env.WII_WBFS_TEST_WIT }, op, root, arg);
  let list = await act('list');
  assert.equal(list.games.length, 3);
  const first = list.games.find((g) => g.code === 'GNDE69');
  assert.equal(first.bytes, 256);
  const result = await act('check', args(first));
  assert.ok(result.text.includes('game.iso') && result.text.includes('disc2.iso'));
  const split = list.games.find((g) => g.kind === 'wii');
  await put('wbfs/ABCE01.wbf2', 'replaced');
  await assert.rejects(act('remove', args(split)), /изменились/);
  await assert.rejects(act('remove', { ...args(first), folder: 'games/..' }));
  await act('remove', args(first));
  for (const f of [
    'games/Underground/notes.txt',
    'games/Underground 2/game.iso',
    'saves/GNDE.raw',
    'wad/Wii Game Tiles/Underground.wad',
  ])
    await fs.access(path.join(root, f));
  assert.deepEqual(await fs.readdir(path.join(root, 'games/Underground')), ['notes.txt']);
  list = await act('list');
  await act('remove', args(list.games.find((g) => g.kind === 'wii')));
  assert.deepEqual(await fs.readdir(path.join(root, 'wbfs')), []);
  assert.equal((await act('list')).games.length, 1);
});

test('macOS can remove a locked GameCube image after removing another game', { skip: process.platform !== 'darwin' }, async (t) => {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), 'wii-locked-image-'));
  const first = 'games/Carbon/game.iso';
  const second = 'games/Underground 2/game.iso';
  const locked = path.join(root, second);
  t.after(async () => {
    if ((await fs.stat(locked).catch(() => null))?.isFile()) await execFile('/usr/bin/chflags', ['nouchg', locked]);
    await fs.rm(root, { recursive: true, force: true });
  });
  for (const file of [first, second, 'saves/GUGE.raw']) {
    await fs.mkdir(path.dirname(path.join(root, file)), { recursive: true });
    await fs.writeFile(path.join(root, file), 'fixture');
  }
  await execFile('/usr/bin/chflags', ['uchg', locked]);
  for (const image of [first, second]) {
    const list = await cardAction({}, 'list', root);
    const game = list.games.find(g => g.images.includes(image));
    await cardAction({}, 'remove', root, { token: list.token, folder: game.folder, key: game.key });
  }
  assert.equal((await cardAction({}, 'list', root)).games.length, 0);
  assert.equal(await fs.readFile(path.join(root, 'saves/GUGE.raw'), 'utf8'), 'fixture');
});
