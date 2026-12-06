// Определение света и переходы. Без сети и Telegram: на входе показания, на выходе события.
// Основной датчик — лампочка (прямое питание), резервный — роутер (Wi-Fi).
import { DAY, HOUR, MIN, dateIn, dur } from './time.mjs';
import { intervals } from './schedule.mjs';

export const HISTORY_DAYS = 31; // месяц — для статистики за 30 дней
const iso = (t) => new Date(t).toISOString();
export const staleAfter = (config) => Math.max(3 * MIN, 3 * config.pollSec * 1000);

/** → { power, note }: note — 'bulb_back' | 'bulb_stale' для админа. */
export function decide(state, config, bulbOnline, routerOnline, now) {
  if (bulbOnline) {
    const note = !state.bulbTrusted && state.power !== null ? 'bulb_back' : null;
    state.bulbTrusted = true;
    state.bulbOfflineSince = null;
    return { power: true, note };
  }
  state.bulbOfflineSince ??= iso(now);
  if (routerOnline === null) return { power: false, note: null };
  if (!routerOnline) return { power: false, note: null };
  let note = null;
  if (state.bulbTrusted) {
    if (now - Date.parse(state.bulbOfflineSince) < config.bulbStaleHours * HOUR) return { power: false, note: null };
    state.bulbTrusted = false;
    note = 'bulb_stale';
  }
  return { power: true, note };
}

/**
 * Пульс: проверок не было дольше трёх интервалов (бот стоял, облако не отвечало) — «нет данных».
 * Кандидата на подтверждение это не сбрасывает: ошибка облака проверки не отменяет.
 */
export function heartbeat(state, config, now) {
  const last = state.lastCheckAt ? Date.parse(state.lastCheckAt) : null;
  if (last !== null && now - last > staleAfter(config)) {
    state.gaps.push({ start: state.lastCheckAt, end: iso(now) });
  }
  state.lastCheckAt = iso(now);
}

export const emergencyToday = (state, config, now) =>
  state.sched?.days[dateIn(now, config.homeTz)]?.status === 'EmergencyShutdowns';

export function classifyOff(state, config, t, now) {
  if (!state.sched) return { tag: '', plannedEnd: null, scheduled: null };
  if (emergencyToday(state, config, now)) return { tag: '🚨 аварийные отключения', plannedEnd: null, scheduled: false };
  const list = intervals(state.sched);
  const cur = list.find((i) => i.start <= t && t < i.end);
  if (cur) {
    const late = t - cur.start;
    return { tag: late <= 15 * MIN ? 'по графику ✅' : `по графику, с опозданием на ${dur(late)}`, plannedEnd: cur.end, scheduled: true };
  }
  const next = list.find((i) => i.start > t && i.start - t <= 90 * MIN);
  if (next) return { tag: `на ${dur(next.start - t)} раньше графика`, plannedEnd: next.end, scheduled: true };
  return { tag: '⚠️ вне графика, похоже на аварийное', plannedEnd: null, scheduled: false };
}

export function classifyOn(t, outage) {
  if (!outage?.plannedEnd) return '';
  const diff = t - outage.plannedEnd;
  if (Math.abs(diff) <= 15 * MIN) return 'по графику ✅';
  return diff < 0 ? `на ${dur(-diff)} раньше графика 🎉` : `на ${dur(diff)} позже графика`;
}

/** Подтверждённая смена в момент `t`. */
export function powerChange(state, config, power, t, now) {
  const prevSince = state.since ? Date.parse(state.since) : null;
  const first = state.power === null;
  state.power = power;
  state.since = iso(t);

  if (!power) {
    // По роутеру отключение видно с задержкой (он работает от ИБП).
    // Если сейчас отключение по графику, считаем, что свет пропал по графику.
    const cur = !state.bulbTrusted && intervals(state.sched).find((i) => i.start <= t && t < i.end);
    const realStart = cur && prevSince && cur.start > prevSince ? cur.start : null;
    if (realStart) state.since = iso(realStart);
    const c = classifyOff(state, config, realStart ?? t, now);
    state.outage = { start: state.since, plannedEnd: c.plannedEnd, scheduled: c.scheduled };
    return {
      type: 'off', first, at: t, realStart, tag: c.tag, plannedEnd: c.plannedEnd,
      wasOn: prevSince ? (realStart ?? t) - prevSince : null,
    };
  }
  const outage = state.outage;
  state.outage = null;
  if (outage) {
    state.history.push({ start: outage.start, end: state.since, scheduled: outage.scheduled });
    state.history = state.history.filter((h) => Date.parse(h.end) > now - HISTORY_DAYS * DAY);
  }
  return { type: 'on', first, at: t, tag: classifyOn(t, outage), lasted: prevSince ? t - prevSince : null };
}

/** Одна удавшаяся проверка → события: { type: 'on' | 'off' | 'bulb_back' | 'bulb_stale' }. */
export function step(state, config, { bulbOnline, routerOnline }, now) {
  heartbeat(state, config, now);
  state.gaps = state.gaps.filter((g) => Date.parse(g.end) > now - HISTORY_DAYS * DAY);
  state.sensors = { lamp: bulbOnline, router: routerOnline };
  const { power, note } = decide(state, config, bulbOnline, routerOnline, now);
  const events = note ? [{ type: note }] : [];
  if (power === state.power) { state.pending = null; return events; }
  if (state.pending?.value === power) state.pending.count++;
  else state.pending = { value: power, count: 1, firstAt: iso(now) };
  if (state.pending.count < config.confirmChecks) return events;
  const t = Date.parse(state.pending.firstAt);
  state.pending = null;
  events.push(powerChange(state, config, power, t, now));
  return events;
}

/** Что показывать: 'on' | 'off' | 'unknown'. Давно не проверяли — это уже не факт. */
export function view(state, config, now) {
  if (state.power === null || !state.lastCheckAt) return { power: 'unknown', reason: 'starting' };
  if (now - Date.parse(state.lastCheckAt) > staleAfter(config)) return { power: 'unknown', reason: 'stale' };
  return { power: state.power ? 'on' : 'off', reason: null };
}

const overlap = (a1, b1, a2, b2) => Math.max(0, Math.min(b1, b2) - Math.max(a1, a2));
const spans = (list) => list.map((x) => [Date.parse(x.start), Date.parse(x.end)]);

const outageSpans = (state, now) =>
  spans(state.outage ? [...state.history, { start: state.outage.start, end: iso(now) }] : state.history);

/** Сколько без света в промежутке. Увиденное отключение считается целиком, даже если внутри были перерывы. */
export function offWithin(state, from, to, now) {
  return outageSpans(state, now).reduce((total, [a, b]) => total + overlap(from, to, a, b), 0);
}

/** Перерывы в проверках вне увиденных отключений: только о них мы ничего не знаем. */
export function unseenGaps(state, now) {
  const outages = outageSpans(state, now).sort((x, y) => x[0] - y[0]);
  return spans(state.gaps).flatMap(([start, end]) => {
    const parts = [];
    let from = start;
    for (const [a, b] of outages) {
      if (b <= from || a >= end) continue;
      if (a > from) parts.push([from, a]);
      from = Math.max(from, b);
    }
    if (from < end) parts.push([from, end]);
    return parts;
  });
}

/** Сколько в промежутке (до `now`) нет данных: ещё не наблюдали или не было проверок. */
export function unknownWithin(state, from, to, now) {
  const end = Math.min(to, now);
  const tracked = Date.parse(state.trackingSince);
  let total = overlap(from, end, 0, tracked);
  for (const [a, b] of unseenGaps(state, now)) total += overlap(from, end, Math.max(a, tracked), b);
  return total;
}

/** «Нет данных» говорится, только если неизвестен весь прошедший промежуток, а не его часть. */
export const unseen = (state, from, to, now) => unknownWithin(state, from, to, now) >= Math.min(to, now) - from;
