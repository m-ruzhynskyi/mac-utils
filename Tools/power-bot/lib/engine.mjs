// Определение света и переходы. Без сети и Telegram: на входе показания, на выходе события.
// Главный датчик, пока ПК включён, — ДБЖ рабочего ПК (ViewPower, lib/ups.mjs): та же линия, ответ за секунды.
// ПК выключен или ДБЖ молчит — лампочка (прямое питание), резервный — роутер (Wi-Fi).
import { DAY, HOUR, MIN, dateIn, dur } from './time.mjs';
import { intervals } from './schedule.mjs';

export const HISTORY_DAYS = 31; // месяц — для статистики за 30 дней
const iso = (t) => new Date(t).toISOString();
export const staleAfter = (config) => Math.max(3 * MIN, 3 * config.pollSec * 1000);

/** ДБЖ — главный датчик, пока последнее известное показание не старше этого. */
export const UPS_FRESH_MS = 30_000;
/** Столько показаний ДБЖ подряд — смена (опрос раз в 10 с: ≈ 20 с; короткие провалы напряжения не считаются). */
export const UPS_CONFIRM = 2;
/** Лампа и ДБЖ не согласны дольше — одно сообщение админу. */
export const UPS_DISAGREE_MS = 5 * MIN;
/** Свет пропал по ДБЖ, ПК не включался, лампы нет, а роутер в сети дольше — одно сообщение админу: свет, похоже, есть. */
export const UPS_ROUTER_ONLY_MS = 2 * HOUR;
/** ViewPower отвечает, но без состояния ДБЖ дольше — одно сообщение админу. ПК не отвечает вовсе — норма (выключен). */
export const UPS_NODATA_MS = 10 * MIN;

/** ДБЖ сейчас главный датчик: свежее известное показание, и ДБЖ уже подтверждён (UPS_CONFIRM подряд без перерыва). */
export const upsFresh = (state, now) =>
  !!state.ups?.trusted && !!state.ups.lastAt && state.ups.mode !== 'unknown' && now - Date.parse(state.ups.lastAt) <= UPS_FRESH_MS;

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

/** Подтверждённая смена в момент `t`. precise — время точное (ДБЖ): не подгонять начало под график. */
export function powerChange(state, config, power, t, now, { precise = false } = {}) {
  const prevSince = state.since ? Date.parse(state.since) : null;
  const first = state.power === null;
  state.power = power;
  state.since = iso(t);

  if (!power) {
    // По роутеру отключение видно с задержкой (он работает от ИБП).
    // Если сейчас отключение по графику, считаем, что свет пропал по графику.
    // «Света нет» по ДБЖ: если ПК потом выключится, роутер на ИБП «в сети» — не довод, что свет появился.
    state.offByUps = precise;
    const cur = !precise && !state.bulbTrusted && intervals(state.sched).find((i) => i.start <= t && t < i.end);
    const realStart = cur && prevSince && cur.start > prevSince ? cur.start : null;
    if (realStart) state.since = iso(realStart);
    const c = classifyOff(state, config, realStart ?? t, now);
    state.outage = { start: state.since, plannedEnd: c.plannedEnd, scheduled: c.scheduled };
    return {
      type: 'off', first, at: t, realStart, tag: c.tag, plannedEnd: c.plannedEnd,
      wasOn: prevSince ? (realStart ?? t) - prevSince : null,
    };
  }
  state.offByUps = false;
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
  // ДБЖ свежий — свет решает он; лампа и роутер — подтверждение.
  if (upsFresh(state, now)) {
    state.pending = null;
    return [...events, ...disagreement(state, power, now)];
  }
  const routerOnly = power && state.offByUps && !bulbOnline;
  if (!routerOnly) { state.routerOnlySince = null; state.routerOnlyNoted = false; }
  if (power === state.power) { state.pending = null; return events; }
  // Свет пропал по ДБЖ, ПК выключился: «свет есть» только по лампе (или снова по ДБЖ), один роутер на ИБП — нет.
  // Держится долго (лампа выключена выключателем, ПК не включили) — один раз сказать админу.
  if (routerOnly) {
    state.pending = null;
    state.routerOnlySince ??= iso(now);
    if (!state.routerOnlyNoted && now - Date.parse(state.routerOnlySince) >= UPS_ROUTER_ONLY_MS) {
      state.routerOnlyNoted = true;
      events.push({ type: 'ups_router_only', since: Date.parse(state.routerOnlySince) });
    }
    return events;
  }
  if (state.pending?.value === power) state.pending.count++;
  else state.pending = { value: power, count: 1, firstAt: iso(now) };
  if (state.pending.count < config.confirmChecks) return events;
  const t = Date.parse(state.pending.firstAt);
  state.pending = null;
  events.push(powerChange(state, config, power, t, now));
  return events;
}

/** Лампа (с роутером) и ДБЖ расходятся дольше UPS_DISAGREE_MS — одно событие на расхождение; решение остаётся за ДБЖ. */
function disagreement(state, lampPower, now) {
  const u = state.ups;
  if (lampPower === state.power) { u.disagreeSince = null; u.disagreeNoted = false; return []; }
  u.disagreeSince ??= iso(now);
  if (u.disagreeNoted || now - Date.parse(u.disagreeSince) < UPS_DISAGREE_MS) return [];
  u.disagreeNoted = true;
  return [{ type: 'ups_disagree', ups: state.power, lamp: lampPower, since: Date.parse(u.disagreeSince) }];
}

/**
 * Один опрос ДБЖ → события. reading — `parseUps` или null (ПК не ответил: выключен, нет связи — норма, показание стареет само).
 * UPS_CONFIRM известных показаний подряд меняют свет; время смены — первое из них.
 */
export function upsStep(state, config, reading, now) {
  if (!reading) return []; // ПК не ответил: показание стареет само, состояние не трогаем
  const u = (state.ups ??= {});
  if (reading.mode === 'unknown') {
    // Отвечает, но без состояния (пароль, тест батареи, ДБЖ отключён от USB): главным датчиком снова становится лампа.
    Object.assign(u, { mode: 'unknown', count: 0, trusted: false, reason: reading.reason });
    u.nodataSince ??= iso(now);
    if (u.nodataNoted || now - Date.parse(u.nodataSince) < UPS_NODATA_MS) return [];
    u.nodataNoted = true;
    return [{ type: 'ups_nodata', reason: reading.reason }];
  }
  const back = u.nodataNoted;
  u.nodataSince = null; u.nodataNoted = false; u.reason = null;
  const continues = u.mode === reading.mode && u.lastAt && now - Date.parse(u.lastAt) <= UPS_FRESH_MS;
  // Без перерыва в ответах ДБЖ остаётся подтверждённым и при смене режима; после перерыва — снова UPS_CONFIRM показаний.
  const gap = !u.lastAt || now - Date.parse(u.lastAt) > UPS_FRESH_MS;
  if (gap) u.trusted = false;
  if (continues) u.count++;
  else Object.assign(u, { mode: reading.mode, count: 1, firstAt: iso(now) });
  if (u.count >= UPS_CONFIRM) u.trusted = true;
  Object.assign(u, { lastAt: iso(now), percent: reading.percent, minutesLeft: reading.minutesLeft, low: reading.low });
  heartbeat(state, config, now);
  const events = back ? [{ type: 'ups_back' }] : [];
  const power = reading.mode === 'ac';
  if (power === state.power) { state.pending = null; return events; }
  if (u.count < UPS_CONFIRM) return events;
  state.pending = null;
  u.disagreeSince = null; u.disagreeNoted = false;
  const e = powerChange(state, config, power, Date.parse(u.firstAt), now, { precise: true });
  return [...events, { ...e, via: 'ups', percent: reading.percent, minutesLeft: reading.minutesLeft }];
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
