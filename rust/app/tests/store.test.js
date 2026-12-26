// `node --test app/tests/`

import assert from 'node:assert/strict';
import { test } from 'node:test';

import { change, fileSize } from '../ui/js/format.js';
import { Store, signature } from '../ui/js/store.js';

const TIMES = { debounce: 5, shown: 0, shortestRun: 0, tick: 1 };
const pause = (ms = 20) => new Promise((done) => setTimeout(done, ms));

/** Stands in for the Rust side. Every file shrinks to a tenth. */
function fake(options = {}) {
  let files = 0, results = 1000;
  const calls = { compress: [], cancel: [], save: [] }, ends = new Map();
  const backend = {
    calls,
    async add(paths) {
      const known = paths.filter((p) => /\.(png|svg)$/.test(p));
      return {
        files: known.map((path) => ({ id: ++files, path, name: path, kind: path.endsWith('svg') ? 'svg' : 'image', bytes: 1000 })),
        skipped: paths.length - known.length,
      };
    },
    async compress(job, id, recipe, started) {
      calls.compress.push({ job, id, recipe });
      started();
      if (options.holds) await new Promise((end, stop) => ends.set(job, { end, stop }));
      if (options.fails?.includes(id)) return { outcome: null, error: 'Broken', used: null };
      const changed = !options.small?.includes(id);
      return { outcome: { id: changed ? ++results : id, bytes: changed ? 100 : 1000, changed, note: null }, error: null, used: 7 };
    },
    cancel(job) { calls.cancel.push(job); ends.get(job)?.stop('Cancelled.'); },
    finish(job) { ends.get(job).end(); },
    async save(original, result, mode) { calls.save.push({ original, result, mode }); return { path: `new-${original}`, name: `new-${original}` }; },
    hasKey: async () => true, keyUsage: async () => 5, saveKey: async () => {}, chooseFolder: async () => 'C:\\Out',
  };
  return backend;
}

function make(options, saved = {}) {
  const data = new Map(Object.entries(saved).map(([key, value]) => [key, JSON.stringify(value)]));
  const storage = { getItem: (key) => data.get(key) ?? null, setItem: (key, value) => data.set(key, value) };
  const backend = fake(options);
  return { backend, storage, store: new Store(backend, storage, TIMES) };
}
const states = (store) => store.items.map((item) => item.state.type);

test('sizes and changes read like on the Mac', () => {
  assert.deepEqual([1, 999, 245_000, 999_600, 2_900_000, 5_000_000, 1_234_000_000].map(fileSize),
    ['1 byte', '999 bytes', '245 kB', '1 MB', '2.9 MB', '5 MB', '1.23 GB']);
  assert.deepEqual([change(100, 26), change(100, 103), change(1000, 999), change(0, 5)], ['−74%', '+3%', '0%', '']);
});

test('only the selected file is compressed on adding', async () => {
  const { store, backend } = make();
  await store.add(['a.png', 'b.png', 'a.png', 'notes.txt']);
  await pause();
  assert.deepEqual(states(store), ['done', 'idle']);
  assert.match(store.message, /^1 file was skipped/);
  store.select(store.items[1]);
  await pause();
  assert.deepEqual(states(store), ['done', 'done']);
  await store.add(['a.png']);
  assert.equal(store.items.length, 2);
  assert.equal(backend.calls.compress.length, 2);
});

test('a run compresses everything, then saves', async () => {
  const { store, backend } = make({ small: [2], fails: [3] });
  await store.add(['a.png', 'b.png', 'c.png', 'd.svg']);
  await store.startRun();
  assert.deepEqual(backend.calls.save.map((s) => s.original), [1, 4]);
  assert.equal(store.summary, '2 files saved, 2 kB freed, 1 already small, 1 failed');
  assert.equal(store.run, null);
  // Saved files are done until the destination changes.
  assert.equal(store.pending.length, 0);
  store.set('namePattern', 'web-{name}');
  assert.equal(store.pending.length, 2);
});

test('cancelling a run writes nothing', async () => {
  const { store, backend } = make({ holds: true });
  await store.add(['a.png', 'b.png']);
  const run = store.startRun();
  await pause();
  assert.deepEqual(states(store), ['working', 'working']);
  store.cancelRun();
  await run;
  assert.equal(backend.calls.save.length, 0);
  assert.equal(backend.calls.cancel.length, 2);
  assert.equal(store.summary, 'Cancelled, nothing was changed');
  // The selected one starts again, to compare.
  assert.deepEqual(states(store), ['working', 'idle']);
});

test('replacing asks first', async () => {
  const { store, backend } = make({}, { saveMode: 'replace' });
  await store.add(['a.png']);
  store.requestRun();
  assert.equal(store.confirmingReplace, true);
  assert.equal(store.run, null);
  await store.startRun();
  assert.equal(backend.calls.save[0].mode, 'replace');
  assert.deepEqual(states(store), ['replaced']);
  assert.equal(store.items[0].path, 'new-1');
  assert.equal(store.pending.length, 0);
});

test('going back to earlier settings compresses nothing again', async () => {
  const { store, backend } = make();
  await store.add(['a.png']);
  await pause();
  store.setRecipe({ mode: 'lossless' });
  await pause();
  store.setRecipe({ mode: 'automatic' });
  await pause();
  assert.deepEqual(states(store), ['done']);
  assert.equal(backend.calls.compress.length, 2);
});

test('a run uses the settings on screen, even changed a moment ago', async () => {
  const { store, backend } = make();
  await store.add(['a.png']);
  await pause();
  store.setRecipe({ imageFormat: 'webp' });
  await store.startRun();
  assert.equal(backend.calls.compress.at(-1).recipe.imageFormat, 'webp');
  assert.equal(backend.calls.save[0].result, 1002);
});

test('TinyPNG waits for Send', async () => {
  const { store, backend } = make({}, { recipe: { imageEngine: 'tinyPNG' } });
  await store.add(['a.png', 'b.svg']);
  await pause();
  assert.deepEqual(states(store), ['awaiting', 'idle']);
  await store.startRun();
  assert.equal(backend.calls.compress.filter((c) => c.id === 1).length, 0);
  store.sendToTinyPNG();
  assert.match(store.message, /API key/);
  await store.loadKey();
  store.sendToTinyPNG();
  await pause();
  assert.equal(store.items[0].state.type, 'done');
  assert.equal(store.used, 7);
});

test('an upload is never paid twice', async () => {
  const { store, backend } = make({ holds: true }, { recipe: { imageEngine: 'tinyPNG' } });
  await store.loadKey();
  await store.add(['a.png']);
  store.sendToTinyPNG();
  await pause();
  const [{ job }] = backend.calls.compress;
  // Away and back while it uploads: the same upload is picked up again.
  store.setRecipe({ imageFormat: 'webp' });
  await pause();
  assert.deepEqual(states(store), ['awaiting']);
  assert.deepEqual(backend.calls.cancel, []);
  store.setRecipe({ imageFormat: null });
  await pause();
  assert.deepEqual(states(store), ['working']);
  backend.finish(job);
  await pause();
  assert.deepEqual(states(store), ['done']);
  assert.equal(backend.calls.compress.length, 1);
});

test('removing a file stops its work and selects the next', async () => {
  const { store, backend } = make({ holds: true });
  await store.add(['a.png', 'b.png']);
  store.remove(store.items[0]);
  assert.equal(backend.calls.cancel.length, 1);
  assert.equal(store.selected.path, 'b.png');
  store.clear();
  assert.equal(store.selected, null);
});

test('settings are remembered', async () => {
  const { store, backend, storage } = make();
  store.setRecipe({ mode: 'manual', quality: 60 });
  store.savePreset('Mine');
  store.savePreset('Web');
  await store.chooseSaveFolder();
  const again = new Store(backend, storage, TIMES);
  assert.equal(again.preset, 'Mine');
  assert.equal(again.presets.length, 1);
  assert.deepEqual([again.saveMode, again.saveFolder], ['folder', 'C:\\Out']);
});

test('a setting changes only its own kind', () => {
  const { recipe } = make().store;
  assert.equal(signature(recipe, 'svg'), signature({ ...recipe, imageFormat: 'webp' }, 'svg'));
  assert.notEqual(signature(recipe, 'image'), signature({ ...recipe, imageFormat: 'webp' }, 'image'));
  // The slider's number counts only in manual mode.
  assert.equal(signature(recipe, 'image'), signature({ ...recipe, quality: 20 }, 'image'));
});
