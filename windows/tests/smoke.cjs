'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');
const { promisify } = require('node:util');
const execFile = promisify(require('node:child_process').execFile);
const { _electron: electron } = require('playwright-core');

async function main() {
  const [, , appFolder, scratch] = process.argv;
  const source = path.join(scratch, 'Игры для проверки');
  const destination = path.join(scratch, 'Карта для проверки');
  await fs.mkdir(source);
  await fs.mkdir(destination);
  const sample = path.join(source, 'TEST.raw');
  await fs.writeFile(sample, 'short test file');
  const app = await electron.launch({
    executablePath: path.join(appFolder, 'Wii WBFS.exe'),
    args: ['--user-data-dir=' + path.join(scratch, 'test-profile')]
  });
  try {
    const page = await app.firstWindow();
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    const el = id => page.locator('#' + id);
    const tab = mode => page.locator('[data-mode="' + mode + '"]');
    await tab('prepare').and(page.locator('[aria-pressed=true]')).waitFor();

    const colors = new Set();
    for (const theme of ['green', 'wii', 'gameCube', 'wiiU']) {
      await el('theme').selectOption(theme);
      assert.equal(await page.locator('body').getAttribute('data-theme'), theme);
      colors.add(await page.locator('body').evaluate(body => getComputedStyle(body).backgroundColor));
    }
    assert.equal(colors.size, 4);
    await page.reload();
    await page.locator('body[data-theme=wiiU]').waitFor();

    await el('help').click();
    await page.locator('dialog[open] ol li').first().waitFor();
    await page.getByRole('button', { name: 'Понятно' }).click();
    assert.equal(await el('prompt').isVisible(), false);
    const headings = { tiles: 'Плитки для Wii', transfer: 'На SD-карту', sync: 'Обновить SD', doctor: 'Игровой доктор', prepare: 'Подготовка игр' };
    for (const [mode, heading] of Object.entries(headings)) {
      await tab(mode).click();
      assert.equal(await el('heading').innerText(), heading);
      assert.equal(await tab(mode).getAttribute('aria-pressed'), 'true');
    }

    async function pick(button, title, selection, field) {
      await Promise.all([
        execFile('pwsh.exe', ['-NoProfile', '-File', path.join(__dirname, 'pick.ps1'),
          '-OwnerId', String(app.process().pid), '-Title', title, '-Selection', selection], { timeout: 22000 }),
        el(button).click()
      ]);
      await page.waitForFunction(([id, value]) => document.getElementById(id).textContent === value, [field, selection], { timeout: 6000 });
    }
    await pick('source', 'Выбери папку с играми', source, 'source-path');
    await pick('destination', 'Выбери папку или накопитель', destination, 'destination-path');
    assert.ok(await el('run').isEnabled());
    await el('tiles').check();
    for (const [storage, folder] of [['usb', 'wad/Wii Game Tiles USB/'], ['sd', 'wad/Wii Game Tiles/']]) {
      await el('storage').selectOption(storage);
      assert.equal(await el('storage-path').innerText(), folder);
    }
    await tab('doctor').click();
    await pick('source-file', 'Выбери образ игры или карту памяти (.raw)', sample, 'source-path');
    await el('run').click();
    await page.locator('#findings [data-result=error]').waitFor();
    assert.match(await el('findings').innerText(), /TEST\.raw/);
    assert.deepEqual(errors, []);
    console.log('Packaged Windows UI passed: 4 themes, persisted theme, help, 5 modes, native source/destination/file dialogs, SD and USB, doctor report.');
  } finally {
    await app.close();
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
