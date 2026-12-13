'use strict';

const get = id => document.getElementById(id);
const modes = {
  prepare: ['Подготовка игр', 'Собери папку с играми Wii и GameCube для своей консоли.', 'Преобразовать'],
  tiles: ['Плитки для Wii', 'Создай плитки или обнови картинки GameCube в готовой папке с играми.', 'Создать плитки'],
  transfer: ['На накопитель', 'Перенеси готовую библиотеку на SD-карту или USB-накопитель.', 'Скопировать на накопитель'],
  sync: ['Игры на накопителе', 'Проверь игру или освободи место на подключённом накопителе.', 'Обновить накопитель'],
  doctor: ['Игровой доктор', 'Выбери папку с играми, папку saves или отдельную карту памяти (.raw).', 'Проверить']
};
const prompts = get('prompt');
const tabButtons = [...document.querySelectorAll('[data-mode]')];
let paths = {};
let currentCard = null, importing = false;
let mode = 'prepare';
let busy = false;
let folderResult = false;
let progressLabel = '';

function setStatus(text, failure = false) {
  get('status').textContent = text;
  get('status').classList.toggle('error', failure);
}

function showPath(name, value, placeholder) {
  get(name).textContent = value || placeholder;
  get(name).title = value || '';
}

function draw() {
  const [title, description, action] = modes[mode];
  get('heading').textContent = title;
  get('description').textContent = description;
  get('run').textContent = action;
  for (const button of tabButtons) button.setAttribute('aria-pressed', String(button.dataset.mode === mode));
  const file = mode === 'doctor';
  const card = mode === 'transfer' || mode === 'sync';
  const installed = mode === 'sync';
  get('installed').hidden = !installed;
  get('locations').hidden = installed;
  get('run').hidden = installed && !importing;
  get('card-import').textContent = importing ? 'К списку игр' : 'Добавить игры…';
  for (const id of ['card-import','card-refresh','card-choice']) get(id).disabled = busy;
  get('location-title').textContent = file ? 'Что проверить' : 'Папки';
  get('source-label').textContent = file ? 'Образ, сохранения или папка' : mode === 'transfer' || mode === 'tiles' ? 'Готовая папка' : 'Исходная папка';
  get('source-file').hidden = !file;
  get('destination-row').hidden = file || mode === 'tiles';
  get('destination-label').textContent = card ? 'SD-карта или USB' : 'Куда сохранить';
  showPath('source-path', paths.source, file ? 'Файл или папка с играми' : 'Папка с играми');
  showPath('destination-path', paths.destination, card ? 'Корень карты или USB-накопителя' : 'Рядом с исходной папкой');
  showPath('key-path', paths.key, 'Приложение ищет его и на карте');
  get('options').hidden = file || (installed && !importing);
  get('verify-row').hidden = mode !== 'prepare';
  get('tiles-row').hidden = mode === 'tiles';
  get('storage-row').hidden = mode === 'prepare' && !get('tiles').checked;
  get('storage').disabled = busy;
  const route = get('storage').value;
  const folders = { sd: 'Wii Game Tiles', usb: 'Wii Game Tiles USB', 'cfg-sd': 'CFG SD', 'cfg-usb': 'CFG USB' };
  get('storage-path').textContent = 'wad/' + folders[route] + '/' +
    (route.startsWith('cfg-') ? ' · Только Wii, FAT1. Нужен apps/USBLoader/boot.dol. Для GameCube выбери GX.' : '');
  get('key-row').hidden = mode !== 'tiles' && !get('tiles').checked;
  get('run').disabled = busy || !paths.source || (card && !(installed ? currentCard : paths.destination));
  get('cancel').hidden = !busy;
  get('progress').hidden = !busy;
  get('show-result').hidden = busy || !folderResult;
  for (const button of [...tabButtons, 'source', 'source-file', 'destination', 'key', 'verify', 'tiles'].map(value =>
    typeof value === 'string' ? get(value) : value)) button.disabled = busy;
}

async function pick(field, file = false) {
  paths = await window.wii.pick(field, file);
  if (paths.error) setStatus(paths.error, true);
  else if (paths.source) setStatus('Готово к запуску.');
  if (field === 'source') {
    folderResult = false;
    get('findings-section').hidden = true;
  }
  draw();
  return !paths.error;
}

function showPrompt(title, explanation, buttons) {
  get('dialog-title').textContent = title;
  get('dialog-text').textContent = explanation;
  const content = get('dialog-content');
  const actions = get('dialog-actions');
  content.replaceChildren();
  actions.replaceChildren();
  const created = buttons.map(info => {
    const button = document.createElement('button');
    button.textContent = info.label;
    if (info.primary) button.className = 'primary';
    button.addEventListener('click', () => {
      prompts.close();
      info.run?.();
    });
    actions.append(button);
    return button;
  });
  prompts.showModal();
  return { content, buttons: created };
}

const units = bytes => new Intl.NumberFormat('ru', {
  style: 'unit', unit: bytes >= 1e9 ? 'gigabyte' : 'megabyte', maximumFractionDigits: 2
}).format(bytes / (bytes >= 1e9 ? 1e9 : 1e6));

function chooseGames(result, previous) {
  const checked = new Set(result.games.filter(game => !game.differentImage).map(game => game.id));
  const wrapper = showPrompt(result.overCapacity ? 'На карте не хватает места' : 'Игры для переноса', `Свободно ${units(result.available)}. Отметь игры, которые хочешь перенести.`, [
    { label: 'Отмена' }, { label: 'Далее', primary: true, run: () => run({ ...previous, selected: [...checked] }) }
  ]);
  const search = document.createElement('input');
  search.type = 'search';
  search.placeholder = 'Поиск по названию, ID или консоли';
  search.setAttribute('aria-label', search.placeholder);
  const controls = document.createElement('div');
  controls.className = 'choice-tools';
  const status = document.createElement('select');
  status.setAttribute('aria-label', 'Статус переноса');
  for (const [value, label] of [['all', 'Все игры'], ['pending', 'К записи'], ['ready', 'Уже на карте'], ['different', 'Другой образ']]) {
    status.add(new Option(label, value));
  }
  controls.append(status);
  const coverOption = document.createElement('label');
  const covers = document.createElement('input');
  covers.type = 'checkbox';
  coverOption.append(covers, ' Названия и обложки GameTDB');
  const list = document.createElement('div');
  list.className = 'choices';
  covers.addEventListener('change', async () => {
    for (const row of list.children) {
      const existing = row.querySelector('img');
      if (!covers.checked) {
        existing?.remove();
        continue;
      }
      const image = document.createElement('img');
      image.alt = '';
      image.width = 36;
      image.height = 50;
      image.loading = 'lazy';
      image.referrerPolicy = 'no-referrer';
      const id = row.querySelector('input').value.split(':')[1];
      const region = { E: 'US', J: 'JA' }[id[3]] || 'EN';
      image.addEventListener('error', () => image.remove(), { once: true });
      image.src = `https://art.gametdb.com/wii/cover/${region}/${id}.png`;
      row.querySelector('input').after(image);
    }
    const titles = covers.checked ? await window.wii.gameTitles().catch(() => ({})) : {};
    for (const row of list.children) {
      const label = row.querySelector('.game-title');
      const id = row.querySelector('input').value.split(':')[1];
      label.textContent = (covers.checked && titles[id]) || label.dataset.original;
    }
    filterGames();
  });
  const message = document.createElement('p');
  message.setAttribute('role', 'status');
  const fit = document.createElement('button');
  fit.textContent = 'Подобрать по месту';
  fit.addEventListener('click', () => {
    let remaining = result.available;
    for (const game of [...result.games].sort((a, b) => a.bytes - b.bytes || a.id.localeCompare(b.id))) {
      if (!checked.has(game.id)) continue;
      if (game.bytes <= remaining) remaining -= game.bytes;
      else checked.delete(game.id);
    }
    for (const input of list.querySelectorAll('input')) input.checked = checked.has(input.value);
    update();
  });
  function update() {
    const needed = result.games.filter(game => checked.has(game.id)).reduce((total, game) => total + game.bytes, 0);
    message.textContent = `Выбрано игр: ${checked.size} · ${units(needed)} из ${units(result.available)}.`;
    fit.hidden = needed <= result.available;
    if (!fit.hidden) message.textContent += ` Сними игры ещё на ${units(needed - result.available)}.`;
    wrapper.buttons[1].disabled = !checked.size || needed > result.available;
  }
  for (const game of result.games) {
    const row = document.createElement('label');
    const checkbox = document.createElement('input');
    checkbox.type = 'checkbox';
    checkbox.checked = checked.has(game.id);
    checkbox.disabled = game.differentImage;
    row.dataset.status = game.differentImage ? 'different' : (game.bytes ? 'pending' : 'ready');
    checkbox.addEventListener('change', () => {
      if (checkbox.checked) checked.add(game.id);
      else checked.delete(game.id);
      update();
    });
    const [kind, id] = game.id.split(':');
    const title = document.createElement('span');
    title.className = 'game-title';
    title.dataset.original = game.title;
    title.textContent = game.title;
    const detail = game.differentImage ? 'Другой образ' : (game.bytes ? units(game.bytes) : 'Уже на карте');
    row.append(checkbox, title, ` · ${kind === 'gc' ? 'GameCube' : 'Wii'} · ${id} · ${detail}`);
    checkbox.value = game.id;
    list.append(row);
  }
  const empty = document.createElement('p');
  empty.textContent = 'По этому запросу игр нет';
  function filterGames() {
    const query = search.value.trim().toLocaleLowerCase('ru');
    for (const row of list.children) {
      const text = row.textContent + ' ' + row.querySelector('.game-title').dataset.original;
      row.hidden = (status.value !== 'all' && row.dataset.status !== status.value) || !text.toLocaleLowerCase('ru').includes(query);
    }
    empty.hidden = Boolean(list.querySelector('label:not([hidden])'));
  }
  search.addEventListener('input', filterGames);
  status.addEventListener('change', filterGames);
  for (const [label, select] of [['Выбрать показанные', true], ['Снять показанные', false]]) {
    const button = document.createElement('button');
    button.textContent = label;
    button.addEventListener('click', () => {
      for (const row of list.children) {
        if (row.hidden) continue;
        const checkbox = row.querySelector('input');
        if (checkbox.disabled) continue;
        checkbox.checked = select;
        if (select) checked.add(checkbox.value);
        else checked.delete(checkbox.value);
      }
      update();
    });
    controls.append(button);
  }
  controls.append(coverOption);
  wrapper.content.append(search, controls, list, empty);
  if (result.games.some(game => game.differentImage)) {
    const hint = document.createElement('p');
    hint.textContent = 'Игры с пометкой «Другой образ» можно заменить через «Игры на накопителе».';
    wrapper.content.append(hint);
  }
  wrapper.content.append(message, fit);
  filterGames();
  update();
}

function showFindings(findings) {
  const list = get('findings');
  list.replaceChildren();
  for (const report of findings) {
    const row = document.createElement('li');
    const title = document.createElement('strong');
    const file = document.createElement('small');
    const body = document.createElement('span');
    row.dataset.result = report.status;
    const result = { ok: 'Проверено', error: 'Ошибка', skipped: 'Пропущено' }[report.status];
    title.textContent = `${result} · ${report.title}`;
    file.textContent = report.file;
    body.textContent = [report.text, ...report.notes].join(' ');
    row.append(title, file, body);
    list.append(row);
  }
  get('findings-section').hidden = false;
  get('findings-section').scrollIntoView({ block: 'start' });
}

async function run(extra = {}) {
  if (busy) return;
  busy = true;
  folderResult = false;
  progressLabel = '';
  get('findings-section').hidden = true;
  setStatus('Готовлю операцию…');
  get('progress').removeAttribute('value');
  draw();
  let result;
  try {
    result = await window.wii.run({
      mode, cardID: currentCard?.id, storage: get('storage').value, verify: get('verify').checked, tiles: get('tiles').checked, ...extra
    });
  } catch (error) {
    result = { status: 'error', message: error.message };
  }
  busy = false;
  if (result.status === 'done') folderResult = true;
  draw();
  switch (result.status) {
    case 'done':
      if (mode === 'sync') { importing = false; draw(); loadInstalled(); }
      setStatus(`Готово. Записано образов: ${result.written} · Пропущено: ${result.preserved} · Плиток: ${result.tiles}.`);
      break;
    case 'diagnosed': {
      const errors = result.findings.filter(find => find.status === 'error').length;
      setStatus(`Проверено файлов: ${result.findings.length} · Ошибок: ${errors}.`, errors > 0);
      showFindings(result.findings);
      break;
    }
    case 'conflict':
      setStatus('Выбери, куда сохранить готовые игры.');
      showPrompt('Папка WBFS уже есть', `Обнови «${result.existing}» или создай отдельную копию «${result.next}».`, [
        { label: 'Отмена' }, { label: 'Создать новую', run: () => run({ choice: 'new' }) },
        { label: 'Обновить папку', primary: true, run: () => run({ choice: 'merge' }) }
      ]);
      break;
    case 'capacity':
      setStatus('Выбери игры, которые поместятся на карту.');
      chooseGames(result, extra);
      break;
    case 'key':
      setStatus('Для создания плиток нужен keys.bin из бэкапа BootMii.');
      showPrompt('Выбери ключ BootMii', 'Приложение читает ключ локально. Он нужен только для создания плиток.', [
        { label: 'Отмена' },
        { label: 'Выбрать keys.bin…', primary: true, run: async () => { if (await pick('key') && paths.key) await run(extra); } }
      ]);
      break;
    case 'cancelled': setStatus('Отменено. Можно запустить снова.'); break;
    default: setStatus(result.message, true); break;
  }
}

for (const button of tabButtons) {
  button.addEventListener('click', () => {
    mode = button.dataset.mode;
    importing = false;
    folderResult = false;
    get('findings-section').hidden = true;
    setStatus(mode === 'sync' ? '' : 'Выбери исходные файлы и место назначения.');
    if (mode === 'sync') loadInstalled();
    draw();
  });
}
for (const field of ['source', 'destination', 'key']) get(field).addEventListener('click', () => pick(field));
get('source-file').addEventListener('click', () => pick('source', true));
get('tiles').addEventListener('change', draw);
get('storage').addEventListener('change', draw);
get('run').addEventListener('click', () => run());
get('cancel').addEventListener('click', () => window.wii.cancel());
get('show-result').addEventListener('click', async () => {
  const error = await window.wii.showResult();
  if (error) setStatus(error, true);
});
get('open-library').addEventListener('click', () => window.wii.openLibrary());
get('help').addEventListener('click', showHelp);
function showHelp() {
  const wrapper = showPrompt('Быстрый старт', 'Выбери один из режимов в верхней панели.', [{ label: 'Понятно', primary: true }]);
  const steps = [
    '«Подготовить игры» создаёт новую папку WBFS из твоих образов.',
    'После подключения SD-карты или USB-флешки открой «На накопитель», чтобы перенести готовые игры. Если места мало, выбери, во что хочешь сыграть.',
    '«Только плитки» создаёт ярлыки для меню Wii. Устанавливаются они на самой консоли.',
    '«Игровой доктор» проверяет файлы и подскажет, если образ повреждён.'
  ];
  const list = document.createElement('ol');
  for (const text of steps) {
    const row = document.createElement('li');
    row.textContent = text;
    list.append(row);
  }
  wrapper.content.append(list);
}

const artwork = { green: 'wii', wii: 'wii', gameCube: 'gameCube', wiiU: 'wiiU' };
function setTheme(theme) {
  if (!Object.hasOwn(artwork, theme)) theme = 'wii';
  document.body.dataset.theme = get('theme').value = theme;
  for (const id of ['hero-art', 'brand-art']) get(id).src = `media/${artwork[theme]}.png`;
  localStorage.setItem('wii-theme', theme);
}
get('theme').addEventListener('change', event => setTheme(event.target.value));
setTheme(localStorage.getItem('wii-theme'));
window.wii.onProgress(({ done, total, label }) => {
  if (label !== progressLabel) { setStatus(label); progressLabel = label; }
  if (total) {
    get('progress').max = total;
    get('progress').value = done;
  } else get('progress').removeAttribute('value');
});
window.wii.state().then(value => { paths = value; draw(); });
