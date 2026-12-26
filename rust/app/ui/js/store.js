// What the window shows and does, with no window in it, so it can be tested.
// The counterpart of Sources/Shekel/Store.swift.

import { count, fileSize } from './format.js';

export const MONTHLY_CAP = 500;

export const PLAIN = Object.freeze({
  mode: 'automatic', quality: 75, imageEngine: 'local', imageFormat: null, imageMaxSide: null, keepMetadata: false,
});

export const BUILT_IN = [
  { name: 'Balanced', icon: 'balanced', recipe: PLAIN },
  { name: 'Web', icon: 'web', recipe: { ...PLAIN, imageFormat: 'webp', imageMaxSide: 2000 } },
  { name: 'Email', icon: 'email', recipe: { ...PLAIN, imageFormat: 'jpeg', imageMaxSide: 1600 } },
  { name: 'Lossless', icon: 'lossless', recipe: { ...PLAIN, mode: 'lossless' } },
];

const same = (a, b) => Object.keys(PLAIN).every((key) => a[key] === b[key]);

/** Changes only when a setting that affects this kind of file changes. */
export function signature(recipe, kind) {
  if (kind === 'svg') return `${recipe.mode === 'lossless'}/${recipe.keepMetadata}`;
  // TinyPNG picks its own quality, so ours is irrelevant to the result.
  if (recipe.imageEngine === 'tinyPNG') return `tiny/${recipe.imageFormat}/${recipe.imageMaxSide}`;
  const quality = recipe.mode === 'manual' ? recipe.quality : 0;
  return `${recipe.mode}/${quality}/${recipe.imageFormat}/${recipe.imageMaxSide}/${recipe.keepMetadata}`;
}

const wait = (ms) => new Promise((done) => setTimeout(done, Math.max(0, ms)));
const isRunning = (item) => item.state.type === 'queued' || item.state.type === 'working';

export class Store {
  items = [];
  selected = null;
  run = null;
  /** How the last run ended, until the list or the settings change. */
  summary = null;
  message = null;
  confirmingReplace = false;
  hasKey = false;
  used = null;
  keyStatus = null;

  #backend; #storage; #times; #listeners = []; #jobs = 0; #debounce = null;

  /** `times` exists so that tests don't wait. */
  constructor(backend, storage, times = {}) {
    this.#backend = backend;
    this.#storage = storage;
    this.#times = { debounce: 350, shown: 700, shortestRun: 1500, tick: 50, ...times };
    this.recipe = { ...PLAIN, ...this.#load('recipe', {}) };
    this.presets = this.#load('presets', []);
    this.appearance = this.#load('appearance', 'system');
    this.saveMode = this.#load('saveMode', 'beside');
    this.saveFolder = this.#load('saveFolder', null);
    this.namePattern = this.#load('namePattern', '{name}-compact');
    this.showsWelcome = !this.#load('welcomed', false);
    this.showsInspector = this.#load('showsInspector', true);
  }

  subscribe(listener) { this.#listeners.push(listener); }
  #changed() { for (const listener of this.#listeners) listener(); }

  #load(key, fallback) {
    try { return JSON.parse(this.#storage.getItem(key)) ?? fallback; } catch { return fallback; }
  }

  /** Sets something that is remembered. */
  set(key, value) {
    this[key] = value;
    this.#storage.setItem(key, JSON.stringify(value));
    // Saved results can be saved again somewhere else.
    if (['saveMode', 'saveFolder', 'namePattern'].includes(key)) {
      for (const item of this.items) item.savedSignature = null;
      this.summary = null;
    }
    this.#changed();
  }

  finishWelcome() { this.showsWelcome = false; this.set('welcomed', true); }
  say(message) { this.message = message; this.#changed(); }

  // The list.

  /** What the main button would compress and save. */
  get pending() {
    return this.items.filter(({ state, signature, savedSignature }) => {
      if (state.type === 'done') return state.outcome.changed && !(signature && signature === savedSignature);
      return ['idle', 'queued', 'working'].includes(state.type);
    });
  }

  get awaitingSend() { return this.items.filter((item) => item.state.type === 'awaiting'); }

  async add(paths) {
    if (!paths.length) return;
    const { files, skipped } = await this.#backend.add(paths);
    const added = new Set(files.map((file) => file.path));
    // A replaced file can come back to be compressed again.
    this.items = this.items.filter((item) => item.state.type !== 'replaced' || !added.has(item.path));
    if (!this.items.includes(this.selected)) this.selected = null;
    this.summary = null;
    const known = new Set(this.items.map((item) => item.path));
    for (const file of files) {
      if (known.has(file.path)) continue;
      known.add(file.path);
      const item = this.#item(file);
      this.items.push(item);
      this.#schedule(item);
    }
    if (skipped) {
      this.message = `${count(skipped, 'file was', 'files were')} skipped. Shekel takes JPEG, PNG, WebP, AVIF, `
        + 'TIFF, BMP and SVG here. GIF, HEIC, PDF and video work only in Shekel for Mac for now.';
    }
    if (!this.selected && this.items.length) this.select(this.items[0]);
    this.#changed();
  }

  #item(file) {
    return { ...file, state: { type: 'idle' }, signature: null, savedSignature: null, results: new Map(), job: null, paying: null };
  }

  /** The selected file is compressed at once, so there is something to compare. */
  select(item) {
    this.selected = item;
    if (item?.state.type === 'idle') this.#schedule(item);
    this.#changed();
  }

  remove(item) {
    const index = this.items.indexOf(item);
    if (this.run || index < 0) return;
    this.#stop(item);
    this.items.splice(index, 1);
    this.summary = null;
    if (this.selected === item) this.select(this.items[Math.min(index, this.items.length - 1)] ?? null);
    this.#changed();
  }

  clear() {
    if (this.run) return;
    this.items.forEach((item) => this.#stop(item));
    this.items = [];
    this.selected = null;
    this.summary = null;
    this.#changed();
  }

  // Compressing.

  setRecipe(part) {
    const recipe = { ...this.recipe, ...part };
    if (same(recipe, this.recipe)) return;
    this.summary = null;
    this.set('recipe', recipe);
    // Long enough that dragging the slider doesn't start an encode per step.
    clearTimeout(this.#debounce);
    this.#debounce = setTimeout(() => this.#applyRecipe(), this.#times.debounce);
  }

  #applyRecipe() {
    clearTimeout(this.#debounce);
    this.#debounce = null;
    for (const item of this.items) {
      if (item.signature !== signature(this.recipe, item.kind)) this.#schedule(item);
    }
    this.#changed();
  }

  get preset() { return [...BUILT_IN, ...this.presets].find((preset) => same(preset.recipe, this.recipe))?.name ?? null; }

  savePreset(name) {
    name = name.trim();
    if (!name || BUILT_IN.some((preset) => preset.name === name)) return;
    this.set('presets', [...this.presets.filter((p) => p.name !== name), { name, icon: 'star', recipe: this.recipe }]);
  }

  removePreset(name) { this.set('presets', this.presets.filter((preset) => preset.name !== name)); }

  #stop(item) {
    // An upload under way is paid for, so it goes on and its result is kept.
    if (item.job !== null && item.job !== item.paying?.job) this.#backend.cancel(item.job);
    item.job = null;
  }

  #schedule(item) {
    if (item.state.type === 'replaced') return;
    const wanted = signature(this.recipe, item.kind);
    item.signature = wanted;
    if (item.paying?.signature === wanted) {
      // Already uploaded with these settings: sending it again would pay twice.
      item.job = item.paying.job;
      item.state = { type: 'working' };
      return;
    }
    this.#stop(item);
    if (item.results.has(wanted)) {
      item.state = { type: 'done', outcome: item.results.get(wanted) };
    } else if (item.kind === 'image' && this.recipe.imageEngine === 'tinyPNG') {
      item.state = { type: 'awaiting' };
    } else if (item !== this.selected) {
      item.signature = null;
      item.state = { type: 'idle' };
    } else {
      this.#start(item);
    }
  }

  sendToTinyPNG() {
    if (!this.hasKey) return this.say('Add your TinyPNG API key in Settings.');
    for (const item of this.awaitingSend) this.#start(item);
    this.#changed();
  }

  async retry(item) {
    // It may have changed since, so everything known about it could be from an older version.
    const { files } = await this.#backend.add([item.path]);
    const index = this.items.indexOf(item);
    if (index < 0) return;
    if (!files.length) return this.say(`${item.name} can’t be found. Check that it is still in its folder.`);
    this.#stop(item);
    this.items[index] = this.#item(files[0]);
    this.select(this.items[index]);
  }

  async #start(item) {
    const job = ++this.#jobs, recipe = this.recipe, wanted = signature(recipe, item.kind);
    const pays = item.kind === 'image' && recipe.imageEngine === 'tinyPNG';
    Object.assign(item, { job, signature: wanted, state: { type: 'queued' } });
    let state, began = Date.now();
    try {
      const reply = await this.#backend.compress(job, item.id, recipe, () => {
        began = Date.now();
        if (pays) item.paying = { job, signature: wanted };
        if (item.job === job) { item.state = { type: 'working' }; this.#changed(); }
      });
      if (reply.used !== null) this.used = reply.used;
      if (reply.outcome) item.results.set(wanted, reply.outcome);
      state = reply.outcome ? { type: 'done', outcome: reply.outcome } : { type: 'failed', reason: reply.error };
    } catch (error) {
      state = { type: 'failed', reason: String(error) };
    }
    if (item.paying?.job === job) item.paying = null;
    // Shorter than this, the animation is a flicker instead of a sign of work.
    await wait(began + this.#times.shown - Date.now());
    // Newer work may own the file by now.
    if (item.job === job) { item.job = null; item.state = state; }
    this.#changed();
  }

  // Saving.

  requestRun() {
    if (this.run || !this.pending.length) return;
    if (this.saveMode === 'replace') { this.confirmingReplace = true; this.#changed(); } else this.startRun();
  }

  /** Compresses everything first and writes after, so that cancelling in between leaves
   *  every original as it was. */
  async startRun() {
    if (this.run) return;
    // Settings changed a moment ago count.
    if (this.#debounce) this.#applyRecipe();
    const items = this.pending, began = Date.now();
    if (!items.length) return;
    this.summary = null;
    const run = this.run = { items, progress: 0, finished: 0, saving: false, cancelled: false };
    for (const item of items) if (item.state.type === 'idle') this.#start(item);
    this.#changed();
    while (!run.cancelled) {
      const time = Math.min(1, (Date.now() - began) / this.#times.shortestRun);
      const done = { idle: 0, queued: 0, working: 0.5 };
      const work = items.reduce((sum, item) => sum + (done[item.state.type] ?? 1), 0) / items.length;
      run.progress = Math.min(time, work);
      run.finished = items.filter((item) => !isRunning(item) && item.state.type !== 'idle').length;
      this.#changed();
      if (time >= 1 && !items.some(isRunning)) break;
      await wait(this.#times.tick);
    }
    await this.#finish(run);
  }

  cancelRun() { if (this.run) this.run.cancelled = true; }

  async #finish(run) {
    let saved = 0, failed = 0, unchanged = 0, freed = 0;
    if (!run.cancelled) { run.saving = true; this.#changed(); }
    for (const item of run.items) {
      if (run.cancelled) break;
      if (!this.items.includes(item)) continue;
      const { outcome } = item.state;
      if (!outcome) failed++;
      else if (!outcome.changed) unchanged++;
      else if (await this.#save(item, outcome)) { saved++; freed += item.bytes - outcome.bytes; } else failed++;
    }
    for (const item of run.items) {
      if (!isRunning(item)) continue;
      this.#stop(item);
      item.signature = null;
      item.state = { type: 'idle' };
    }
    this.run = null;
    if (this.selected?.state.type === 'idle') this.#schedule(this.selected);

    const files = `${count(saved, 'file')} ${this.saveMode === 'replace' ? 'replaced' : 'saved'}`;
    const parts = run.cancelled ? [saved ? `Cancelled after ${files}` : 'Cancelled, nothing was changed'] : saved ? [files] : [];
    if (!run.cancelled && freed > 0) parts.push(`${fileSize(freed)} freed`);
    if (unchanged) parts.push(`${unchanged} already small`);
    if (failed) parts.push(`${failed} failed`);
    this.summary = parts.join(', ');
    this.#changed();
  }

  async #save(item, outcome) {
    const mode = this.saveMode;
    try {
      const target = await this.#backend.save(item.id, outcome.id, mode, this.saveFolder, this.namePattern);
      item.savedSignature = item.signature;
      if (mode === 'replace') Object.assign(item, target, { state: { type: 'replaced', outcome } });
      return true;
    } catch (error) {
      item.state = { type: 'failed', reason: String(error) };
      return false;
    }
  }

  async chooseSaveFolder() {
    const folder = await this.#backend.chooseFolder('Choose where the new files go');
    if (!folder) return this.#changed();
    this.set('saveFolder', folder);
    this.set('saveMode', 'folder');
  }

  // TinyPNG.

  async loadKey() {
    this.hasKey = await this.#backend.hasKey();
    this.#changed();
    if (this.hasKey) await this.#askUsage();
  }

  async saveKey(key) {
    try { await this.#backend.saveKey(key); } catch (error) {
      this.keyStatus = String(error);
      return this.#changed();
    }
    Object.assign(this, { hasKey: key.trim() !== '', used: null, keyStatus: null });
    this.#changed();
    if (this.hasKey) await this.#askUsage();
  }

  async #askUsage() {
    this.keyStatus = null;
    try { this.used = await this.#backend.keyUsage(); } catch (error) { this.keyStatus = String(error); }
    this.#changed();
  }
}
