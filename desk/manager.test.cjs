'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { operate } = require('./manager.cjs');
const { probe, hash, verifiedCopy } = require('./disk.cjs');
const { texture } = require('./preview.cjs');
async function fixture(t) {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), 'wii-desk-'));
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  const env = { home: path.join(root, 'app'), wit: process.env.WII_WBFS_TEST_WIT, version: 'test' };
  const call = (cmd, arg) => operate(env, cmd, arg);
  const dirs = {},
    ids = {};
  for (const role of ['library', 'sd', 'usb']) {
    dirs[role] = path.join(root, role);
    await fs.mkdir(dirs[role]);
    if (role === 'library') {
      for (const [id, title] of [
        ['GNJEAF', 'I-Ninja'],
        ['GZLE01', 'Zelda'],
      ]) {
        const dir = path.join(dirs.library, 'games', title + ' [' + id + ']');
        await fs.mkdir(dir, { recursive: true });
        const b = Buffer.alloc(32768);
        b.write(id);
        b.writeUInt32BE(0xc2339f3d, 28);
        b.write(title, 32);
        await fs.writeFile(path.join(dir, 'game.iso'), b);
      }
    }
    ids[role] = (await call('attach', { role, root: dirs[role] })).details[0];
  }
  const gs = (await call('state')).state.devices[0].games;
  return { root, env, call, dirs, ids, gs };
}
test('durable two-device queue, disconnect, readback and privacy report', async (t) => {
  const { call, dirs, ids, gs } = await fixture(t);
  const [a, b] = gs;
  await call('note', { key: a.key, title: 'Русская версия', tags: 'Вдвоём' });
  await call('plan', {
    jobs: [
      { key: a.key, to: ids.sd },
      { key: b.key, to: ids.usb },
    ],
  });
  await fs.rename(dirs.usb, dirs.usb + '-away');
  await assert.rejects(call('resume'), /Подключи/);
  let { state } = await call('state');
  assert.deepEqual(
    state.queue.map((j) => j.done),
    [true, false],
  );
  assert.equal(state.notes[a.key].tags, 'Вдвоём');
  await call('attach', { role: 'usb', root: dirs.usb + '-away' });
  await call('resume');
  await call('readback', { device: ids.sd });
  ({ state } = await call('state'));
  assert.ok(state.queue.every((j) => j.done));
  assert.equal(state.devices.find((d) => d.uuid === ids.sd).games[0].id, a.id);
  assert.equal((await call('compare', { key: a.key })).details.length, 2);
  const report = (await call('support', { key: a.key, symptom: 'Зависание' })).details.join('\n');
  assert.ok(report.includes(a.id));
  assert.ok(!report.includes(dirs.library));
  const file = path.join(dirs.sd, a.files[0].rel);
  const bytes = await fs.readFile(file);
  bytes[400] ^= 1;
  await fs.writeFile(file, bytes);
  await assert.rejects(call('readback', { device: ids.sd }), /сумма отличается/);
});
test('another card at the same mount point cannot receive the original queue', async (t) => {
  const { call, dirs, ids, gs } = await fixture(t);
  await call('plan', { jobs: [{ key: gs[0].key, to: ids.sd }] });
  await fs.rename(dirs.sd, dirs.sd + '-original');
  await fs.mkdir(dirs.sd);
  const other = (await call('attach', { role: 'sd', root: dirs.sd })).details[0];
  assert.notEqual(other, ids.sd);
  assert.ok(!(await call('connections')).live.includes(ids.sd));
  await assert.rejects(call('resume'), /Подключи/);
  assert.deepEqual(await fs.readdir(dirs.sd), ['.wii-wbfs-device']);
  await call('attach', { role: 'sd', root: dirs.sd + '-original' });
  await call('resume');
  assert.deepEqual(await fs.readdir(dirs.sd), ['.wii-wbfs-device']);
});
test('snapshot changed saves, preserve current save on restore and archive only the selected game', async (t) => {
  const { call, dirs, ids, gs } = await fixture(t);
  await call('plan', { jobs: gs.map((g) => ({ key: g.key, to: ids.sd })) });
  await call('resume');
  await fs.mkdir(path.join(dirs.sd, 'saves'));
  const save = path.join(dirs.sd, 'saves', 'GNJE.raw');
  await fs.writeFile(save, 'A');
  const old = (await call('backup', { device: ids.sd })).state.backups[0];
  await call('backup', { device: ids.sd });
  await fs.writeFile(save, 'B');
  const restored = await call('restore', { backup: old.key });
  assert.equal(restored.state.backups.length, 2);
  assert.equal(await fs.readFile(save, 'utf8'), 'A');
  const sd = restored.state.devices.find((d) => d.uuid === ids.sd);
  const out = await call('archive', { key: sd.games[0].key });
  assert.equal(out.state.devices.find((d) => d.uuid === ids.sd).games.length, 1);
  assert.equal(out.state.devices.at(-1).games[0].id, sd.games[0].id);
  assert.equal(await fs.readFile(save, 'utf8'), 'A');
});
test('bounded free-space probe and verified copies preserve unrelated files', async (t) => {
  const { dirs } = await fixture(t);
  const f = path.join(dirs.sd, 'keep');
  await fs.writeFile(f, 'test');
  const result = await probe(dirs.sd, 200000, undefined, () => {});
  assert.equal(result.written, 200000);
  assert.equal(result.read, result.written);
  assert.deepEqual((await fs.readdir(dirs.sd)).sort(), ['.wii-wbfs-device', 'keep']);
  await fs.writeFile(path.join(dirs.usb, 'keep'), 'other');
  await assert.rejects(verifiedCopy(f, dirs.usb, 'keep', await hash(f)), /другая версия/);
  assert.equal(await fs.readFile(path.join(dirs.usb, 'keep'), 'utf8'), 'other');
});
test('decodes real GX RGBA8 tile layout and rejects truncated data', () => {
  const tpl = Buffer.alloc(64 + 64);
  tpl.writeUInt32BE(0x20af30);
  tpl.writeUInt32BE(12, 8);
  tpl.writeUInt32BE(20, 12);
  tpl.writeUInt16BE(4, 20);
  tpl.writeUInt16BE(4, 22);
  tpl.writeUInt32BE(6, 24);
  tpl.writeUInt32BE(64, 28);
  tpl[64] = 255;
  tpl[65] = 9;
  tpl[96] = 8;
  tpl[97] = 7;
  assert.deepEqual([...Buffer.from(texture(tpl).data, 'base64').subarray(0, 4)], [9, 8, 7, 255]);
  assert.equal(texture(tpl.subarray(0, 84)), undefined);
});
