'use strict';
const fs = require('node:fs/promises');
const path = require('node:path');

async function inspectSave(file) {
  const handle = await fs.open(file, 'r');
  try {
    const { size } = await handle.stat();
    if (![512, 1024, 2048, 4096, 8192, 16384].includes(size / 1024)) throw new Error('неподдерживаемый размер файла');
    const tables = Buffer.alloc(0xa000);
    if ((await handle.read(tables, 0, tables.length, 0)).bytesRead !== tables.length) throw new Error('не удалось прочитать служебные таблицы');
    function valid(start, end, offset) {
      let sum = 0, inverse = 0;
      for (let i = start; i < end; i += 2) {
        const word = tables.readUInt16BE(i);
        sum += word;
        inverse += 0xffff ^ word;
      }
      const stored = n => (n & 0xffff) === 0xffff ? 0 : n & 0xffff;
      return tables.readUInt16BE(offset) === stored(sum) && tables.readUInt16BE(offset + 2) === stored(inverse);
    }
    if (tables.readUInt16BE(0x22) !== size / 131072 || !valid(0, 0x1fc, 0x1fc)) throw new Error('повреждён заголовок карты памяти');
    const dirs = [0x2000, 0x4000].filter(p => valid(p, p + 0x1ffc, p + 0x1ffc));
    const bats = [0x6000, 0x8000].filter(p => valid(p + 4, p + 0x2000, p));
    if (dirs.length !== 2 || bats.length !== 2) {
      throw new Error(`исправных копий каталога ${dirs.length}/2, таблицы блоков ${bats.length}/2`);
    }
    return `${size / 8192 - 5} блоков. Заголовок и обе копии служебных таблиц прошли проверку.`;
  } finally { await handle.close(); }
}

async function saveNote(image) {
  const games = path.dirname(path.dirname(image.file));
  if (path.basename(games).toLowerCase() !== 'games') return '';
  const folder = path.join(path.dirname(games), 'saves');
  const name = image.id.slice(0, 4) + '.raw';
  try {
    const stat = await fs.lstat(folder);
    if (!stat.isDirectory() || stat.isSymbolicLink()) throw new Error('проверь папку saves');
  } catch (error) { if (error.code === 'ENOENT') return ''; throw error; }
  const file = path.join(folder, name);
  try {
    const stat = await fs.lstat(file);
    if (!stat.isFile() || stat.isSymbolicLink()) throw new Error('ожидался обычный файл сохранения');
    return name + ' · ' + await inspectSave(file);
  } catch (error) {
    if (error.code === 'ENOENT') return 'Индивидуальная карта ' + name + ' отсутствует.';
    throw new Error(name + ': ' + error.message);
  }
}
module.exports = { inspectSave, saveNote };
