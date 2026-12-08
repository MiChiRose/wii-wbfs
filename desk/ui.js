'use strict';
const $ = (id) => document.getElementById(id);
const native = window.libraryHost || {
  call: (cmd, arg) => window.webkit.messageHandlers.library.postMessage({ cmd, arg }),
};
const fmt = (n) =>
  n >= 1024 ** 3 ? (n / 1024 ** 3).toFixed(2) + ' ГиБ' : (n / 1024 ** 2).toFixed(1) + ' МиБ';
const when = (t) => new Date(t).toLocaleString('ru');
const roles = { sd: 'SD', usb: 'USB', library: 'Папка' };
let state,
  selected,
  connectionCheck,
  busy = false,
  report = '',
  draft = [],
  coverData = new Map();
function el(tag, text, cls) {
  const n = document.createElement(tag);
  if (text != null) n.textContent = text;
  if (cls) n.className = cls;
  return n;
}
function button(text, fn) {
  const b = el('button', text);
  b.onclick = fn;
  return b;
}
function select(items, value, change) {
  const s = el('select');
  for (const [v, t] of items) s.add(new Option(t, v));
  if (items.some((i) => i[0] === value)) s.value = value;
  if (change) s.onchange = () => change(s.value);
  return s;
}
function tab(name) {
  document.querySelectorAll('[data-page]').forEach((s) => (s.hidden = s.dataset.page !== name));
  document
    .querySelectorAll('[data-tab]')
    .forEach((b) => b.setAttribute('aria-current', String(b.dataset.tab === name)));
}
document.querySelectorAll('[data-tab]').forEach((b) => (b.onclick = () => tab(b.dataset.tab)));
function ask(text) {
  const d = $('confirm');
  $('question').textContent = text;
  d.returnValue = 'no';
  return new Promise((resolve) => {
    d.onclose = () => resolve(d.returnValue === 'yes');
    d.showModal();
  });
}
function status(s) {
  $('status').textContent = s;
}
window.libraryProgress = status;
native.onProgress?.(status);
async function run(cmd, arg = {}) {
  if (busy) return;
  busy = true;
  $('cancel').hidden = false;
  document.querySelector('main').inert = true;
  status('Выполняется…');
  try {
    if (connectionCheck) await connectionCheck;
    const r = await native.call(cmd, arg);
    if (r?.error) throw Error(r.error);
    if (r?.state) {
      state = r.state;
      draw();
    }
    status(r?.message || (r ? 'Готово' : 'Отменено'));
    return r;
  } catch (e) {
    if (cmd !== 'state') {
      try {
        const r = await native.call('state', {});
        if (r?.state) {
          state = r.state;
          draw();
        }
      } catch {}
    }
    status(e.message || String(e));
  } finally {
    busy = false;
    $('cancel').hidden = true;
    document.querySelector('main').inert = false;
  }
}
$('cancel').onclick = () => native.call('cancel', {}).catch((e) => status(e.message));
const devices = () => state.devices;
const media = () => devices().filter((d) => d.role !== 'library' && d.live);
const rows = () => devices().flatMap((d) => d.games || []);
const getGame = (k) => rows().find((g) => g.key === k);
const dev = (id) => devices().find((d) => d.uuid === id);
const name = (g) => state.notes[g.key]?.title || g.title;
function showSpace() {
  $('devices').replaceChildren(
    ...devices().map((d) => {
      const box = el('div', null, 'device');
      box.append(
        el('b', roles[d.role] + ' · ' + d.name),
        el('small', d.live ? fmt(d.space.free) + ' свободно' : 'Отключён · ' + when(d.seen)),
      );
      if (d.issues?.length) {
        const report = el('details');
        report.append(
          el('summary', 'Проблемы при чтении: ' + d.issues.length),
          el('pre', d.issues.join('\n')),
        );
        box.append(report);
      }
      return box;
    }),
  );
}
// Keep thumbnails in the web view's local store for the offline catalog.
function cachedCover(id) {
  if (coverData.has(id)) return coverData.get(id);
  try {
    const cover = localStorage.getItem('cover:' + id);
    if (cover) return { cover };
  } catch {}
}
function rememberCover(id, p) {
  coverData.set(id, p);
  const img = new Image();
  img.onload = () => {
    const c = el('canvas');
    c.width = 72;
    c.height = Math.max(1, Math.round((72 * img.height) / img.width));
    c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
    try {
      localStorage.setItem('cover:' + id, c.toDataURL('image/png').split(',')[1]);
    } catch {}
  };
  img.src = 'data:image/png;base64,' + p.cover;
}
function drawCatalog() {
  const query = $('search').value.trim().toLocaleLowerCase();
  const matching = rows().filter((g) =>
    [name(g), g.title, g.id, state.notes[g.key]?.tags].join(' ').toLocaleLowerCase().includes(query),
  );
  const list = $('catalog');
  list.replaceChildren();
  if (!matching.length)
    list.append(
      el(
        'p',
        rows().length
          ? 'По этому запросу игр нет.'
          : 'Добавь подготовленную папку с games или wbfs либо свяжи накопитель.',
      ),
    );
  for (const g of matching) {
    const d = dev(g.device),
      row = el('div', null, 'row'),
      lead = el('div', null, 'lead');
    lead.append(
      el('strong', name(g)),
      el(
        'small',
        [
          g.kind === 'gc' ? 'GameCube' : 'Wii',
          g.id,
          fmt(g.bytes),
          roles[d.role] + ' · ' + d.name,
          state.notes[g.key]?.tags,
        ]
          .filter(Boolean)
          .join(' · '),
      ),
    );
    const linked = devices().flatMap((m) =>
      m.wads.filter((w) => w.id === g.id).map((w) => roles[w.role]),
    );
    lead.append(
      el(
        'small',
        'Плитка: ' +
          ([...new Set(linked)].join(' / ') || 'отсутствует в каталоге') +
          (g.kind === 'gc' ? ' · RAW ' + (g.save ? 'найдена' : 'отсутствует') : ''),
      ),
    );
    const cached = cachedCover(g.id);
    if (cached) {
      const img = el('img');
      img.width = 38;
      img.alt = '';
      img.src = 'data:image/png;base64,' + cached.cover;
      row.append(img);
    }
    row.append(
      lead,
      button('Подробнее', () => {
        selected = g.key;
        report = '';
        drawDetail();
        $('detail').scrollIntoView({ block: 'nearest' });
      }),
      button('В план', () => {
        if (!draft.some((j) => j.key === g.key))
          draft.push({
            key: g.key,
            to: media().find((m) => m.uuid !== g.device)?.uuid || '',
            pin: false,
          });
        drawPlan();
        tab('plan');
      }),
    );
    list.append(row);
  }
}
function showArtwork(p) {
  const area = $('art');
  area.replaceChildren();
  if (p.cover) {
    const img = el('img', null, 'art');
    img.alt = 'Обложка игры';
    img.src = 'data:image/png;base64,' + p.cover;
    area.append(img);
    return;
  }
  for (const [i, layers] of p.layers.entries()) {
    const fig = el('figure');
    fig.append(el('figcaption', i ? 'Экран Start' : 'Значок в меню'));
    if (layers.length) {
      const c = el('canvas');
      function paint(idx) {
        const t = layers[idx];
        c.width = t.w;
        c.height = t.h;
        const cx = c.getContext('2d'),
          image = cx.createImageData(t.w, t.h);
        image.data.set(Uint8Array.from(atob(t.data), (v) => v.charCodeAt(0)));
        cx.putImageData(image, 0, 0);
      }
      fig.append(
        c,
        select(
          layers.map((v, j) => [String(j), v.name.split('/').pop()]),
          '0',
          (v) => paint(Number(v)),
        ),
      );
      paint(0);
    } else fig.append(el('p', 'Формат текстуры пока не поддерживается.'));
    area.append(fig);
  }
}
function drawDetail() {
  const g = getGame(selected),
    box = $('detail');
  box.replaceChildren();
  box.hidden = !g;
  if (!g) return;
  const d = dev(g.device),
    note = state.notes[g.key] || {};
  box.append(
    el('h2', name(g)),
    el(
      'p',
      g.rel +
        ' · ' +
        (g.kind === 'gc'
          ? g.save
            ? 'Файл сохранения найден'
            : 'Индивидуальная RAW отсутствует'
          : 'Игра Wii'),
    ),
  );
  const title = el('input'),
    tags = el('input');
  title.value = note.title || '';
  tags.value = note.tags || '';
  title.placeholder = 'Своё название';
  tags.placeholder = 'Метки через запятую';
  title.setAttribute('aria-label', title.placeholder);
  tags.setAttribute('aria-label', tags.placeholder);
  const fields = el('div', null, 'toolbar');
  fields.append(
    title,
    tags,
    button('Сохранить', () => run('note', { key: g.key, title: title.value, tags: tags.value })),
  );
  box.append(fields);
  const art = el('div', null, 'preview');
  art.id = 'art';
  const tools = el('div', null, 'toolbar');
  tools.append(
    button('Обложка GameTDB', async () => {
      const r = await run('cover', { key: g.key });
      if (r?.preview) {
        rememberCover(g.id, r.preview);
        drawCatalog();
        showArtwork(r.preview);
      }
    }),
    button('Сравнить версии', async () => {
      const r = await run('compare', { key: g.key });
      if (r?.details) {
        report = r.details.join('\n\n');
        $('report').textContent = report;
      }
    }),
  );
  for (const m of devices())
    for (const w of (m.wads || []).filter((w) => w.id === g.id)) {
      const b = button('Плитка ' + roles[w.role] + ' · ' + m.name, async () => {
        const r = await run('preview', { device: m.uuid, wad: w.rel });
        if (r?.preview) showArtwork(r.preview);
      });
      b.disabled = !m.live;
      tools.append(b);
    }
  box.append(tools, art);
  const actions = el('div', null, 'toolbar'),
    symptom = select(['Чёрный экран', 'Ошибка сохранения', 'Зависание'].map((x) => [x, x]));
  actions.append(
    symptom,
    button('Проверить причину', async () => {
      const choice = symptom.value;
      const r = await run('doctor', { key: g.key, symptom: choice });
      if (r?.details) {
        report = r.details.join('\n');
        $('report').textContent = report;
      }
    }),
    button('Скопировать отчёт для группы', async () => {
      const r = await run('support', { key: g.key, symptom: symptom.value });
      if (r?.details) {
        await native.call('copy', { text: r.details.join('\n') });
        status('Отчёт скопирован');
      }
    }),
  );
  if (d.role !== 'library')
    actions.append(
      button('Освободить ' + fmt(g.bytes) + '…', async () => {
        if (
          await ask(
            'Скопировать образ ' +
              name(g) +
              ' и сохранения на компьютер, сверить копию и удалить файлы образа с ' +
              d.name +
              '? Освободится ' +
              fmt(g.bytes) +
              '.',
          )
        )
          await run('archive', { key: g.key });
      }),
    );
  const out = el('pre', report);
  out.id = 'report';
  box.append(actions, out);
  if (cachedCover(g.id)) showArtwork(cachedCover(g.id));
}
function updateOptions(id, options) {
  const s = $(id),
    old = s.value;
  s.replaceChildren(...options.map(([v, t]) => new Option(t, v)));
  if (options.some((x) => x[0] === old)) s.value = old;
}
function costs(j) {
  const g = getGame(j.key),
    d = dev(j.to);
  if (!g || !d) return {};
  const existing = d.games.find((v) => v.id === g.id);
  const result = {
    [d.uuid]: existing
      ? g.files.reduce(
          (n, f) =>
            n +
            (existing.files.some(
              (v) =>
                v.size === f.size &&
                v.rel.split('.').pop() === f.rel.split('.').pop() &&
                (g.kind !== 'gc' || v.rel.split('/').pop() === f.rel.split('/').pop()),
            )
              ? 0
              : f.size),
          0,
        )
      : g.bytes,
  };
  if ($('tiles').checked) {
    const receiver = dev($('wadTarget').value) || d;
    if (!receiver.wads.some((w) => w.id === g.id && w.role === d.role))
      result[receiver.uuid] = (result[receiver.uuid] || 0) + 18 * 1024 ** 2;
  }
  return result;
}
function budgets(jobs) {
  const totals = {};
  for (const j of jobs) for (const [k, n] of Object.entries(costs(j))) totals[k] = (totals[k] || 0) + n;
  return totals;
}
function drawPlan() {
  const out = $('draft');
  out.replaceChildren();
  for (const j of draft) {
    const g = getGame(j.key);
    if (!g) continue;
    const options = media()
      .filter((d) => d.uuid !== g.device)
      .map((d) => [d.uuid, roles[d.role] + ' · ' + d.name]);
    if (!options.some(([id]) => id === j.to)) j.to = options[0]?.[0] || '';
    const row = el('div', null, 'row'),
      pin = el('input');
    pin.type = 'checkbox';
    pin.checked = j.pin;
    pin.onchange = () => {
      j.pin = pin.checked;
      drawPlan();
    };
    const l = el('label');
    l.append(pin, ' Обязательно взять');
    row.append(
      el('strong', name(g), 'lead'),
      select(options, j.to, (v) => {
        j.to = v;
        drawPlan();
      }),
      l,
      button('Убрать', () => {
        draft = draft.filter((x) => x !== j);
        drawPlan();
      }),
    );
    out.append(row);
  }
  const totals = budgets(draft),
    b = $('budgets');
  b.replaceChildren();
  for (const d of media()) {
    const n = totals[d.uuid] || 0,
      row = el('div', null, 'budget'),
      bar = el('progress');
    bar.max = Math.max(d.space.free, 1);
    bar.value = n;
    row.append(
      el('span', roles[d.role] + ' · ' + d.name + ' · ≈ ' + fmt(n) + ' из ' + fmt(d.space.free)),
      bar,
    );
    b.append(row);
  }
  $('queue').replaceChildren(
    ...state.queue.map((j) =>
      el('p', (j.done ? '✓ ' : '○ ') + j.title + ' → ' + (dev(j.to)?.name || '')),
    ),
  );
  $('schedule').disabled =
    !draft.length ||
    draft.some((j) => !j.to) ||
    media().some((d) => (totals[d.uuid] || 0) > d.space.free);
  $('resume').disabled = !state.queue.some((j) => !j.done);
}
function draw() {
  showSpace();
  updateOptions(
    'device',
    media().map((d) => [d.uuid, roles[d.role] + ' · ' + d.name]),
  );
  updateOptions('wadTarget', [
    ['', 'Рядом с игрой'],
    ...media().map((d) => [d.uuid, roles[d.role] + ' · ' + d.name]),
  ]);
  drawCatalog();
  drawDetail();
  drawPlan();
  $('copies').replaceChildren(
    ...state.backups.map((b) => {
      const row = el('div', null, 'row'),
        d = dev(b.device),
        g = d?.games.find((g) => g.id.slice(0, 4).toLowerCase() === b.name.slice(0, 4).toLowerCase());
      row.append(
        el('span', (g ? name(g) + ' · ' : '') + b.name + ' · ' + d?.name + ' · ' + when(b.time), 'lead'),
        button('Восстановить…', async () => {
          if (
            await ask(
              'Вернуть ' +
                b.name +
                ' от ' +
                when(b.time) +
                '? Текущее сохранение тоже попадёт в резервную копию.',
            )
          )
            await run('restore', { backup: b.key });
        }),
      );
      return row;
    }),
  );
  $('log').replaceChildren(...state.log.map((l) => el('pre', when(l.time) + ' · ' + l.text, 'row')));
}
$('fit').onclick = () => {
  const kept = draft.filter((j) => j.pin),
    room = (d) => d.space.free,
    fits = (jobs) => media().every((d) => (budgets(jobs)[d.uuid] || 0) <= room(d));
  if (!fits(kept)) {
    status('Закреплённые игры занимают больше свободного места. Смени накопитель или сними закрепление.');
    return;
  }
  const sum = (j) => Object.values(costs(j)).reduce((a, b) => a + b, 0);
  for (const j of draft.filter((j) => !j.pin).sort((a, b) => sum(a) - sum(b)))
    if (fits([...kept, j])) kept.push(j);
  draft = kept;
  drawPlan();
  status('Подбор готов. Проверь список перед записью.');
};
$('tiles').onchange = $('wadTarget').onchange = drawPlan;
$('search').oninput = drawCatalog;
for (const role of ['library', 'sd', 'usb'])
  $(role).onclick = async () => {
    if (
      role !== 'library' &&
      !(await ask(
        'Выбери корень накопителя ' +
          roles[role] +
          '. Приложение запишет маленькую метку, чтобы узнать его после переподключения.',
      ))
    )
      return;
    const r = await run('attach', { role });
    if (r && role !== 'library') await offerBackup(dev(r.details[0]));
  };
async function offerBackup(d) {
  if (
    d?.live &&
    d.hasSaves &&
    (await ask('Скопировать новые и изменившиеся сохранения с ' + d.name + ' на компьютер?'))
  )
    await run('backup', { device: d.uuid });
}
async function refreshDevices() {
  const previous = new Set(media().map((d) => d.uuid));
  if (await run('refresh')) {
    for (const d of media()) if (!previous.has(d.uuid)) await offerBackup(d);
  }
}
$('refresh').onclick = refreshDevices;
async function watchConnections() {
  if (
    window.libraryTool === 'history' ||
    !state ||
    busy ||
    connectionCheck ||
    document.hidden ||
    document.querySelector('dialog[open]') ||
    !devices().some((d) => d.role !== 'library')
  )
    return;
  connectionCheck = native.call('connections', {}).catch(() => null);
  let result;
  try {
    result = await connectionCheck;
  } finally {
    connectionCheck = undefined;
  }
  if (busy || !result?.live || document.querySelector('dialog[open]')) return;
  const live = new Set(result.live);
  if (devices().some((d) => d.role !== 'library' && live.has(d.uuid) !== d.live)) await refreshDevices();
}
window.addEventListener('focus', watchConnections);
setInterval(watchConnections, 15000);
$('schedule').onclick = async () => {
  const r = await run('plan', {
    jobs: draft.map((j) => ({
      ...j,
      tiles: $('tiles').checked,
      wadDevice: $('wadTarget').value || j.to,
    })),
  });
  if (r) {
    draft = [];
    drawPlan();
  }
};
$('resume').onclick = () => run('resume');
$('clear').onclick = async () => {
  if (await ask('Очистить сохранённую очередь? Уже перенесённые игры останутся на накопителе.'))
    await run('clear');
};
$('backup').onclick = () => run('backup', { device: $('device').value });
$('readback').onclick = () => run('readback', { device: $('device').value });
$('key').onclick = () => run('key');
for (const size of ['quick', 'full'])
  $(size).onclick = async () => {
    if (
      await ask(
        'Запустить ' +
          (size === 'full' ? 'полную проверку свободного места' : 'проверку до 32 МиБ') +
          '? Для подозрительной карты сначала сохрани данные на компьютере.',
      )
    )
      await run('probe', { device: $('device').value, full: size === 'full' });
  };
const tool = window.libraryTool;
if (['plan', 'storage', 'history'].includes(tool)) {
  document.querySelector('header').hidden = true;
  document.querySelector('main > .toolbar').hidden = tool === 'history';
  $('devices').hidden = tool === 'history';
  $('library').hidden = tool !== 'plan';
  if (tool === 'plan') {
    $('pickGames').hidden = $('backToPlan').hidden = false;
    document.querySelector('[data-page="games"] h2').textContent = 'Выбор игр для переноса';
    $('planHelp').textContent = 'Закреплённые игры останутся в плане при подборе по месту.';
    $('pickGames').onclick = async () => {
      tab('games');
      await run('mainLibrary');
    };
    $('backToPlan').onclick = () => tab('plan');
  }
  tab(tool);
} else {
  tab('games');
}
run('state');
