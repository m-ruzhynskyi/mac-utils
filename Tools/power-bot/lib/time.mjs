// Время. Часовой пояс всегда передаётся явно: у каждого получателя свой.
export const MIN = 60000, HOUR = 60 * MIN, DAY = 24 * HOUR;

export const dateIn = (t, tz) => new Date(t).toLocaleDateString('sv-SE', { timeZone: tz }); // YYYY-MM-DD
export const hm = (t, tz) => new Date(t).toLocaleTimeString('ru-RU', { timeZone: tz, hour: '2-digit', minute: '2-digit' });
export const hourIn = (t, tz) =>
  Number(new Date(t).toLocaleString('en-GB', { timeZone: tz, hour: '2-digit', hourCycle: 'h23' }));

export function tzOffset(t, tz) {
  const local = new Date(t).toLocaleString('sv-SE', { timeZone: tz }).replace(' ', 'T');
  return Date.parse(local + 'Z') - Math.floor(t / 1000) * 1000;
}
/** Полночь даты `YYYY-MM-DD` в поясе `tz` (UTC, мс). */
export function dayStart(dateStr, tz) {
  const utc = Date.parse(dateStr + 'T00:00:00Z');
  const first = utc - tzOffset(utc, tz);
  return utc - tzOffset(first, tz); // второй проход — на случай перевода часов около полуночи
}
export const shortDate = (t, tz) => new Date(t).toLocaleDateString('ru-RU', { timeZone: tz, day: 'numeric', month: 'short' });

function relativeDay(t, tz, now) {
  const d = dateIn(t, tz);
  if (d === dateIn(now, tz)) return 'сегодня';
  if (d === dateIn(now - DAY, tz)) return 'вчера';
  if (d === dateIn(now + DAY, tz)) return 'завтра';
  return null;
}
export const fmtWhen = (t, tz, now) => `${relativeDay(t, tz, now) ?? shortDate(t, tz)} в ${hm(t, tz)}`;
// «сегодня 18:00–22:00», «завтра 06:00–10:00»
export const fmtSpan = (a, b, tz, now) => `${relativeDay(a, tz, now) ?? shortDate(a, tz)} ${hm(a, tz)}–${hm(b, tz)}`;

export const times = (n) =>
  (n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 12 || n % 100 > 14) ? `${n} раза` : `${n} раз`);
export function dur(ms) {
  const m = Math.max(1, Math.round(ms / MIN));
  const h = Math.floor(m / 60);
  return h ? (m % 60 ? `${h} ч ${m % 60} мин` : `${h} ч`) : `${m} мин`;
}
export const hoursShort = (ms) => {
  const h = ms / HOUR;
  return h < 10 ? `${Math.round(h * 10) / 10} ч`.replace('.', ',') : `${Math.round(h)} ч`;
};
