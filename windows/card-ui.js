'use strict';
const driveTabs = document.querySelectorAll('[data-mode="transfer"], [data-mode="sync"]');
let connectedCards = [],
  scanNumber = 0,
  refreshTimer,
  discoveryNumber = 0;

async function detectCards() {
  const number = ++discoveryNumber;
  try {
    const cards = await window.wii.cards();
    if (number !== discoveryNumber) return;
    const previous = currentCard?.id;
    connectedCards = cards;
    currentCard = cards.find((c) => c.id === previous) || cards[0];
    for (const tab of driveTabs) tab.hidden = !currentCard;
    if (!currentCard && mode === 'transfer') {
      if (busy) await window.wii.cancel();
      mode = 'prepare';
      setStatus('Накопитель отключён.');
      draw();
    }
    get('card-choice').replaceChildren(...cards.map((c) => new Option(c.name, c.id)));
    get('card-choice').hidden = cards.length < 2;
    if (currentCard) get('card-choice').value = currentCard.id;
    if (mode === 'sync' && currentCard?.id !== previous) {
      importing = false;
      if (busy) await window.wii.cancel();
      if (currentCard) await loadInstalled();
      else {
        mode = 'prepare';
        ++scanNumber;
        setStatus('Накопитель отключён.');
      }
      draw();
    }
  } catch (e) {
    if (mode === 'sync') setStatus(e.message, true);
  }
}
function image(canvas, p) {
  if (!p || p.w * p.h > 1024 * 1024) return;
  const rgba = Uint8ClampedArray.from(atob(p.data), (v) => v.charCodeAt(0));
  canvas.width = p.w;
  canvas.height = p.h;
  canvas.getContext('2d').putImageData(new ImageData(rgba, p.w, p.h), 0, 0);
  canvas.hidden = false;
}
async function loadInstalled() {
  const number = ++scanNumber,
    card = currentCard;
  if (!card || mode !== 'sync') return;
  const current = () => number === scanNumber && card.id === currentCard?.id && mode === 'sync';
  const list = get('installed-games');
  list.replaceChildren();
  get('card-name').textContent = card.name;
  get('card-count').textContent = 'Читаю список игр…';
  try {
    const result = await window.wii.cardAction('list', card.id, {});
    if (!current()) return;
    get('card-count').textContent =
      'Игр: ' +
      result.games.length +
      ' · Свободно ' +
      (result.free / 1e9).toFixed(2) +
      ' ГБ' +
      (result.issues.length ? '\n' + result.issues.join('\n') : '');
    const previews = [];
    for (const game of result.games) {
      const args = { token: result.token, key: game.key, folder: game.folder };
      const row = document.createElement('div');
      row.className = 'location';
      const canvas = document.createElement('canvas');
      canvas.className = 'installed-icon';
      canvas.hidden = true;
      const label = document.createElement('div'),
        title = document.createElement('strong'),
        detail = document.createElement('small');
      title.textContent = game.title;
      detail.textContent = [
        game.kind === 'gc' ? 'GameCube' : 'Wii',
        game.code,
        (game.bytes / 1e9).toFixed(2) + ' ГБ',
      ]
        .filter(Boolean)
        .join(' · ');
      label.append(title, detail);
      const buttons = document.createElement('div');
      buttons.className = 'buttons';
      async function act(action) {
        if (busy || !current()) return;
        busy = true;
        list.inert = true;
        draw();
        setStatus((action === 'check' ? 'Проверяю ' : 'Удаляю ') + game.title + '…');
        try {
          const r = await window.wii.cardAction(action, card.id, args);
          if (current()) setStatus(r.text);
        } catch (e) {
          if (current()) setStatus(e.message, true);
        } finally {
          busy = false;
          list.inert = false;
          draw();
          if (action === 'remove' && current()) await loadInstalled();
        }
      }
      const check = document.createElement('button');
      check.textContent = 'Проверить';
      check.onclick = () => act('check');
      const del = document.createElement('button');
      del.textContent = 'Удалить…';
      del.onclick = () =>
        showPrompt(
          'Удалить «' + game.title + '»?',
          'С накопителя «' +
            card.name +
            '» будут удалены файлы игры. Сохранения и плитка в меню Wii останутся.',
          [{ label: 'Отмена' }, { label: 'Удалить образ', run: () => act('remove') }],
        );
      buttons.append(check, del);
      row.append(canvas, label, buttons);
      list.append(row);
      previews.push([canvas, args]);
    }
    for (const [canvas, args] of previews) {
      if (!current() || busy) break;
      try {
        image(canvas, await window.wii.cardAction('preview', card.id, args));
      } catch {}
    }
  } catch (e) {
    if (current()) get('card-count').textContent = e.message;
  }
}
get('card-choice').onchange = (e) => {
  if (busy) return;
  currentCard = connectedCards.find((c) => c.id === e.target.value);
  importing = false;
  draw();
  loadInstalled();
};
get('card-refresh').onclick = () => {
  if (!busy) loadInstalled();
};
get('card-import').onclick = async () => {
  if (busy) return;
  if (importing) {
    importing = false;
    draw();
    get('card-import').textContent = 'Добавить игры…';
    return;
  }
  const card = currentCard;
  const selection = await window.wii.pick('import');
  if (!selection?.source || currentCard?.id !== card?.id) return;
  paths = selection;
  importing = true;
  draw();
  setStatus('Добавить из «' + paths.source + '» на ' + card.name + '.');
};
window.wii.onCardsChanged(() => {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(detectCards, 450);
});
window.addEventListener('focus', detectCards);
detectCards();
