// Разбор сохранённого графика: интервалы отключений, склеенные через полночь.
import { DAY, dateIn } from './time.mjs';

export const validDay = (d) => d && d.status === 'ScheduleApplies';

/** [{ start, end }] по всем дням; соседние и пересекающиеся склеены (22:00–24:00 + 00:00–02:00 — одно отключение). */
export function intervals(sched) {
  if (!sched) return [];
  const all = Object.values(sched.days).filter(validDay)
    .flatMap((d) => d.outages.map(([a, b]) => ({ start: Date.parse(a), end: Date.parse(b) })))
    .sort((x, y) => x.start - y.start);
  const merged = [];
  for (const i of all) {
    const last = merged.at(-1);
    if (last && i.start <= last.end) last.end = Math.max(last.end, i.end);
    else merged.push({ ...i });
  }
  return merged;
}

/** Свежие дни поверх сохранённых; вчерашний остаётся — без него отключение через полночь распалось бы. */
export function mergeDays(old, fresh, now, homeTz) {
  const oldest = dateIn(now - DAY, homeTz);
  return Object.fromEntries(Object.entries({ ...old, ...fresh }).filter(([date]) => date >= oldest));
}
