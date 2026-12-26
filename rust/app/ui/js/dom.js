/** Makes an element. Text goes in as text, never as HTML: file names come from outside. */
export function h(tag, props = {}, ...children) {
  const element = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith('on')) element.addEventListener(key.slice(2), value);
    else if (key in element && key !== 'list') element[key] = value;
    else element.setAttribute(key, value === true ? '' : value);
  }
  element.append(...children.filter((child) => child !== null && child !== undefined && child !== false));
  return element;
}

export function icon(name) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  const use = document.createElementNS('http://www.w3.org/2000/svg', 'use');
  svg.setAttribute('class', 'icon');
  svg.setAttribute('aria-hidden', 'true');
  use.setAttribute('href', `icons.svg#${name}`);
  svg.append(use);
  return svg;
}

let groups = 0;

/** Every option in view, one click each. Real radio buttons, so the arrow keys work.
 *  `choices` is a function: titles change, and presets come and go. */
export function choiceGrid({ label, choices, columns = 3, large = false, get, set }) {
  const group = `choice-${++groups}`;
  const element = h('div', { className: `choices${large ? ' large' : ''}`, role: 'radiogroup', 'aria-label': label });
  element.style.setProperty('--columns', columns);
  let shown = '';
  function sync() {
    const current = choices(), key = JSON.stringify(current);
    if (key !== shown) {
      shown = key;
      element.replaceChildren(...current.map(({ value, title, icon: symbol, caption }, index) => h('label',
        { className: 'choice', title: large ? undefined : caption },
        h('input', { type: 'radio', name: group, value: String(index), onclick: () => { set(value); sync(); } }),
        symbol && icon(symbol),
        h('span', { className: 'choice-title' }, title),
        large && caption && h('small', {}, caption))));
    }
    const value = get();
    element.querySelectorAll('input').forEach((input, index) => { input.checked = current[index].value === value; });
  }
  return { element, sync };
}

export function card(title, symbol, ...children) {
  return h('section', { className: 'card' }, h('h2', {}, icon(symbol), title), ...children);
}

export function switchRow(title, help, get, set) {
  const input = h('input', { type: 'checkbox', role: 'switch', onchange: () => set(input.checked) });
  return { element: h('label', { className: 'switch', title: help }, h('span', {}, title), input), sync() { input.checked = get(); } };
}

export const hint = (text = '') => h('p', { className: 'hint' }, text);
export const field = (text) => h('p', { className: 'field' }, text);
