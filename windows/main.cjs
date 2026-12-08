'use strict';

const { app, BrowserWindow, dialog, ipcMain, Menu, shell } = require('electron');
const fs = require('node:fs/promises');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { createWit } = require('./images.cjs');
const { runLibrary } = require('./library.cjs');
const { createTileBuilder, readKey } = require('./tiles.cjs');

const RESOURCES = app.isPackaged ? process.resourcesPath : path.resolve(__dirname, '../build/windows-dev');
const WIT = path.join(RESOURCES, 'wit', process.platform === 'win32' ? 'wit.exe' : 'wit');
const TILES = path.join(RESOURCES, 'Wii Tiles');
const titlesURL = 'https://www.gametdb.com/titles.txt?LANG=RU';
let titleRequest;
async function gameTitles() {
  const response = await fetch(titlesURL, { signal: AbortSignal.timeout(10000) });
  if (!response.ok) throw new Error('GameTDB недоступен.');
  const text = await response.text();
  const names = {};
  for (const line of text.split(/\r?\n/)) {
    const entry = /^([A-Z0-9]{6}) = (.{1,240})$/.exec(line);
    if (entry && entry[1] !== 'TITLES') names[entry[1]] = entry[2];
  }
  if (!Object.keys(names).length) throw new Error('GameTDB вернул пустой каталог.');
  return names;
}

const renderer = pathToFileURL(path.join(__dirname, 'index.html')).href;
const state = { source: null, destination: null, key: null };
let lastResult = null;
let active = null;
let closeAfterCancel = false;
let preferences = {};

async function loadPreferences() {
  const file = path.join(app.getPath('userData'), 'preferences.json');
  try {
    preferences = JSON.parse(await fs.readFile(file, 'utf8')) ?? {};
    if (typeof preferences.key === 'string') state.key = preferences.key;
  } catch { /* Defaults apply to a new installation. */ }
}

async function savePreferences() {
  const folder = app.getPath('userData');
  const file = path.join(folder, 'preferences.json');
  await fs.mkdir(folder, { recursive: true });
  await fs.writeFile(file + '.tmp', JSON.stringify(preferences), { encoding: 'utf8', mode: 0o600 });
  await fs.rename(file + '.tmp', file);
}

function resultError(error) {
  if (error?.code === 'ENOSPC') return 'На накопителе закончилось свободное место.';
  if (['EACCES', 'EPERM', 'EROFS'].includes(error?.code)) return 'Накопитель или папка недоступны для записи.';
  return error?.message || 'Неизвестная ошибка.';
}

function setupHandlers(window) {
  function handle(name, callback) {
    ipcMain.handle(name, async (event, ...args) => {
      if (event.sender !== window.webContents || event.senderFrame?.url !== renderer) {
        throw new Error('Команда получена не из окна приложения.');
      }
      return callback(...args);
    });
  }

  let library;
  handle('open-library', () => {
    if (active || library) return;
    library = require('./desk/electron.cjs').libraryWindow(window, {
      home: path.join(app.getPath('userData'),'Library'), wit: WIT, tiles: TILES
    });
    library.once('closed', () => { library = null; });
  });
  const cardTools = require('./cards.cjs');
  const { cardAction } = require('./desk/card.cjs');
  let connectedCards = [];
  handle('cards', async () => {
    connectedCards = await cardTools.discover();
    return connectedCards;
  });
  window.hookWindowMessage(0x219, () => window.webContents.send('cards-changed'));
  handle('card-action', async (action, id, arg = {}) => {
    if (active || library) throw Error('Дождись окончания операции.');
    const writing = action === 'remove' || action === 'check';
    const ctl = new AbortController();
    if (writing) active = ctl;
    try {
      const cards = writing ? await cardTools.discover() : connectedCards;
      const card = cards.find(c => c.id === id);
      if (!card) throw Error('Карта отключена.');
      return await cardAction({wit: WIT, tiles: TILES}, action, card.root, arg, ctl.signal);
    } finally {
      if (writing) {
        active = null;
        if (closeAfterCancel) setImmediate(() => window.close());
      }
    }
  });
  handle('game-titles', async () => {
    titleRequest ??= gameTitles().catch(() => { titleRequest = null; return {}; });
    return titleRequest;
  });
  handle('state', () => ({ ...state }));
  handle('pick', async (field, file = false) => {
    if (active || !['source', 'destination', 'key', 'import'].includes(field)) return { ...state };
    const properties = field === 'key' || (field === 'source' && file) ? ['openFile'] : ['openDirectory'];
    const titles = { source: file ? 'Выбери образ игры или карту памяти (.raw)' : 'Выбери папку с играми',
      import: 'Выбери папку с новыми играми', destination: 'Выбери папку или накопитель', key: 'Выбери keys.bin' };
    const selected = await dialog.showOpenDialog(window, {
      title: titles[field], properties,
      ...(field === 'key' ? { filters: [{ name: 'Ключ BootMii', extensions: ['bin'] }] } : {})
    });
    if (selected.canceled) return field === 'import' ? null : { ...state };
    const location = selected.filePaths[0];
    try {
      if (field === 'key') {
        await readKey(location);
        state.key = location;
        preferences.key = location;
        await savePreferences();
      } else {
        state[field === 'import' ? 'source' : field] = location;
        if (field === 'source') lastResult = null;
      }
      return { ...state };
    } catch (error) {
      return { ...state, error: resultError(error) };
    }
  });

  handle('run', async options => {
    if (library || active) return { status: 'error', message: 'Дождись окончания операции.' };
    const { mode, choice, selected } = options ?? {};
    let cardTarget;
    if (mode === 'sync') {
      cardTarget = (await cardTools.discover()).find(c => c.id === options.cardID);
      if (!cardTarget) return {status:'error', message:'Подключи выбранную карту.'};
    }
    const request = {
      ...state, mode, storage: options?.storage === 'usb' ? 'usb' : 'sd',
      destination: mode === 'prepare' ? state.destination ?? (state.source && path.dirname(state.source)) : cardTarget?.root ?? state.destination,
      createTiles: options?.tiles === true, verifyImages: options?.verify === true,
      choice: ['new', 'merge'].includes(choice) ? choice : undefined,
      selected: Array.isArray(selected) ? selected.filter(id => typeof id === 'string' && /^(wii|gc):[A-Z0-9]{6}$/.test(id)).slice(0, 10_000) : undefined
    };
    if (['prepare', 'transfer', 'sync'].includes(mode) && !request.destination) {
      return { status: 'error', message: 'Выбери, куда сохранить файлы.' };
    }
    const operation = new AbortController();
    const { signal } = operation;
    active = operation;
    lastResult = null;
    const wit = createWit(WIT, signal);
    try {
      const result = await runLibrary(request, {
        wit, signal, nodtool: path.join(RESOURCES, 'wit', 'nodtool.exe'),
        progress: (done, total, label) => window.webContents.send('progress', { done, total, label }),
        makeTileBuilder: (key, root, source, storage) =>
          createTileBuilder({ key, root, source, assets: TILES, storage, preferences, wit, signal })
      });
      if (result.status === 'done') {
        lastResult = result.root;
        try { await savePreferences(); } catch { /* The output is already committed. */ }
      }
      return result;
    } catch (error) {
      return signal.aborted ? { status: 'cancelled' } : { status: 'error', message: resultError(error) };
    } finally {
      active = null;
      if (closeAfterCancel) setImmediate(() => window.close());
    }
  });

  handle('cancel', () => { active?.abort(); });
  handle('show-result', () => lastResult ? shell.openPath(lastResult) : undefined);
}

async function openWindow() {
  await loadPreferences();
  Menu.setApplicationMenu(null);
  const window = new BrowserWindow({
    title: 'Wii WBFS', icon: path.join(__dirname, 'icon.png'), width: 1020, height: 680, minWidth: 740, minHeight: 520, show: false,
    backgroundColor: '#f1f6fa',
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      sandbox: true, contextIsolation: true, nodeIntegration: false
    }
  });
  app.on('second-instance', () => {
    if (window.isMinimized()) window.restore();
    window.focus();
  });
  window.on('close', event => {
    if (!active) return;
    event.preventDefault();
    closeAfterCancel = true;
    active.abort();
  });
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', event => event.preventDefault());
  setupHandlers(window);
  await window.loadFile(path.join(__dirname, 'index.html'));
  window.show();
}

if (app.requestSingleInstanceLock()) {
  app.whenReady().then(openWindow).catch(error => {
    dialog.showErrorBox('Wii WBFS', resultError(error));
    console.error(error);
    app.exit(1);
  });
} else {
  app.quit();
}
app.on('window-all-closed', () => app.quit());
