// The picture before and after, with a line to drag between them.
// The counterpart of Sources/Shekel/CompareView.swift.

import { change, fileSize } from './format.js';
import { h, icon } from './dom.js';

const reducesMotion = matchMedia('(prefers-reduced-motion: reduce)');
const clamp = (value, low, high) => Math.min(high, Math.max(low, value));

export class Compare {
  #store; #address; #item = null; #before = null; #after = null; #shownAfter = null; #turn = 0;
  #split = 0.5; #zoom = null; #pan = { x: 0, y: 0 }; #wasWorking = false; #reveals = false;

  constructor(store, address) {
    this.#store = store;
    this.#address = address;
    this.stage = document.getElementById('stage');
    this.pixels = document.getElementById('pixels');
    this.under = h('div', { className: 'layer' });
    this.over = h('div', { className: 'layer over' });
    this.sweep = h('div', { className: 'sweep' });
    this.handle = h('div', {
      className: 'handle', tabIndex: 0, role: 'slider', 'aria-label': 'Comparison divider', 'aria-valuemin': 0, 'aria-valuemax': 100,
      onkeydown: (event) => {
        const step = { ArrowLeft: -0.05, ArrowRight: 0.05 }[event.key];
        if (step) { event.preventDefault(); this.#moveLine(this.#split + step); }
      },
    }, h('span', {}, icon('compare')));
    this.left = h('div', { className: 'tags' });
    this.right = h('div', { className: 'tags right' });
    this.stage.append(this.under, this.over, this.sweep, this.handle, this.left, this.right);
    this.zoom = [[null, 'Fit'], [1, '100%'], [2, '200%'], [4, '400%']].map(([value, title]) => {
      const button = h('button', { onclick: () => this.#setZoom(value) }, title);
      return { value, button };
    });
    document.getElementById('zoom').append(...this.zoom.map((z) => z.button));
    this.#listen();
    new ResizeObserver(() => this.#place()).observe(this.stage);
  }

  #listen() {
    let start = null;
    this.stage.addEventListener('pointerdown', (event) => {
      if (event.button !== 0 || event.target.closest('button')) return;
      start = { x: event.clientX, y: event.clientY, pan: { ...this.#pan }, line: event.target.closest('.handle') !== null };
      this.stage.setPointerCapture(event.pointerId);
    });
    this.stage.addEventListener('pointermove', (event) => {
      if (!start) return;
      const [x, y] = [event.clientX - start.x, event.clientY - start.y];
      if (!start.moved && Math.hypot(x, y) < 2) return;
      start.moved = true;
      // Zoomed in, dragging moves the picture. Fitted, it moves the line.
      if (start.line || this.#zoom === null) {
        const box = this.stage.getBoundingClientRect();
        this.#moveLine((event.clientX - box.left) / box.width);
      } else {
        this.#pan = { x: start.pan.x + x, y: start.pan.y + y };
        this.#place();
      }
    });
    for (const end of ['pointerup', 'pointercancel']) this.stage.addEventListener(end, () => { start = null; });
    this.stage.addEventListener('dblclick', (event) => {
      if (!event.target.closest('button, .handle')) this.#setZoom(this.#zoom === null ? 1 : null);
    });
  }

  /** Brings the view up to date with the selected file. */
  update() {
    const item = this.#store.selected;
    if (!item) { this.#item = null; return; }
    if (item !== this.#item) {
      this.#item = item;
      this.#turn++;
      this.#before = this.#after = this.#shownAfter = null;
      this.#wasWorking = this.#reveals = false;
      this.#split = 0.5;
      this.#zoom = null;
      this.#pan = { x: 0, y: 0 };
      this.under.replaceChildren();
      this.over.replaceChildren();
      this.#loadBefore(item);
    }
    const { state } = item, working = this.#isWorking(item);
    if (working && !this.#wasWorking) this.#reveals = true;
    this.#wasWorking = working;

    const result = state.type === 'done' && state.outcome.changed ? state.outcome.id : null;
    if (result === null) {
      if (!working) { this.#shownAfter = this.#after = null; this.over.replaceChildren(); this.#reveals = false; }
    } else if (result !== this.#shownAfter) {
      this.#shownAfter = result;
      this.#loadAfter(item, result);
    }
    this.#label(item, working);
    this.#place();
    if (!working && this.#after && this.#reveals) this.#reveal();
  }

  #isWorking(item) {
    // In a run the line moves even for a file that was ready, until the run ends.
    return item.state.type === 'working' || (this.#store.run?.items.includes(item) ?? false);
  }

  async #loadBefore(item) {
    const turn = this.#turn;
    // A replaced file has only the new picture left to show.
    const id = item.state.type === 'replaced' ? item.state.outcome.id : item.id;
    const picture = await this.#load(id, item.kind);
    if (turn !== this.#turn) return;
    this.#before = picture;
    this.under.replaceChildren(picture ?? h('p', { className: 'nothing' }, 'This file has no preview.'));
    this.#place();
  }

  async #loadAfter(item, id) {
    const turn = this.#turn, picture = await this.#load(id, item.kind);
    if (turn !== this.#turn || id !== this.#shownAfter) return;
    this.#after = picture;
    this.over.replaceChildren(...(picture ? [picture] : []));
    this.update();
  }

  /** The file itself when the web view can show it, otherwise a picture made from it. */
  async #load(id, kind) {
    for (const what of kind === 'svg' ? ['picture'] : ['file', 'picture']) {
      const picture = h('img', { alt: '', draggable: false, src: this.#address(id, what) });
      try { await picture.decode(); return picture; } catch { /* the next way */ }
    }
    return null;
  }

  /** The line comes in from the right and uncovers the result. */
  #reveal() {
    this.#reveals = false;
    if (reducesMotion.matches) return this.#moveLine(0.5);
    const began = performance.now();
    const step = (now) => {
      const t = clamp((now - began) / 700, 0, 1);
      this.#moveLine(1 - 0.5 * (1 - (1 - t) ** 3));
      if (t < 1) requestAnimationFrame(step);
    };
    this.#moveLine(1);
    requestAnimationFrame(step);
  }

  #moveLine(split) { this.#split = clamp(split, 0, 1); this.#place(); }
  #setZoom(zoom) { this.#zoom = zoom; this.#pan = { x: 0, y: 0 }; this.#place(); }

  #place() {
    const { clientWidth: width, clientHeight: height } = this.stage, before = this.#before;
    const working = this.#item !== null && this.#isWorking(this.#item);
    const compares = this.#after !== null && !working;
    this.stage.style.setProperty('--line', `${this.#split * 100}%`);
    this.over.hidden = this.handle.hidden = !compares;
    this.sweep.hidden = !working || before === null;
    this.handle.setAttribute('aria-valuenow', Math.round(this.#split * 100));
    this.stage.classList.toggle('zoomed', this.#zoom !== null);
    for (const { value, button } of this.zoom) button.setAttribute('aria-pressed', value === this.#zoom);
    this.pixels.textContent = '';
    if (!before || !width) return;

    // 100% is one image pixel per screen pixel, whatever the screen's scaling.
    const { naturalWidth, naturalHeight } = before;
    const scale = this.#zoom !== null ? this.#zoom / devicePixelRatio
      : Math.min((width - 24) / naturalWidth, (height - 24) / naturalHeight, 1);
    const [w, tall] = [Math.max(1, naturalWidth * scale), Math.max(1, naturalHeight * scale)];
    const limit = { x: Math.max(0, (w - width) / 2), y: Math.max(0, (tall - height) / 2) };
    this.#pan = { x: clamp(this.#pan.x, -limit.x, limit.x), y: clamp(this.#pan.y, -limit.y, limit.y) };
    for (const picture of [before, this.#after]) {
      if (!picture) continue;
      // The same frame for both even if one was resized, so details line up.
      Object.assign(picture.style, {
        width: `${w}px`, height: `${tall}px`,
        left: `${(width - w) / 2 + this.#pan.x}px`, top: `${(height - tall) / 2 + this.#pan.y}px`,
        imageRendering: (this.#zoom ?? 0) > 1 ? 'pixelated' : 'auto',
      });
    }
    if (this.#item.kind === 'svg') return;
    const after = this.#after, size = `${naturalWidth} × ${naturalHeight}`;
    this.pixels.textContent = after && after.naturalWidth !== naturalWidth
      ? `${size} → ${after.naturalWidth} × ${after.naturalHeight}` : size;
  }

  #label(item, working) {
    const { type, outcome, reason } = item.state;
    const sizes = () => `${fileSize(outcome.bytes)}, ${change(item.bytes, outcome.bytes)}`;
    this.left.replaceChildren(...(type === 'replaced' ? [] : [tag('Original', fileSize(item.bytes))]));
    const right = working ? [tag('Compressing…')]
      : type === 'done' && outcome.changed ? [tag('Compressed', sizes(), outcome.note)]
      : type === 'done' ? [tag(outcome.note ?? 'No change')]
      : type === 'replaced' ? [tag('Replaced', `${fileSize(item.bytes)} → ${sizes()}`)]
      : type === 'awaiting' ? [tag('Waiting to be sent to TinyPNG')]
      : type === 'failed' ? [tag('Not compressed', null, reason),
        h('button', { className: 'quiet', onclick: () => this.#store.retry(item) }, 'Try Again')]
      : [tag('Waiting')];
    this.right.replaceChildren(...right);
  }
}

function tag(title, value, note) {
  return h('div', { className: 'tag' }, h('small', {}, title), value && h('strong', {}, value), note && h('p', {}, note));
}
