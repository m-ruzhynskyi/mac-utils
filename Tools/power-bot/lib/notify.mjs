// Кому и что писать: события движка, изменения графика, предупреждения. Отправка — функцией `send`
// (text(tz) → строка), поэтому время всегда в поясе получателя и всё проверяется без Telegram.
import { DAY, HOUR, MIN, dateIn, dur, hm, hourIn, shortDate, dayStart } from './time.mjs';
import { intervals, validDay } from './schedule.mjs';
import * as text from './text.mjs';

export async function announceEvents(events, { state, config, send, now }) {
  for (const e of events) {
    if (e.type === 'bulb_back') {
      await send(() => '🔌 <b>Лампочка снова в сети</b>\nПроверяю свет по ней, точно и сразу.', { adminOnly: true });
    }
    if (e.type === 'bulb_stale') {
      await send(() => `ℹ️ <b>Лампочка не в сети ${config.bulbStaleHours} ч</b>, а роутер работает.\nПохоже, выключили выключатель. Пока проверяю по роутеру, точность ниже.`, { adminOnly: true });
    }
    if (e.type === 'ups_disagree') {
      const say = (on) => (on ? 'свет есть' : 'света нет');
      await send(() => `ℹ️ <b>ДБЖ ПК и лампочка не согласны</b>\nДБЖ: ${say(e.ups)}, лампочка: ${say(e.lamp)} — уже ${text.durMs(now() - e.since)}.\nВерю ДБЖ: он на той же линии и отвечает сразу.`, { adminOnly: true });
    }
    if (e.type === 'ups_nodata') {
      const why = { login: 'ViewPower просит вход', mode: 'ДБЖ не в рабочем режиме (тест батареи, ожидание или нет связи с ДБЖ)', stale: 'данные ViewPower устарели', http: 'ViewPower отвечает ошибкой', format: 'ответ ViewPower не разобрать' }[e.reason] ?? 'нет состояния ДБЖ';
      await send(() => `ℹ️ <b>ДБЖ ПК не даёт данных</b>\n${why} — 10 мин. Проверяю свет по лампочке.`, { adminOnly: true });
    }
    if (e.type === 'ups_router_only') {
      await send(() => `ℹ️ <b>Свет, похоже, есть, но проверить нечем</b>\nСвет пропал по ДБЖ ПК, ПК с тех пор не включался, лампочка не в сети, а роутер работает уже ${text.durMs(now() - e.since)}.\nВключите лампочку или ПК — тогда «свет появился» придёт сам.`, { adminOnly: true });
    }
    if (e.type === 'ups_back') await send(() => '✅ <b>ДБЖ ПК снова даёт данные</b>', { adminOnly: true });
    if (e.type === 'off' && !e.first) await send((tz) => text.offMessage(e, tz, now()));
    if (e.type === 'on' && !e.first) await send((tz) => text.onMessage(e, state, tz, now()));
  }
}

export async function announceSchedule(oldDays, newDays, { state, config, send, now }) {
  const today = dateIn(now(), config.homeTz);
  const tomorrow = dateIn(now() + DAY, config.homeTz);
  for (const [date, day] of Object.entries(newDays)) {
    if (date < today) continue;
    const old = oldDays?.[date];
    const label = date === today ? 'сегодня' : date === tomorrow ? 'завтра'
      : shortDate(dayStart(date, config.homeTz) + 12 * HOUR, config.homeTz);

    if (day.status === 'EmergencyShutdowns' && date === today && state.emergencyNotified !== date) {
      state.emergencyNotified = date;
      await send(() => '🚨 <b>ДТЕК: аварийные отключения, график не действует</b>');
      continue;
    }
    if (!validDay(day)) continue;
    if (!validDay(old)) {
      if (date === tomorrow) {
        await send((tz) => day.outages.length
          ? `📅 <b>Появился график на завтра</b>\n${text.listOutages(day, tz).map((x) => `🔴 ${x}`).join('\n')}\nБез света по графику: ${dur(text.plannedTotal(day))}`
          : '📅 <b>Появился график на завтра</b>\n✅ Отключений нет');
      }
      continue;
    }
    if (JSON.stringify(old.outages) !== JSON.stringify(day.outages)) {
      await send((tz) => {
        const was = text.listOutages(old, tz).join(', ') || 'нет отключений';
        const is = text.listOutages(day, tz).join(', ') || 'нет отключений';
        return `🔄 <b>График на ${label} изменился</b>\nБыло: ${was}\nСтало: ${is}`;
      });
    }
  }
}

export async function scheduleWarnings({ state, config, users, send, now }) {
  const t = now();
  // Ключ отмечается только когда сообщение действительно пора слать: иначе предупреждение терялось бы.
  const once = async (key, condition, message) => {
    if (!condition || state.notified[key]) return;
    state.notified[key] = new Date(t).toISOString();
    await send(message);
  };
  for (const i of intervals(state.sched)) {
    const k = new Date(i.start).toISOString();
    if (t >= i.start - 30 * MIN && t < i.start) {
      await once(`pre:${k}`, state.power === true || (config.sensorless && t >= i.start - 15 * MIN),
        (tz) => `🗓 <b>Через ${dur(i.start - t)} отключение по графику</b>\n🕐 ${hm(i.start, tz)}–${hm(i.end, tz)}`);
    }
    if (t >= i.start + 2 * MIN && t < i.end) {
      await once(`start:${k}`, state.power === true, (tz) => `🟢 <b>По графику отключение с ${hm(i.start, tz)}, но свет пока есть</b>`);
    }
    if (config.sensorless && t >= i.start && t < i.start + 15 * MIN) {
      await once(`start:${k}`, true, (tz) => `⚡ <b>По графику отключение до ${hm(i.end, tz)}</b>`);
    }
    if (config.sensorless && t >= i.end && t < i.end + 15 * MIN) {
      await once(`end:${k}`, true, () => '💡 <b>По графику свет должны были дать</b>');
    }
    if (t >= i.end - 15 * MIN && t < i.end) {
      await once(`soon:${k}`, state.power === false, () => `🔜 <b>Через ${dur(i.end - t)} по графику должны дать свет</b>`);
    }
    if (t >= i.end + 15 * MIN && t < i.end + HOUR) {
      await once(`late:${k}`, state.power === false, (tz) => `⏰ <b>По графику свет должны были дать в ${hm(i.end, tz)}, но его пока нет</b>`);
    }
  }
  for (const [k, at] of Object.entries(state.notified)) if (Date.parse(at) < t - 3 * DAY) delete state.notified[k];

  // Утренний график — каждому в его MORNING_HOUR.
  const today = dateIn(t, config.homeTz);
  const day = state.sched?.days[today];
  for (const u of users()) {
    const theirs = dateIn(t, u.tz); // «уже отправлено» — по дате получателя, график — по дате дома
    state.morning[u.id] ??= state.morning['*'] ?? theirs; // новому получателю и после первого запуска — не сразу
    // Дома уже завтра, а у получателя ещё вечер: «график на сегодня» подождёт его утра.
    if (hourIn(t, u.tz) < config.morningHour || state.morning[u.id] === theirs || today > theirs || !validDay(day)) continue;
    state.morning[u.id] = theirs;
    await send((tz) => day.outages.length
      ? `📅 <b>График на сегодня</b>\n${text.listOutages(day, tz).map((x) => `🔴 ${x}`).join('\n')}\nБез света по графику: ${dur(text.plannedTotal(day))}`
      : '✅ <b>На сегодня отключений нет</b>', { only: u.id });
  }
  delete state.morning['*'];
}
