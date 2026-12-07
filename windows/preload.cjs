'use strict';
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('wii', Object.freeze({
  openLibrary: () => ipcRenderer.invoke('open-library'),
  gameTitles: () => ipcRenderer.invoke('game-titles'),
  state: () => ipcRenderer.invoke('state'),
  pick: (kind, file) => ipcRenderer.invoke('pick', kind, file),
  run: options => ipcRenderer.invoke('run', options),
  cancel: () => ipcRenderer.invoke('cancel'),
  showResult: () => ipcRenderer.invoke('show-result'),
  onProgress: callback => ipcRenderer.on('progress', (_event, status) => callback(status))
}));
