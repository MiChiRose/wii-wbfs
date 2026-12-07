'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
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
