import test from 'node:test';
import assert from 'node:assert/strict';
import { createApp } from '../lib/app.mjs';
import { announceSchedule, scheduleWarnings } from '../lib/notify.mjs';
import { dayText, historyText, statusText } from '../lib/text.mjs';
import { startLoop } from '../lib/loop.mjs';
import { HOME, HOUR, MIN, at, config, day, fresh, recorder, sched } from './helpers.mjs';

const cfg = config();
const outage = (a, b) => [new Date(at(a)).toISOString(), new Date(at(b)).toISOString()];
function context(now, schedule) {
  const state = { ...fresh(now), power: true, since: new Date(now - HOUR).toISOString(), lastCheckAt: new Date(now).toISOString(), sched: schedule };
  const clock = { t: now };
  const out = recorder(cfg.users);
  return { state, clock, sent: out.sent, ctx: { state, config: cfg, send: out.send, now: () => clock.t, users: () => cfg.users } };
}
const to = (sent, id) => sent.filter((m) => m.to === id).map((m) => m.text);

test('каждому — время в его поясе, в том числе заранее посчитанное', async () => {
  const now = at('2026-11-10T09:40:00Z');
  const { sent, ctx } = context(now, sched({ '2026-11-10': day([outage('2026-11-10T10:00Z', '2026-11-10T12:00Z')]) }));
  await scheduleWarnings(ctx);
  assert.match(to(sent, '1')[0], /12:00–14:00/);
  assert.match(to(sent, '2')[0], /05:00–07:00/);

  sent.length = 0;
  await announceSchedule(
    { '2026-11-10': day([outage('2026-11-10T10:00Z', '2026-11-10T12:00Z')]) },
    { '2026-11-10': day([outage('2026-11-10T11:00Z', '2026-11-10T12:00Z')]) }, ctx);
  assert.match(to(sent, '1')[0], /Было: 12:00–14:00\nСтало: 13:00–14:00/);
  assert.match(to(sent, '2')[0], /Было: 05:00–07:00\nСтало: 06:00–07:00/);
});

test('предупреждение не теряется, если условие выполнилось позже', async () => {
  const start = at('2026-11-10T10:00:00Z');
  const { state, clock, sent, ctx } = context(start - 25 * MIN, sched({ '2026-11-10': day([outage('2026-11-10T10:00Z', '2026-11-10T12:00Z')]) }));
  state.power = false;
  await scheduleWarnings(ctx);
  assert.equal(sent.filter((m) => /Через .* отключение/.test(m.text)).length, 0);
  state.power = true;
  clock.t = start - 10 * MIN;
  await scheduleWarnings(ctx);
  await scheduleWarnings(ctx);
  assert.equal(to(sent, '1').filter((m) => /Через 10 мин отключение/.test(m)).length, 1);
});

test('в полночь нет ложного «должны были дать»', async () => {
  const schedule = sched({
    '2026-11-10': day([outage('2026-11-10T20:00Z', '2026-11-10T22:00Z')]),
    '2026-11-11': day([outage('2026-11-10T22:00Z', '2026-11-11T00:00Z')]),
  });
  const { state, sent, ctx } = context(at('2026-11-10T22:20:00Z'), schedule);
  state.power = false;
  state.morning = { 1: '2026-11-11', 2: '2026-11-10' }; // каждому — по его дате
  await scheduleWarnings(ctx);
  assert.deepEqual(sent, []);
});

test('утренняя сводка приходит каждому в его 7 утра и один раз', async () => {
  const schedule = sched({ '2026-11-10': day([]) });
  const { state, clock, sent, ctx } = context(at('2026-11-10T05:30:00Z'), schedule); // дома 07:30, у второго 00:30
  state.morning = { 1: '2026-11-09', 2: '2026-11-09' };
  await scheduleWarnings(ctx);
  assert.deepEqual(sent.map((m) => m.to), ['1']);
  clock.t = at('2026-11-10T12:30:00Z');
  await scheduleWarnings(ctx);
  assert.deepEqual(sent.map((m) => m.to), ['1', '2']);
});

test('панель: пояс получателя, «нет данных» и устаревшие проверки', () => {
  const now = at('2026-11-10T12:00:00Z');
  const state = {
    ...fresh(now), power: true, bulbTrusted: true, since: '2026-11-10T08:00:00.000Z', lastCheckAt: new Date(now).toISOString(),
    trackingSince: '2026-11-08T00:00:00.000Z',
    gaps: [{ start: '2026-11-10T05:00:00.000Z', end: '2026-11-10T07:00:00.000Z' }],
    sched: sched({ '2026-11-10': day([outage('2026-11-10T05:00Z', '2026-11-10T07:00Z')]) }),
  };
  assert.match(statusText(state, cfg, HOME, now), /с сегодня в 10:00/);
  assert.match(statusText(state, cfg, 'America/New_York', now), /с сегодня в 03:00/);
  assert.match(dayText(state, cfg, '2026-11-10', 'Сегодня', HOME, now), /07:00–09:00 · нет данных/);
  assert.match(historyText(state, cfg, now), /Нет данных/);
  assert.match(statusText(state, cfg, HOME, now + HOUR), /Нет свежих данных/);
});

/** Бот запущен в 13:32 по времени дома (UTC+2), график: 05:00–08:30 и 13:30–18:30; смотрим в 19:00. */
function startedMidOutage(extra = {}) {
  const now = at('2026-11-10T17:00:00Z');
  return {
    now,
    state: {
      ...fresh(at('2026-11-10T11:32:00Z')), power: true, bulbTrusted: true, since: '2026-11-10T11:32:00.000Z', lastCheckAt: new Date(now).toISOString(),
      sched: sched({ '2026-11-10': day([outage('2026-11-10T03:00Z', '2026-11-10T06:30Z'), outage('2026-11-10T11:30Z', '2026-11-10T16:30Z')]) }),
      ...extra,
    },
  };
}

test('«нет данных» — только про отключение, закончившееся до запуска бота', () => {
  const { state, now } = startedMidOutage();
  const text = dayText(state, cfg, '2026-11-10', 'Сегодня', HOME, now);
  assert.match(text, /▫️ 05:00–08:30 · нет данных/);
  assert.match(text, /✅ 13:30–18:30 · свет был/);
  assert.match(text, /Без света сегодня \(с 13:32\): 0 мин$/);
});

test('бот запустился во время отключения — показывает по факту; короткий перерыв не прячет отключение', () => {
  const { state, now } = startedMidOutage({
    history: [{ start: '2026-11-10T11:32:00.000Z', end: '2026-11-10T16:30:00.000Z', scheduled: true }],
    gaps: [{ start: '2026-11-10T13:00:00.000Z', end: '2026-11-10T13:10:00.000Z' }],
  });
  const text = dayText(state, cfg, '2026-11-10', 'Сегодня', HOME, now);
  assert.match(text, /13:30–18:30 · по факту 13:32–18:30/);
  assert.match(text, /Без света сегодня \(с 13:32\): 4 ч 58 мин$/);
});

test('перерыв в начале отключения — «свет был», на всё отключение — «нет данных»', () => {
  const gap = (a, b) => ({ trackingSince: '2026-11-01T00:00:00.000Z', gaps: [{ start: a, end: b }] });
  const part = startedMidOutage(gap('2026-11-10T11:30:00.000Z', '2026-11-10T11:32:00.000Z'));
  assert.match(dayText(part.state, cfg, '2026-11-10', 'Сегодня', HOME, part.now), /13:30–18:30 · свет был/);
  const whole = startedMidOutage(gap('2026-11-10T11:00:00.000Z', '2026-11-10T16:45:00.000Z'));
  assert.match(dayText(whole.state, cfg, '2026-11-10', 'Сегодня', HOME, whole.now), /13:30–18:30 · нет данных/);
});

test('в истории «—» и «нет данных» — только за дни, о которых не известно ничего', () => {
  const { state, now } = startedMidOutage();
  const text = historyText(state, cfg, now);
  assert.match(text, /Вт 0 ч/); // сегодня следили с 13:32
  assert.match(text, /Нет данных: 6 дн\.$/);
});

test('ошибка облака не меняет состояние и пишет только админу после 10 минут', async () => {
  const clock = { t: at('2026-11-10T10:00:00Z') };
  const state = fresh(clock.t);
  const out = recorder(cfg.users);
  let broken = false;
  const app = createApp({
    state, config: cfg, send: out.send, save: () => {}, now: () => clock.t, users: () => cfg.users,
    readSensors: async () => { if (broken) throw new Error('облако'); return { bulbOnline: true, routerOnline: true }; },
  });
  await app.checkPower(); clock.t += MIN; await app.checkPower();
  broken = true;
  for (let i = 0; i < 20; i++) { clock.t += MIN; await app.checkPower(); }
  assert.equal(state.power, true);
  assert.deepEqual(out.sent.map((m) => m.to), ['1']);
  broken = false; clock.t += MIN; await app.checkPower();
  assert.equal(state.gaps.length, 1);
});

test('как в прежнем боте: ошибки облака не сбрасывают кандидата', async () => {
  // Лампа пропала в 10:00, облако не отвечает 10:01–10:04, в 10:05 лампы всё ещё нет.
  const T = at('2026-11-10T10:00:00Z');
  const clock = { t: T - 2 * MIN };
  const state = fresh(clock.t);
  const out = recorder(cfg.users);
  let bulbOnline = true, broken = false;
  const app = createApp({
    state, config: cfg, send: out.send, save: () => {}, now: () => clock.t, users: () => cfg.users,
    readSensors: async () => { if (broken) throw new Error('облако'); return { bulbOnline, routerOnline: true }; },
  });
  const check = async (minute) => { clock.t = T + minute * MIN; await app.checkPower(); };
  await check(-2); await check(-1);
  bulbOnline = false; await check(0);
  broken = true; for (let m = 1; m <= 4; m++) await check(m);
  assert.equal(state.power, true);
  broken = false; await check(5);
  assert.equal(state.power, false);
  assert.equal(state.since, new Date(T).toISOString());
  assert.equal(out.sent.filter((m) => m.to === '1' && /Свет пропал/.test(m.text)).length, 1);
});

test('получателю западнее дома сводка приходит в 07:00, а не в 23:00', async () => {
  // Дом UTC+2, получатель UTC+1.
  const west = config({ CHAT_IDS: '1,3:Europe/Madrid' });
  const state = { ...fresh(0), power: true, sched: sched({ '2026-11-10': day([]), '2026-11-11': day([]) }), morning: { 1: '2026-11-10', 3: '2026-11-10' } };
  const clock = { t: 0 };
  const out = recorder(west.users);
  const run = async (time) => {
    clock.t = at(time);
    await scheduleWarnings({ state, config: west, send: out.send, now: () => clock.t, users: () => west.users });
    return out.sent.splice(0).map((m) => m.to);
  };
  assert.deepEqual(await run('2026-11-10T22:05:00Z'), []);    // дома 00:05, у получателя 23:05
  assert.deepEqual(await run('2026-11-11T05:00:00Z'), ['1']); // дома 07:00
  assert.deepEqual(await run('2026-11-11T05:59:00Z'), []);    // у получателя 06:59
  assert.deepEqual(await run('2026-11-11T06:00:00Z'), ['3']); // у получателя 07:00
  assert.deepEqual(await run('2026-11-11T22:30:00Z'), []);
});

test('состояние записано до отправки сообщения', async () => {
  const clock = { t: at('2026-11-10T10:00:00Z') };
  const state = fresh(clock.t);
  const log = [];
  let bulbOnline = true;
  const app = createApp({
    state, config: cfg, now: () => clock.t, users: () => cfg.users,
    save: () => log.push('save'), send: async () => log.push('send'),
    readSensors: async () => ({ bulbOnline, routerOnline: true }),
  });
  for (let i = 0; i < 2; i++) { await app.checkPower(); clock.t += MIN; }
  bulbOnline = false; log.length = 0;
  for (let i = 0; i < 2; i++) { await app.checkPower(); clock.t += MIN; }
  assert.deepEqual(log, ['save', 'send']);
});

test('проходы цикла не накладываются', async () => {
  let running = 0, most = 0, runs = 0;
  const queue = [];
  const loop = startLoop(async () => {
    most = Math.max(most, ++running);
    await new Promise((r) => setImmediate(r));
    running--; runs++;
  }, 5000, { timer: (fn) => { queue.push(fn); return 0; } });
  await loop.first;
  assert.equal(queue.length, 1); // следующий назначен только после конца первого
  await queue.shift()();
  loop.stop();
  assert.equal(runs, 2);
  assert.equal(most, 1);
});
