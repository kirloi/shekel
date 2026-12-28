// Puts the window together: the list, the bar at the bottom, the dialogs and the keyboard.

import { Compare } from './compare.js';
import { h, icon } from './dom.js';
import { change, count, fileSize } from './format.js';
import { APPEARANCES, destination, options, sidebar } from './side.js';
import { Store } from './store.js';

const { invoke, convertFileSrc, Channel } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const { getCurrentWebview } = window.__TAURI__.webview;
const $ = (id) => document.getElementById(id);

const backend = {
  add: (paths) => invoke('add', { paths }),
  compress(job, id, recipe, onStart) {
    const started = new Channel();
    started.onmessage = onStart;
    return invoke('compress', { job, id, recipe, started });
  },
  cancel: (job) => invoke('cancel', { job }),
  save: (original, result, mode, folder, pattern) => invoke('save', { original, result, mode, folder, pattern }),
  newName: (pattern, original) => invoke('new_name', { pattern, original }),
  chooseFolder: (title) => invoke('choose_folder', { title }),
  hasKey: () => invoke('has_key'),
  saveKey: (key) => invoke('save_key', { key }),
  keyUsage: () => invoke('key_usage'),
  openPage: (page) => invoke('open_page', { page }),
};
const store = new Store(backend, localStorage);
const address = (id, what) => convertFileSrc(`${id}/${what}`, 'shekel');

// New versions. Off until the user turns it on: it is the only request Shekel makes by itself.

const updates = {
  isOn: localStorage.getItem('checksUpdates') === 'true', isChecking: false, available: null, canInstall: false, isReady: false, status: '',
  async check() {
    if (this.isChecking) return;
    this.isChecking = true;
    this.status = 'Asking GitHub…';
    update();
    const { current, latest, is_newer: isNewer, can_install: canInstall } = await invoke('check_updates', { ask: true });
    this.isChecking = false;
    this.available = isNewer ? latest : null;
    this.canInstall = canInstall;
    if (latest) localStorage.setItem('lastUpdateCheck', Date.now());
    this.status = isNewer ? `Shekel ${latest} is available.` : latest ? `Shekel ${current} is the latest version.`
      : 'GitHub didn’t answer. Check your connection and try again.';
    if (this.isOn && this.available && canInstall) await this.download();
    update();
  },
  async download() {
    if (this.isChecking || this.isReady) return;
    this.isChecking = true;
    this.status = `Downloading Shekel ${this.available}…`;
    update();
    try {
      await invoke('download_update');
      this.isReady = true;
      this.status = `Shekel ${this.available} is ready${this.isOn ? ', and is installed when you quit' : ''}.`;
    } catch (problem) {
      this.status = String(problem);
    }
    this.isChecking = false;
    update();
  },
  async install() {
    await this.download();
    if (this.isReady && await ask('Install and restart?', 'Shekel closes and opens again with an empty list. Save the results you want to keep first.', 'Install', 'Not Now')) {
      invoke('install_update');
    }
  },
  turn(on) {
    this.isOn = on;
    localStorage.setItem('checksUpdates', on);
    invoke('update_on_quit', { on });
    if (on) this.check();
  },
  /** Once a day at most. */
  async checkIfDue() {
    if (!this.isOn || Date.now() - Number(localStorage.getItem('lastUpdateCheck')) < 86_400_000) return;
    await this.check();
    // One that can install itself does it quietly, when Shekel is closed.
    if (this.available && !this.canInstall && await ask(`Shekel ${this.available} is available`, 'The download page opens in your browser.', 'Download', 'Later')) {
      backend.openPage('download');
    }
  },
};
invoke('update_on_quit', { on: updates.isOn });

// Dialogs.

/** A question, or with no `cancel` just a message. Answers whether the main button was pressed,
 *  or with `input` what was written. */
function ask(title, text, confirm = 'OK', cancel = null, { input = null, red = false } = {}) {
  const dialog = $('alert');
  return new Promise((answer) => {
    if (dialog.open) dialog.close();
    const main = h('button', { className: red || cancel ? 'prominent' : 'quiet', value: 'yes' }, confirm);
    dialog.replaceChildren(h('form', { method: 'dialog' },
      h('h2', {}, title), text && h('p', {}, text), input,
      h('div', { className: 'row end' }, cancel && h('button', { className: 'quiet', value: '', type: 'button', onclick: () => dialog.close('') }, cancel), main)));
    dialog.returnValue = '';
    dialog.onclose = () => answer(dialog.returnValue === 'yes' ? input?.value ?? true : false);
    dialog.showModal();
    // Enter must not overwrite files by accident.
    if (red) dialog.querySelector('.quiet').focus(); else (input ?? main).focus();
  });
}

const settingsPane = options(store, backend, updates);
$('settings').append(
  h('div', { className: 'row title' }, h('h2', {}, 'Options'), h('span', { className: 'gap' }),
    h('button', { className: 'tool', 'aria-label': 'Close', title: 'Close', onclick: () => $('settings').close() }, icon('close'))),
  settingsPane.element);

function openSettings() {
  if (!updates.status) invoke('check_updates', { ask: false }).then(({ current }) => { updates.status = `You have Shekel ${current}.`; update(); });
  store.loadKey();
  $('settings').showModal();
}

async function askName() {
  const input = h('input', { type: 'text', 'aria-label': 'Name', maxLength: 40 });
  const name = await ask('Save preset', 'Give these settings a name.', 'Save', 'Cancel', { input });
  if (name) store.savePreset(name);
}

const welcomePane = destination(store, backend, true);
$('welcome').append(
  h('img', { src: 'logo.png', alt: '', width: 104, height: 104 }),
  h('h1', {}, 'Welcome to Shekel'),
  h('p', {}, 'Where should compressed files go? You can change this later in the sidebar.'),
  welcomePane.element,
  h('button', { className: 'prominent large', onclick: () => $('welcome').close() }, 'Get Started'));
$('welcome').addEventListener('close', () => store.finishWelcome());

const sidePane = sidebar(store, backend, { openSettings, askName });
$('side').append(sidePane.element);
const compare = new Compare(store, address);

// The list.

const list = document.querySelector('#files ul'), rows = new Map();

function makeRow(item) {
  const thumb = h('img', { alt: '', src: address(item.id, 'thumb'), onerror: () => thumb.replaceWith(icon(item.kind)) });
  const name = h('span', { className: 'name' }), detail = h('small', {}), trailing = h('div', { className: 'trailing' });
  const row = h('li', {
    role: 'option', id: `file-${item.id}`,
    onclick: () => store.select(item),
    oncontextmenu: (event) => { event.preventDefault(); store.select(item); openMenu(item, event); },
  }, h('span', { className: 'thumb' }, thumb), h('div', { className: 'about' }, name, detail), trailing);
  let shown = '';
  return {
    row,
    sync() {
      const { type, outcome, reason } = item.state, saved = item.signature && item.signature === item.savedSignature;
      row.setAttribute('aria-selected', item === store.selected);
      const key = [type, outcome?.id, reason, saved, item.name].join();
      if (key === shown) return;
      shown = key;
      name.textContent = item.name;
      row.title = reason ?? item.path;
      const smaller = type === 'replaced' || (type === 'done' && outcome.changed);
      detail.textContent = smaller ? `${fileSize(item.bytes)} → ${fileSize(outcome.bytes)}`
        : type === 'done' ? outcome.note ?? fileSize(item.bytes)
        : type === 'failed' ? reason
        : type === 'awaiting' ? `${fileSize(item.bytes)}, not sent` : fileSize(item.bytes);
      const sign = (symbol, label) => h('span', { className: `sign ${symbol}`, role: 'img', 'aria-label': label, title: label }, icon(symbol));
      trailing.replaceChildren(...(smaller
        ? [h('strong', {}, change(item.bytes, outcome.bytes)), ...(type === 'replaced' ? [h('small', {}, 'Replaced')] : saved ? [h('small', {}, 'Saved')] : [])]
        : type === 'queued' ? [sign('waiting', 'Waiting')]
        : type === 'awaiting' ? [sign('upload', 'Not sent')]
        : type === 'working' ? [h('span', { className: 'spinner', role: 'img', 'aria-label': 'Compressing' })]
        : type === 'failed' ? [sign('failed', 'Failed')]
        : type === 'done' ? [h('span', { className: 'sign', role: 'img', 'aria-label': 'No change', title: 'No change' }, '=')] : []));
    },
  };
}

function syncList() {
  for (const [item, { row }] of rows) if (!store.items.includes(item)) { row.remove(); rows.delete(item); }
  store.items.forEach((item, index) => {
    if (!rows.has(item)) rows.set(item, makeRow(item));
    const { row, sync } = rows.get(item);
    if (list.children[index] !== row) list.insertBefore(row, list.children[index] ?? null);
    sync();
  });
  if (store.selected) list.setAttribute('aria-activedescendant', `file-${store.selected.id}`);
}

list.addEventListener('keydown', (event) => {
  const index = store.items.indexOf(store.selected), step = { ArrowUp: -1, ArrowDown: 1 }[event.key];
  if (step && store.items[index + step]) {
    event.preventDefault();
    store.select(store.items[index + step]);
    rows.get(store.selected).row.scrollIntoView({ block: 'nearest' });
  } else if (event.key === 'Delete' && !event.ctrlKey && store.selected) store.remove(store.selected);
});

function openMenu(item, { clientX, clientY }) {
  const menu = $('menu');
  const choice = (title, action, disabled = false) => h('button', {
    role: 'menuitem', disabled, onclick: () => { menu.hidePopover(); action(); },
  }, title);
  menu.replaceChildren(
    choice('Show Original in Folder', () => invoke('reveal', { id: item.id }).catch((error) => store.say(String(error)))),
    choice('Remove from List', () => store.remove(item), store.run !== null));
  menu.showPopover();
  menu.style.left = `${Math.min(clientX, innerWidth - menu.offsetWidth - 8)}px`;
  menu.style.top = `${Math.min(clientY, innerHeight - menu.offsetHeight - 8)}px`;
}

// The bar: the batch at a glance, and the one main action. It keeps its buttons while the
// numbers change, or a click that lands between two updates would be lost.

const bar = (() => {
  const total = h('span', {}), about = h('small', {}), percent = h('strong', { className: 'percent' });
  const send = h('button', {
    className: 'quiet', title: 'Uploads these images to TinyPNG and uses this month’s free compressions', onclick: () => store.sendToTinyPNG(),
  });
  const clear = h('button', { className: 'quiet', onclick: () => store.clear() }, icon('close'), 'Clear List');
  const verb = h('span', {}), main = h('button', { className: 'prominent', onclick: () => store.requestRun() }, icon('compress'), verb);
  const overview = h('div', { className: 'row' },
    h('div', { className: 'totals' }, total, about), percent, h('span', { className: 'gap' }), send, clear, main);
  const doing = h('span', {}), part = h('span', {}), meter = h('progress', { max: 1, 'aria-label': 'Progress' });
  const running = h('div', { className: 'row' },
    h('div', { className: 'progress' }, h('div', { className: 'row' }, doing, h('span', { className: 'gap' }), part), meter),
    h('button', { className: 'quiet', onclick: () => store.cancelRun() }, 'Cancel'));
  $('bar').append(overview, running);

  return () => {
    const { run, items, pending, awaitingSend: waiting } = store, replaces = store.saveMode === 'replace';
    overview.hidden = run !== null;
    running.hidden = run === null;
    if (run) {
      const n = run.items.length;
      doing.textContent = run.saving ? (replaces ? 'Replacing…' : 'Saving…')
        : n === 1 ? 'Compressing…' : `Compressing ${Math.min(run.finished + 1, n)} of ${n}…`;
      part.textContent = `${Math.round(run.progress * 100)}%`;
      meter.value = run.progress;
      return;
    }
    const outcomes = items.map((item) => item.state.outcome).filter(Boolean), complete = outcomes.length === items.length;
    const before = items.reduce((sum, item) => sum + item.bytes, 0), after = outcomes.reduce((sum, o) => sum + o.bytes, 0);
    total.textContent = complete ? `${fileSize(before)} → ${fileSize(after)}` : fileSize(before);
    about.textContent = store.summary || count(items.length, 'file');
    // Only for the whole list: one file's saving would pass for everyone's.
    percent.textContent = complete ? change(before, after) : '';
    send.hidden = !waiting.length;
    send.replaceChildren(icon('upload'), `Send ${waiting.length} to TinyPNG`);
    clear.hidden = pending.length > 0 || waiting.length > 0;
    verb.textContent = `${replaces ? 'Compress and Replace' : 'Compress'}${pending.length ? ` ${pending.length}` : ''}`;
    main.disabled = !pending.length;
    main.title = replaces ? 'Compresses the files and overwrites the originals' : 'Compresses the files and saves them as new ones';
  };
})();

// Everything follows the store.

let theme = null, planned = false;

function update() {
  if (planned) return;
  planned = true;
  queueMicrotask(() => { planned = false; draw(); });
}

function draw() {
  document.body.classList.toggle('no-files', !store.items.length);
  document.body.classList.toggle('no-side', !store.showsInspector);
  $('toggle').setAttribute('aria-pressed', store.showsInspector);
  if (theme !== store.appearance) {
    theme = store.appearance;
    document.documentElement.dataset.theme = theme;
    const { icon: symbol, title } = APPEARANCES.find((a) => a.value === theme);
    $('theme').replaceChildren(icon(symbol));
    $('theme').title = `Appearance: ${title}. Click to change`;
    $('theme').setAttribute('aria-label', `Appearance: ${title}`);
    invoke('set_theme', { theme });
  }
  syncList();
  bar();
  compare.update();
  for (const pane of [sidePane, welcomePane, settingsPane]) pane.sync();

  if (store.confirmingReplace) {
    store.confirmingReplace = false;
    ask('Replace the originals?', 'The compressed files overwrite them, and that can’t be undone. You can still cancel while they are being compressed.',
      `Replace ${store.pending.length}`, 'Cancel', { red: true }).then((yes) => { if (yes) store.startRun(); });
  } else if (store.message && !$('alert').open) {
    const { message } = store;
    store.message = null;
    ask('Shekel', message);
  }
}
store.subscribe(update);

// Actions.

const add = (paths) => store.add(paths).catch((error) => store.say(String(error)));
const actions = {
  add: async () => add(await invoke('choose_files')),
  async addFolder() { const folder = await backend.chooseFolder('Add the images and drawings in a folder'); if (folder) add([folder]); },
  theme() {
    const index = APPEARANCES.findIndex((a) => a.value === store.appearance);
    store.set('appearance', APPEARANCES[(index + 1) % APPEARANCES.length].value);
  },
  settings: openSettings,
  sidebar: () => store.set('showsInspector', !store.showsInspector),
};
document.addEventListener('click', (event) => actions[event.target.closest('[data-do]')?.dataset.do]?.());

document.addEventListener('keydown', (event) => {
  if (document.querySelector('dialog[open]')) return;
  const key = `${event.ctrlKey ? 'ctrl+' : ''}${event.shiftKey ? 'shift+' : ''}${event.key.toLowerCase()}`;
  const action = {
    'ctrl+o': actions.add, 'ctrl+s': () => store.requestRun(), 'ctrl+shift+delete': () => store.clear(),
    escape: store.run ? () => store.cancelRun() : null,
    // The web view's own shortcuts would reload the window and lose the list.
    'ctrl+r': () => {}, 'ctrl+shift+r': () => {}, f5: () => {}, 'ctrl+p': () => {},
  }[key];
  if (action) { event.preventDefault(); action(); }
});
// The web view's menu offers Reload and Save As, which mean nothing here.
document.addEventListener('contextmenu', (event) => { if (!event.target.closest('input')) event.preventDefault(); });
document.addEventListener('dragstart', (event) => event.preventDefault());

getCurrentWebview().onDragDropEvent(({ payload }) => {
  document.body.classList.toggle('targeted', payload.type === 'enter' || payload.type === 'over');
  if (payload.type === 'drop') add(payload.paths);
});
listen('open', ({ payload }) => add(payload));
window.addEventListener('focus', () => updates.checkIfDue());

draw();
if (store.showsWelcome) $('welcome').showModal();
if (store.recipe.imageEngine === 'tinyPNG') store.loadKey();
updates.checkIfDue();
add(await invoke('startup_files'));
