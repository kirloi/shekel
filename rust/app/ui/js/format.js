/** “2.9 MB”, counted in thousands. */
export function fileSize(bytes) {
  if (bytes < 1000) return `${bytes} ${bytes === 1 ? 'byte' : 'bytes'}`;
  const units = ['kB', 'MB', 'GB', 'TB'];
  let value = bytes / 1000, unit = 0;
  // 999.6 kB would round to “1000 kB”.
  while (value >= 999.5 && unit < units.length - 1) { value /= 1000; unit++; }
  const digits = unit === 0 ? 0 : unit === 1 ? 1 : 2;
  return `${Number(value.toFixed(digits)).toLocaleString('en')} ${units[unit]}`;
}

/** “−74%”, or “+3%” when a requested conversion came out larger. */
export function change(before, after) {
  if (!(before > 0)) return '';
  const percent = Math.round((after - before) / before * 100);
  return percent === 0 ? '0%' : percent < 0 ? `−${-percent}%` : `+${percent}%`;
}

export const count = (n, one, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
