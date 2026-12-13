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
    const headings = { tiles: 'Плитки для Wii', doctor: 'Игровой доктор', prepare: 'Подготовка игр' };
    for (const [mode, heading] of Object.entries(headings)) {
      await tab(mode).click();
      assert.equal(await el('heading').innerText(), heading);
      assert.equal(await tab(mode).getAttribute('aria-pressed'), 'true');
    }

    // Supply the mounted-volume inventory to the native process. All card files
    // and all renderer/IPC actions below still go through the production paths.
    const mockRoot = path.join(scratch, 'WII-SD');
    const mockGame = path.join(mockRoot, 'games', 'I-Ninja [GNJEAF]');
    await fs.mkdir(mockGame, { recursive: true });
    await fs.writeFile(path.join(mockGame, 'game.iso'), Buffer.alloc(128));
    await app.evaluate(({app}, root) => {
      const provider = process.getBuiltinModule('module').createRequire(app.getAppPath() + '/main.cjs')('./cards.cjs');
      provider.discover = async () => [{id:'fixture-card',root,name:'WII-SD'}];
    }, mockRoot);
    await page.evaluate(() => detectCards());
    await tab('transfer').click();
    assert.equal(await el('heading').innerText(), 'На накопитель');
    await tab('sync').click();
    await el('installed-games').getByText('I-Ninja', {exact:true}).waitFor();
    assert.equal(await el('locations').isVisible(), false);
    await el('installed-games').getByRole('button',{name:'Проверить'}).click();
    await page.waitForFunction(()=>!busy && document.getElementById('status').textContent.includes('game.iso'));
    await el('installed-games').getByRole('button',{name:'Удалить…'}).click();
    await page.getByRole('button',{name:'Отмена', exact:true}).last().click();
    await fs.access(path.join(mockGame, 'game.iso'));
    await el('installed-games').getByRole('button',{name:'Удалить…'}).click();
    await page.getByRole('button',{name:'Удалить образ', exact:true}).click();
    await page.waitForFunction(()=>document.getElementById('card-count').textContent.includes('Игр: 0'));
    await app.evaluate(({app}) => {
      process.getBuiltinModule('module').createRequire(app.getAppPath() + '/main.cjs')('./cards.cjs').discover = async () => [];
    });
    await page.evaluate(() => detectCards());
    assert.equal(await tab('sync').isVisible(), false);
    assert.equal(await tab('transfer').isVisible(), false);
    async function pick(button, title, selection, field) {
      // Exercise the real native dialog, including cancellation. Then supply a
      // deterministic selection through the same handler on the next click.
      await app.evaluate(({ dialog }) => {
        const open = dialog.showOpenDialog;
        globalThis.testPickerClosed = false;
        dialog.showOpenDialog = async (...args) => {
          dialog.showOpenDialog = open;
          const result = await open.call(dialog, ...args);
          globalThis.testPickerClosed = result.canceled;
          return result;
        };
      });
      await Promise.all([
        execFile('pwsh.exe', ['-NoProfile', '-File', path.join(__dirname, 'close-picker.ps1'),
          '-Title', title], { timeout: 22000 }),
        el(button).click()
      ]);
      const deadline = Date.now() + 6000;
      while (!await app.evaluate(() => globalThis.testPickerClosed)) {
        if (Date.now() > deadline) throw Error('Native picker failed to cancel: ' + title);
        await new Promise(resolve => setTimeout(resolve, 50));
      }
      await app.evaluate(({ dialog }, selected) => {
        const open = dialog.showOpenDialog;
        dialog.showOpenDialog = async () => {
          dialog.showOpenDialog = open;
          return { canceled: false, filePaths: [selected] };
        };
      }, selection);
      await el(button).click();
      await page.waitForFunction(([id, value]) => document.getElementById(id).textContent === value, [field, selection], { timeout: 6000 });
    }
    await pick('source', 'Выбери папку с играми', source, 'source-path');
    await pick('destination', 'Выбери папку или накопитель', destination, 'destination-path');
    assert.ok(await el('run').isEnabled());
    await el('tiles').check();
    for (const [route, folder] of [['cfg-sd', 'CFG SD'], ['cfg-usb', 'CFG USB']]) {
      await el('storage').selectOption(route);
      assert.ok((await el('storage-path').innerText()).startsWith('wad/' + folder + '/'));
    }
    for (const [storage, folder] of [['usb', 'wad/Wii Game Tiles USB/'], ['sd', 'wad/Wii Game Tiles/']]) {
      await el('storage').selectOption(storage);
      assert.equal(await el('storage-path').innerText(), folder);
    }
    await el('tiles').uncheck();
    const modal = page.locator('dialog[open]');
    await page.evaluate(() => chooseGames({ overCapacity: true, available: 10, games: [
      { id: 'gc:GBIG01', title: 'Big', bytes: 9 },
      { id: 'gc:GMID01', title: 'Medium', bytes: 6 },
      { id: 'gc:GMIN01', title: 'Small', bytes: 4 },
      { id: 'gc:GDON01', title: 'Ready', bytes: 0 }
    ] }, {}));
    await modal.getByLabel('Статус переноса').selectOption('pending');
    await modal.getByRole('button', { name: 'Подобрать по месту' }).click();
    assert.deepEqual(await modal.locator('.choices input:checked').evaluateAll(inputs => inputs.map(el => el.value)),
      ['gc:GMID01', 'gc:GMIN01', 'gc:GDON01']);
    assert.ok(await modal.getByRole('button', { name: 'Далее' }).isEnabled());
    await modal.getByRole('button', { name: 'Отмена' }).click();
    for (const [id, title] of [['GAAE01', 'First Game'], ['GBBE01', 'Second Game']]) {
      const folder = path.join(source, 'games', title + ' [' + id + ']');
      await fs.mkdir(folder, { recursive: true });
      const header = Buffer.alloc(0x8000);
      header.write(id);
      header.writeUInt32BE(0xc2339f3d, 0x1c);
      header.write(title, 0x20);
      await fs.writeFile(path.join(folder, 'game.iso'), header);
      if (id === 'GAAE01') {
        const installed = path.join(destination, path.relative(source, folder));
        await fs.mkdir(installed, { recursive: true });
        header[0x7fff] = 1;
        await fs.writeFile(path.join(installed, 'game.iso'), header);
      }
    }
    await app.evaluate(({app}, root) => {
      process.getBuiltinModule('module').createRequire(app.getAppPath() + '/main.cjs')('./cards.cjs').discover =
        async () => [{id:'fixture-usb',root,name:'USB'}];
    }, mockRoot);
    await page.evaluate(() => detectCards());
    await tab('transfer').click();
    await el('run').click();
    await modal.getByText('Игры для переноса', { exact: true }).waitFor();
    await modal.getByLabel('Статус переноса').selectOption('different');
    assert.ok(await modal.locator('.choices input:visible').isDisabled());
    await modal.getByRole('button', { name: 'Выбрать показанные' }).click();
    assert.equal(await modal.locator('.choices input:visible:checked').count(), 0);
    await modal.getByLabel('Статус переноса').selectOption('all');
    assert.equal(await modal.locator('img').count(), 0);
    await modal.getByRole('button', { name: 'Снять показанные' }).click();
    assert.ok(await modal.getByRole('button', { name: 'Далее' }).isDisabled());
    await modal.getByRole('searchbox').fill('gbbe01');
    await modal.getByRole('button', { name: 'Выбрать показанные' }).click();
    await modal.getByRole('searchbox').fill('');
    assert.equal(await modal.locator('.choices input:checked').count(), 1);
    await page.route('https://art.gametdb.com/**', route => route.fulfill({ status: 404, body: '' }));
    await app.evaluate(() => {
      const originalFetch = globalThis.fetch;
      globalThis.fetch = (url, ...options) => String(url) === 'https://www.gametdb.com/titles.txt?LANG=RU'
        ? Promise.resolve(new Response('GBBE01 = Каталог GameTDB\r\n'))
        : originalFetch(url, ...options);
    });
    await modal.getByLabel('Названия и обложки GameTDB').check();
    await modal.getByText('Каталог GameTDB', { exact: true }).waitFor();
    await modal.getByRole('searchbox').fill('second game');
    assert.ok(await modal.getByText('Каталог GameTDB', { exact: true }).isVisible());
    await modal.getByRole('button', { name: 'Далее' }).click();
    await el('show-result').waitFor();
    assert.deepEqual((await fs.readdir(path.join(destination, 'games'))).sort(), ['First Game [GAAE01]', 'Second Game [GBBE01]']);
    assert.equal((await fs.readFile(path.join(destination, 'games', 'First Game [GAAE01]', 'game.iso')))[0x7fff], 1);
    await tab('doctor').click();
    await pick('source-file', 'Выбери образ игры или карту памяти (.raw)', sample, 'source-path');
    await el('run').click();
    await page.locator('#findings [data-result=error]').waitFor();
    assert.match(await el('findings').innerText(), /TEST\.raw/);
    const opened = app.waitForEvent('window', { timeout: 12000 });
    await el('open-library').click();
    const desk = await opened;
    desk.on('pageerror', error => errors.push(error.message));
    await desk.locator('#status').getByText('Готово', {exact:true}).waitFor({timeout:12000});
    await app.evaluate(({ dialog }, selected) => {
      const original=dialog.showOpenDialog;
      dialog.showOpenDialog=async()=>{dialog.showOpenDialog=original;return {canceled:false,filePaths:[selected]};};
    },source);
    await desk.locator('#library').click();
    await desk.locator('#catalog').getByText('Second Game',{exact:true}).waitFor({timeout:12000});
    await desk.locator('#search').fill('GBBE01');
    await desk.locator('#catalog').getByRole('button',{name:'Подробнее'}).click();
    await desk.getByRole('textbox',{name:'Своё название'}).fill('Тестовая версия');
    await desk.getByRole('button',{name:'Сохранить',exact:true}).click();
    await desk.locator('#catalog').getByText('Тестовая версия',{exact:true}).waitFor();
    await desk.getByRole('button',{name:'Перенос',exact:true}).click();
    await desk.getByRole('heading',{name:'План переноса'}).waitFor();
    await desk.close();
    assert.deepEqual(errors, []);
    console.log('Packaged Windows UI passed: 4 themes, persisted theme, help, 5 modes, native source/destination/file dialogs, SD and USB, doctor report.');
  } finally {
    await app.close();
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
