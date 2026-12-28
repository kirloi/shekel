// The sidebar, the welcome screen and the options.
// The counterpart of Inspector.swift, Destination.swift and SettingsView.swift.

import { card, choiceGrid, field, h, hint, icon, switchRow } from './dom.js';
import { BUILT_IN, MONTHLY_CAP } from './store.js';

const NAME = '{name}';
const show = (element, visible) => { element.hidden = !visible; };

/** Replace the files or make new ones, and for new ones their name and place. */
export function destination(store, backend, large = false) {
  const isReplacing = () => store.saveMode === 'replace';
  const mode = choiceGrid({
    label: 'New files or replace', columns: 2, large,
    choices: () => [
      { value: false, title: large ? 'Make new files' : 'New files', icon: 'newfile', caption: 'Originals stay' },
      { value: true, title: large ? 'Replace originals' : 'Replace', icon: 'replace', caption: 'Overwrites the originals' },
    ],
    get: isReplacing, set: (replaces) => store.set('saveMode', replaces ? 'replace' : 'beside'),
  });
  const name = h('input', {
    type: 'text', 'aria-label': 'Name', spellcheck: false, oninput: () => store.set('namePattern', name.value),
  });
  const addName = h('button', {
    className: 'tile', title: 'Adds {name}, which stands for the original’s name',
    onclick: () => store.set('namePattern', store.namePattern + NAME),
  }, `Add ${NAME}`);
  const example = h('p', { className: 'hint example' });
  const place = choiceGrid({
    label: 'Location', columns: 2, large,
    choices: () => [
      { value: false, title: large ? 'Next to original' : 'Beside', icon: 'beside', caption: large ? null : 'Next to each original' },
      { value: true, title: store.saveFolder?.split(/[\\/]/).filter(Boolean).at(-1) ?? 'Folder…', icon: 'folder',
        caption: large ? null : store.saveFolder },
    ],
    get: () => store.saveMode === 'folder',
    set: (folder) => {
      if (!folder) store.set('saveMode', 'beside');
      else if (store.saveFolder) store.set('saveMode', 'folder');
      else store.chooseSaveFolder();
    },
  });
  const change = h('button', { className: 'link', onclick: () => store.chooseSaveFolder() }, 'Change Folder…');
  const forNew = h('div', { className: 'stack' },
    field('Name'), h('div', { className: 'row' }, name, addName), example, field('Location'), place.element, change);

  let asked = '';
  async function showExample() {
    const file = store.selected?.name ?? 'photo.jpg', dot = file.lastIndexOf('.');
    const format = store.selected?.kind === 'svg' ? null : store.recipe.imageFormat;
    const own = file.slice(dot + 1);
    // TIFF and BMP are only read: without another choice they come out as PNG.
    const extension = format === 'jpeg' ? 'jpg' : format ?? (/^(tiff?|bmp)$/i.test(own) ? 'png' : own);
    const key = `${store.namePattern}\n${file}\n${extension}`;
    if (key === asked) return;
    asked = key;
    const made = await backend.newName(store.namePattern, file.slice(0, dot));
    if (key === asked) example.textContent = example.title = `${file} → ${made}.${extension}`;
  }

  return {
    element: h('div', { className: 'stack' }, mode.element, forNew),
    sync() {
      mode.sync();
      place.sync();
      show(forNew, !isReplacing());
      show(change, store.saveMode === 'folder');
      show(addName, !store.namePattern.includes(NAME));
      if (name.value !== store.namePattern) name.value = store.namePattern;
      showExample();
    },
  };
}

/** How much of TinyPNG's month is used. */
function usage(store, openSettings) {
  const add = h('button', { className: 'quiet wide', onclick: openSettings }, icon('key'), 'Add your API key…');
  const meter = h('progress', { max: MONTHLY_CAP, 'aria-label': 'TinyPNG compressions used this month' });
  const text = hint();
  return {
    element: h('div', { className: 'stack' }, add, meter, text),
    sync() {
      const known = store.hasKey && store.used !== null;
      show(add, !store.hasKey && openSettings);
      show(meter, known);
      show(text, store.hasKey);
      meter.value = Math.min(store.used ?? 0, MONTHLY_CAP);
      text.textContent = known ? `${store.used} of ${MONTHLY_CAP} free this month. Shekel stops there.`
        : store.keyStatus ?? 'Checking this month’s usage…';
    },
  };
}

export function sidebar(store, backend, { openSettings, askName }) {
  const recipe = (key) => ({ get: () => store.recipe[key], set: (value) => store.setRecipe({ [key]: value }) });

  const presets = choiceGrid({
    label: 'Preset', columns: 2,
    choices: () => [...BUILT_IN, ...store.presets].map((p) => ({ value: p.name, title: p.name, icon: p.icon })),
    get: () => store.preset,
    set: (name) => store.setRecipe([...BUILT_IN, ...store.presets].find((p) => p.name === name).recipe),
  });
  const savePreset = h('button', { className: 'link', onclick: askName }, icon('plus'), 'Save as Preset…');
  const removePreset = h('button', { className: 'link', onclick: () => store.removePreset(store.preset) });

  const mode = choiceGrid({
    label: 'Quality',
    choices: () => [
      { value: 'automatic', title: 'Automatic', icon: 'automatic' }, { value: 'manual', title: 'Manual', icon: 'manual' },
      { value: 'lossless', title: 'Lossless', icon: 'lossless' },
    ],
    ...recipe('mode'),
  });
  const number = h('output', {});
  const slider = h('input', {
    type: 'range', min: 10, max: 100, 'aria-label': 'Quality', oninput: () => store.setRecipe({ quality: Number(slider.value) }),
  });
  const quality = h('div', { className: 'quality' },
    h('div', { className: 'row' }, h('span', {}, 'Smaller'), number, h('span', {}, 'Better')), slider);
  const qualityHint = hint();

  const engine = choiceGrid({
    label: 'Compress with', columns: 2,
    choices: () => [
      { value: 'local', title: 'This computer', icon: 'computer', caption: 'Private, no limit' },
      { value: 'tinyPNG', title: 'TinyPNG', icon: 'upload', caption: 'Uploads the images, 500 a month' },
    ],
    get: () => store.recipe.imageEngine,
    set: (value) => {
      store.setRecipe({ imageEngine: value });
      if (value === 'tinyPNG' && !store.hasKey) store.loadKey();
    },
  });
  const used = usage(store, openSettings);
  const format = choiceGrid({
    label: 'Format',
    choices: () => [[null, 'Same'], ['jpeg', 'JPEG'], ['png', 'PNG'], ['webp', 'WebP'], ['avif', 'AVIF']]
      .map(([value, title]) => ({ value, title })),
    ...recipe('imageFormat'),
  });
  const side = choiceGrid({
    label: 'Longest side', columns: 4,
    choices: () => [null, 3840, 2560, 2000, 1600, 1200, 800].map((value) => ({ value, title: value ? `${value}` : 'Original' })),
    ...recipe('imageMaxSide'),
  });
  const metadata = switchRow('Keep metadata', 'Camera, date and location. AVIF files always go out without it.',
    ...Object.values(recipe('keepMetadata')));
  const images = card('Images', 'image', engine.element, used.element, field('Format'), format.element,
    field('Reduce size, longest side in px'), side.element,
    hint('Larger images shrink to this. Smaller ones stay as they are, never enlarged.'), metadata.element);
  const save = destination(store, backend);

  const all = h('fieldset', {},
    card('Preset', 'preset', presets.element, savePreset, removePreset),
    card('Quality', 'quality', mode.element, quality, qualityHint),
    images, card('Save', 'save', save.element));

  return {
    element: all,
    sync() {
      const { recipe: now, preset, selected } = store, isDrawing = selected?.kind === 'svg';
      for (const part of [presets, mode, engine, used, format, side, metadata, save]) part.sync();
      all.disabled = store.run !== null;
      show(savePreset, preset === null);
      show(removePreset, store.presets.some((p) => p.name === preset));
      removePreset.textContent = `Remove “${preset}”`;
      show(quality, now.mode === 'manual');
      slider.value = now.quality;
      slider.style.setProperty('--part', `${(now.quality - 10) / 90}`);
      number.textContent = now.quality;
      show(images, !isDrawing);
      show(used.element, now.imageEngine === 'tinyPNG');
      show(metadata.element, now.imageEngine !== 'tinyPNG');
      qualityHint.textContent = isDrawing
        ? now.mode === 'lossless' ? 'Removes leftovers from the design app and touches nothing else.'
          : 'Tidies the drawing’s code. It looks the same, at any quality.'
        : { automatic: 'Finds the smallest image that still looks the same.',
          manual: 'Lower is smaller. Check the result in the comparison.', lossless: 'Keeps every pixel.' }[now.mode];
    },
  };
}

export const APPEARANCES = [
  { value: 'system', title: 'System', icon: 'system' }, { value: 'light', title: 'Light', icon: 'light' },
  { value: 'dark', title: 'Dark', icon: 'dark' },
];

export function options(store, backend, updates) {
  const appearance = choiceGrid({
    label: 'Appearance', choices: () => APPEARANCES, get: () => store.appearance, set: (value) => store.set('appearance', value),
  });

  const tells = switchRow('Keep Shekel up to date', undefined, () => updates.isOn, (on) => updates.turn(on));
  const status = h('span', {});
  const check = h('button', { className: 'tile', onclick: () => updates.check() }, 'Check Now');
  const download = h('button', {
    className: 'tile', title: 'Opens the download page in your browser', onclick: () => backend.openPage('download'),
  }, 'Download…');
  const install = h('button', { className: 'tile', onclick: () => updates.install() }, 'Install and Restart');

  const key = h('input', { type: 'password', autocomplete: 'off', 'aria-label': 'API key', oninput: () => sync() });
  const saveKey = h('button', { className: 'tile', onclick: () => { store.saveKey(key.value); key.value = ''; } }, 'Save Key');
  const removeKey = h('button', { className: 'tile red', onclick: () => store.saveKey('') }, 'Remove Key');
  const getKey = h('button', {
    className: 'tile', title: 'Opens tinypng.com in your browser', onclick: () => backend.openPage('tinyPngKey'),
  }, 'Get a Free Key…');
  const used = usage(store), problem = hint();

  function sync() {
    for (const part of [appearance, tells, used]) part.sync();
    status.textContent = updates.status;
    check.disabled = updates.isChecking;
    show(check, !updates.available);
    show(download, updates.available && !updates.canInstall);
    show(install, updates.available && updates.canInstall);
    install.disabled = updates.isChecking;
    key.placeholder = store.hasKey ? 'Saved on this computer' : 'API key';
    saveKey.disabled = !key.value.trim();
    show(removeKey, store.hasKey);
    show(getKey, !store.hasKey);
    show(used.element, store.hasKey);
    // With a key, the usage line already says it.
    show(problem, !store.hasKey && store.keyStatus);
    problem.textContent = store.keyStatus ?? '';
  }

  const element = h('div', { className: 'stack' },
    card('Appearance', 'system', appearance.element),
    card('Updates', 'update', tells.element, hint('Asks GitHub once a day, and installs a new version when you quit. Installed from a .msi or a .deb, Shekel only tells you. Nothing about you or your files is sent.'),
      h('div', { className: 'row' }, status, h('span', { className: 'gap' }), check, download, install)),
    card('TinyPNG', 'key', h('div', { className: 'row' }, key, saveKey, removeKey), used.element, problem,
      hint(`Images are uploaded only when you press Send. Each one uses 1 of the ${MONTHLY_CAP} free compressions a month, `
        + 'or 2 when the format changes. Shekel asks TinyPNG for the count before every upload and never goes past the free ones.'),
      h('div', {}, getKey)));
  return { element, sync };
}
