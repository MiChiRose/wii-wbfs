'use strict';
const { app, BrowserWindow, ipcMain, dialog, clipboard } = require('electron');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { operate } = require('./manager.cjs');

function libraryWindow(parent, env) {
  const index = path.join(__dirname, 'index.html');
  const win = new BrowserWindow({
    parent,
    modal: true,
    title: 'Моя Wii',
    width: 1024,
    height: 760,
    minWidth: 700,
    minHeight: 520,
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      sandbox: true,
      contextIsolation: true,
      nodeIntegration: false,
    },
  });
  let active;
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', (e) => e.preventDefault());
  win.on('close', (e) => {
    if (active) {
      e.preventDefault();
      active.abort();
    }
  });
  ipcMain.handle('library-action', async (e, cmd, arg = {}) => {
    if (e.sender !== win.webContents || e.senderFrame.url !== pathToFileURL(index).href)
      throw Error('Недопустимое окно.');
    if (cmd === 'cancel') {
      active?.abort();
      return;
    }
    if (active) throw Error('Дождись окончания операции.');
    const ctl = new AbortController();
    active = ctl;
    try {
      if (cmd === 'copy') {
        clipboard.writeText(String(arg.text).slice(0, 16000));
        return;
      }
      if (cmd === 'attach' || cmd === 'key') {
        const choice = await dialog.showOpenDialog(win, {
          title: cmd === 'key' ? 'Выбери keys.bin' : 'Выбери папку или корень накопителя',
          properties: [cmd === 'key' ? 'openFile' : 'openDirectory'],
        });
        if (choice.canceled) return;
        arg =
          cmd === 'key' ? { file: choice.filePaths[0] } : { role: arg.role, root: choice.filePaths[0] };
      }
      return await operate({ ...env, version: app.getVersion() }, cmd, arg, ctl.signal, (s) =>
        win.webContents.send('library-progress', s),
      );
    } catch (err) {
      return { error: err.message };
    } finally {
      active = null;
    }
  });
  win.on('closed', () => ipcMain.removeHandler('library-action'));
  win.loadFile(index);
  return win;
}
module.exports = { libraryWindow };
