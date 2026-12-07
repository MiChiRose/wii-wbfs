'use strict';
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('libraryHost', {
  call: (cmd, arg) => ipcRenderer.invoke('library-action', cmd, arg),
  onProgress: (fn) => ipcRenderer.on('library-progress', (_, s) => fn(s)),
});
