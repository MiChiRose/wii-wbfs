'use strict';
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('wii', Object.freeze({
  cards: () => ipcRenderer.invoke('cards'),
  onCardsChanged: fn => ipcRenderer.on('cards-changed', fn),
  cardAction: (action,id,arg) => ipcRenderer.invoke('card-action',action,id,arg),
  openLibrary: () => ipcRenderer.invoke('open-library'),
  gameTitles: () => ipcRenderer.invoke('game-titles'),
  state: () => ipcRenderer.invoke('state'),
  pick: (kind, file) => ipcRenderer.invoke('pick', kind, file),
  run: options => ipcRenderer.invoke('run', options),
  cancel: () => ipcRenderer.invoke('cancel'),
  showResult: () => ipcRenderer.invoke('show-result'),
  onProgress: callback => ipcRenderer.on('progress', (_event, status) => callback(status))
}));
