// Статистика: когда свет был, когда не было, сколько. Без сети: только state.
import { DAY, HOUR, dateIn, dayStart, dur, fmtWhen, hm, hoursShort } from './time.mjs';
import { unseenGaps } from './engine.mjs';
import { intervals, validDay } from './schedule.mjs';

const iso = (t) => new Date(t).toISOString();

/** Отключения (увиденные) как [start, end]; текущее — до `now`. */
export function outageSpans(state, now) {
  const list = state.outage ? [...state.history, { start: state.outage.start, end: iso(now), scheduled: state.outage.scheduled }] : state.history;
  return list.map((h) => ({ start: Date.parse(h.start), end: Date.parse(h.end), scheduled: h.scheduled }));
}

/**
 * Лента промежутка [from, min(to, now)): [{ kind: 'on'|'off'|'unknown', start, end }].
 * Отключение важнее «нет данных»: если его видели, оно считается целиком.
 */
export function segments(state, from, to, now) {
  const end = Math.min(to, now);
  if (end <= from) return [];
  const off = outageSpans(state, now).map((o) => [o.start, o.end]);
  const tracked = state.trackingSince ? Date.parse(state.trackingSince) : now;
  const unknown = [[-Infinity, tracked], ...unseenGaps(state, now)];
  const cuts = new Set([from, end]);
  for (const [a, b] of [...off, ...unknown]) for (const t of [a, b]) if (t > from && t < end) cuts.add(t);
  const points = [...cuts].sort((a, b) => a - b);
  const inside = (list, t) => list.some(([a, b]) => a <= t && t < b);
  const out = [];
  for (let i = 0; i < points.length - 1; i++) {
    const [a, b] = [points[i], points[i + 1]];
    const kind = inside(off, a) ? 'off' : inside(unknown, a) ? 'unknown' : 'on';
    const last = out.at(-1);
    if (last && last.kind === kind) last.end = b;
    else out.push({ kind, start: a, end: b });
  }
  return out;
}

/** Итоги промежутка: время по видам, число отключений (начавшихся внутри), вне графика, самое долгое. */
export function totals(state, from, to, now) {
  const sum = { on: 0, off: 0, unknown: 0 };
  for (const s of segments(state, from, to, now)) sum[s.kind] += s.end - s.start;
  const started = outageSpans(state, now).filter((o) => o.start >= from && o.start < Math.min(to, now));
  return {
    ...sum,
    count: started.length,
    unplanned: started.filter((o) => o.scheduled === false).length,
    longest: started.reduce((m, o) => Math.max(m, o.end - o.start), 0),
  };
}

const ICON = { on: '💡', off: '⚡', unknown: '▫️' };
const pct = (part, whole) => (whole ? `${Math.round((part / whole) * 100)}%` : '—');

const hm24 = (t, tz) => (hm(t, tz) === '00:00' ? '24:00' : hm(t, tz));
const short = (ms) => (ms < HOUR ? (ms ? dur(ms) : '0 мин') : hoursShort(ms));
const trackedFrom = (state, now) => (state.trackingSince ? Date.parse(state.trackingSince) : now);

function timeline(state, start, end, tz, now, max = 12) {
  // До начала слежения — не «нет данных», а просто пусто.
  const tracked = trackedFrom(state, now);
  const list = segments(state, Math.max(start, tracked), end, now);
  const lines = list.slice(-max).map((s) => {
    const until = s.end >= now ? 'сейчас' : hm24(s.end, tz);
    const label = s.kind === 'unknown' ? 'нет данных' : dur(s.end - s.start);
    return `${ICON[s.kind]} ${hm(s.start, tz)}–${until} · ${label}`;
  });
  if (list.length > max) lines.unshift(`… ещё ${list.length - max}`);
  return lines;
}

function dayBlock(state, config, date, title, tz, now) {
  const start = dayStart(date, config.homeTz);
  const tracked = trackedFrom(state, now);
  if (tracked >= Math.min(start + DAY, now)) return [`<b>${title}</b>`, '<i>нет данных — тогда я ещё не следил</i>'];
  const t = totals(state, start, start + DAY, now);
  const lines = [`<b>${title}</b>`];
  if (tracked > start) lines.push(`<i>слежу с ${hm(tracked, tz)}</i>`);
  lines.push(...timeline(state, start, start + DAY, tz, now));
  if (t.on + t.off) lines.push(`Итого: свет ${t.on ? dur(t.on) : '0 мин'} · без света ${t.off ? dur(t.off) : '0 мин'}`);
  return lines;
}

function periodLine(state, label, from, tz, now) {
  const tracked = trackedFrom(state, now);
  const t = totals(state, Math.max(from, tracked), now, now);
  const known = t.on + t.off;
  if (!known) return `<b>${label}</b>: нет данных`;
  return `<b>${label}</b>: свет ${pct(t.on, known)} времени · без света ${short(t.off)}` +
    `\nОтключений ${t.count}${t.unplanned ? `, вне графика ${t.unplanned}` : ''}` +
    (t.longest ? ` · самое долгое ${dur(t.longest)}` : '') +
    (tracked > from ? `\n<i>считаю с ${fmtWhen(tracked, tz, now)}</i>` : '') +
    (t.unknown >= HOUR ? `\n<i>без проверок ${hoursShort(t.unknown)}</i>` : '');
}

/** Без датчика: только план из графика на сегодня. */
function planText(state, config, tz, now) {
  const date = dateIn(now, config.homeTz);
  const start = dayStart(date, config.homeTz), end = start + DAY;
  const lines = ['📊 <b>Статистика</b>', '<i>Датчика нет — показываю по графику. Подключи лампочку или розетку Tapo в ⚙️ Настройках, и здесь будет то, что было на самом деле.</i>', '', '<b>Сегодня по графику</b>'];
  if (!validDay(state.sched?.days[date])) return [...lines, 'График на сегодня ещё не опубликован.'].join('\n');
  const offs = intervals(state.sched).filter((i) => i.end > start && i.start < end)
    .map((i) => ({ start: Math.max(i.start, start), end: Math.min(i.end, end) }));
  let t = start, off = 0;
  for (const i of offs) {
    if (i.start > t) lines.push(`💡 ${hm(t, tz)}–${hm(i.start, tz)} · ${dur(i.start - t)}`);
    lines.push(`⚡ ${hm(i.start, tz)}–${hm(i.end, tz)} · ${dur(i.end - i.start)}`);
    off += i.end - i.start;
    t = i.end;
  }
  if (t < end) lines.push(`💡 ${hm(t, tz)}–${hm24(end, tz)} · ${dur(end - t)}`);
  lines.push(`Без света по графику: ${off ? dur(off) : '0 мин'}`);
  return lines.join('\n');
}

export function statsText(state, config, tz, now) {
  if (config.sensorless) return planText(state, config, tz, now);
  const today = dateIn(now, config.homeTz);
  const yesterday = dateIn(now - DAY, config.homeTz);
  const lines = ['📊 <b>Статистика</b>', '', ...dayBlock(state, config, today, 'Сегодня', tz, now), '',
    ...dayBlock(state, config, yesterday, 'Вчера', tz, now), ''];

  // По дням недели: часов без света.
  const days = [];
  for (let k = 6; k >= 0; k--) {
    const date = dateIn(now - k * DAY, config.homeTz);
    const start = dayStart(date, config.homeTz);
    const t = totals(state, start, start + DAY, now);
    const wd = new Date(start + 12 * HOUR).toLocaleDateString('ru-RU', { timeZone: config.homeTz, weekday: 'short' });
    days.push(`${wd[0].toUpperCase()}${wd.slice(1)} ${t.on + t.off ? short(t.off) : '—'}`);
  }
  const weekFrom = dayStart(dateIn(now - 6 * DAY, config.homeTz), config.homeTz);
  const monthFrom = dayStart(dateIn(now - 29 * DAY, config.homeTz), config.homeTz);
  lines.push(periodLine(state, '7 дней', weekFrom, tz, now), `Без света по дням: ${days.join(' · ')}`, '',
    periodLine(state, '30 дней', monthFrom, tz, now));
  return lines.join('\n');
}

