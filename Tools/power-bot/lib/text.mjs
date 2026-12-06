// Тексты Telegram. Каждая функция получает пояс получателя `tz`.
import { DAY, HOUR, dateIn, dayStart, dur, fmtSpan, fmtWhen, hm, hoursShort, shortDate, times } from './time.mjs';
import { intervals, validDay } from './schedule.mjs';
import { offWithin, unseen, upsFresh, view } from './engine.mjs';

export const durMs = (ms) => dur(ms);
/** «🔋 по ДБЖ ПК · заряд 100 %, хватит на ≈ 25 мин» — для событий по ДБЖ. */
const upsLine = (e, details) => {
  if (e.via !== 'ups') return '';
  const parts = [];
  if (details && e.percent != null) parts.push(`заряд ${e.percent} %`);
  if (details && e.minutesLeft) parts.push(`хватит на ≈ ${dur(e.minutesLeft * 60000)}`);
  return `\n🔋 по ДБЖ ПК${parts.length ? ` · ${parts.join(', ')}` : ''}`;
};

export const listOutages = (day, tz) => day.outages.map(([a, b]) => `${hm(Date.parse(a), tz)}–${hm(Date.parse(b), tz)}`);
export const plannedTotal = (day) => day.outages.reduce((s, [a, b]) => s + Date.parse(b) - Date.parse(a), 0);
const dayLabel = (date, homeTz) => shortDate(dayStart(date, homeTz) + 12 * HOUR, homeTz);

export const offMessage = (e, tz, now) =>
  '⚡ <b>Свет пропал</b>\n' +
  (e.realStart ? `🕐 по графику с ${hm(e.realStart, tz)} · заметил в ${hm(e.at, tz)}`
    : `🕐 ${fmtWhen(e.at, tz, now)}${e.tag ? ` · ${e.tag}` : ''}`) +
  upsLine(e, true) +
  (e.plannedEnd ? `\n🔜 По графику включат в ${hm(e.plannedEnd, tz)}` : '') +
  (e.wasOn ? `\n⏱ Был ${dur(e.wasOn)}` : '');

export function onMessage(e, state, tz, now) {
  const next = intervals(state.sched).find((i) => i.start > e.at);
  return `💡 <b>Свет появился</b>\n🕐 ${fmtWhen(e.at, tz, now)}${e.tag ? ` · ${e.tag}` : ''}` +
    (e.lasted ? `\n⏱ Не было ${dur(e.lasted)}` : '') +
    upsLine(e, false) +
    (next ? `\n🗓 Следующее отключение: ${fmtSpan(next.start, next.end, tz, now)}` : '');
}

/** Дом без датчика: только график. */
function planStatus(state, tz, now) {
  if (!state.sched) return '📍 <b>Адрес ещё не задан</b>\nОткрой ⚙️ Настройки → Адрес, и здесь появится график.';
  const list = intervals(state.sched);
  const cur = list.find((i) => i.start <= now && now < i.end);
  const next = list.find((i) => i.start > now);
  const lines = cur
    ? ['⚡ <b>По графику сейчас света нет</b>', `🕐 ${hm(cur.start, tz)}–${hm(cur.end, tz)}, включат в ${hm(cur.end, tz)}`]
    : ['💡 <b>По графику сейчас свет есть</b>'];
  if (!cur && next) lines.push(`🔜 Отключение по графику: ${fmtSpan(next.start, next.end, tz, now)}`);
  if (!cur && !next) lines.push('✅ Отключений по графику больше нет');
  lines.push('<i>датчика нет — это только график</i>');
  return lines.join('\n');
}

export function statusText(state, config, tz, now) {
  if (config.sensorless) return planStatus(state, tz, now);
  if (state.power === null) return '⏳ Проверяю свет, панель обновится сама.';
  const since = Date.parse(state.since);
  const lines = [state.power ? '💡 <b>Свет есть</b>' : '⚡ <b>Света нет</b>',
    `🕐 с ${fmtWhen(since, tz, now)} (${dur(now - since)})`];
  const list = intervals(state.sched);
  const nowInt = list.find((i) => i.start <= now && now < i.end);
  if (state.power && nowInt) {
    lines.push(`🟠 По графику сейчас отключение (${hm(nowInt.start, tz)}–${hm(nowInt.end, tz)}), но свет есть`);
  } else if (state.power) {
    const next = list.find((i) => i.start > now);
    if (next) lines.push(`🔜 Отключение по графику: ${fmtSpan(next.start, next.end, tz, now)}`);
  } else if (state.outage?.plannedEnd) {
    lines.push(`🔜 По графику включат в ${hm(state.outage.plannedEnd, tz)}`);
  }
  lines.push(upsFresh(state, now) ? '🔋 по ДБЖ ПК · точно и сразу'
    : state.bulbTrusted || !config.routerId ? '🔌 по датчику' : '📡 по роутеру · точность ниже');
  if (view(state, config, now).reason === 'stale') {
    lines.push(`⚠️ Нет свежих данных: последняя проверка ${fmtWhen(Date.parse(state.lastCheckAt), tz, now)}`);
  }
  return lines.join('\n');
}

export function dayText(state, config, date, title, tz, now) {
  const head = `📅 <b>${title}, ${dayLabel(date, config.homeTz)}</b>`;
  const day = state.sched?.days[date];
  if (!state.sched) return `${head}\nГрафик пока недоступен.`;
  if (day?.status === 'EmergencyShutdowns') return `${head}\n🚨 Аварийные отключения, график не действует.`;
  if (!validDay(day)) return `${head}\nГрафик ещё не опубликован.`;
  if (!day.outages.length) return `${head}\n✅ Отключений по графику нет.`;

  const lines = [head];
  const outages = [...state.history, ...(state.outage ? [{ start: state.outage.start, end: null }] : [])];
  for (const [a, b] of day.outages) {
    const s = Date.parse(a), e = Date.parse(b), span = `${hm(s, tz)}–${hm(e, tz)}`;
    if (e <= now) {
      const fact = outages.find((h) => Date.parse(h.start) < e && (h.end === null || Date.parse(h.end) > s));
      if (fact) lines.push(`✅ ${span} · по факту ${hm(Date.parse(fact.start), tz)}–${fact.end ? hm(Date.parse(fact.end), tz) : '…'}`);
      else if (unseen(state, s, e, now)) lines.push(`▫️ ${span} · нет данных`);
      else lines.push(`✅ ${span} · свет был`);
    } else if (s <= now) {
      lines.push(`▶️ ${span} · сейчас${state.power ? ', свет пока есть' : ''}`);
    } else {
      lines.push(`🔴 ${span}`);
    }
  }
  if (date === dateIn(now, config.homeTz)) {
    const start = dayStart(date, config.homeTz);
    const off = offWithin(state, start, start + DAY, now);
    const tracked = Date.parse(state.trackingSince);
    const since = tracked > start ? ` (с ${hm(tracked, tz)})` : '';
    lines.push(unseen(state, start, start + DAY, now)
      ? 'Без света сегодня: нет данных'
      : `Без света сегодня${since}: ${off ? dur(off) : '0 мин'}`);
  } else {
    lines.push(`Без света по графику: ${dur(plannedTotal(day))}`);
  }
  return lines.join('\n');
}

export function historyText(state, config, now) {
  const parts = [];
  let total = 0, unseenDays = 0;
  for (let k = 6; k >= 0; k--) {
    const date = dateIn(now - k * DAY, config.homeTz);
    const start = dayStart(date, config.homeTz);
    const off = offWithin(state, start, start + DAY, now);
    const noData = unseen(state, start, start + DAY, now);
    total += off;
    if (noData) unseenDays++;
    const wd = new Date(start + 12 * HOUR).toLocaleDateString('ru-RU', { timeZone: config.homeTz, weekday: 'short' });
    parts.push(`${wd[0].toUpperCase()}${wd.slice(1)} ${noData ? '—' : hoursShort(off)}`);
  }
  const since = now - 7 * DAY;
  const unplanned = state.history.filter((h) => Date.parse(h.start) > since && h.scheduled === false).length;
  return `📊 <b>За неделю без света: ${hoursShort(total)}</b>\n${parts.join(' · ')}\nВне графика: ${times(unplanned)}` +
    (unseenDays ? `\nНет данных: ${unseenDays} дн.` : '');
}
