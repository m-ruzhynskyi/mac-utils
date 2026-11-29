import test from 'node:test';
import assert from 'node:assert/strict';
import { classifyOff, decide, offWithin, step, unknownWithin, view } from '../lib/engine.mjs';
import { HOUR, MIN, at, config, day, fresh, sched } from './helpers.mjs';

const T = at('2026-11-10T10:00:00Z');
const ON = { bulbOnline: true, routerOnline: true };
const LAMP_OFF = { bulbOnline: false, routerOnline: true };
const ALL_OFF = { bulbOnline: false, routerOnline: false };

/** Проверки раз в минуту с `from` по `to`; → события со временем. */
function drive(state, cfg, reading, from, to) {
  const out = [];
  for (let t = from; t <= to; t += MIN) out.push(...step(state, cfg, reading, t));
  return out;
}
function started() {
  const cfg = config(), state = fresh(T);
  drive(state, cfg, ON, T, T + 2 * MIN);
  return { cfg, state };
}

test('смена подтверждается двумя проверками, время — первая из них', () => {
  const { cfg, state } = started();
  assert.deepEqual(step(state, cfg, LAMP_OFF, T + 3 * MIN), []);
  assert.equal(state.power, true);
  const [e] = step(state, cfg, LAMP_OFF, T + 4 * MIN);
  assert.equal(e.type, 'off');
  assert.equal(state.since, new Date(T + 3 * MIN).toISOString());
});

test('одна пропавшая проверка — не отключение', () => {
  const { cfg, state } = started();
  step(state, cfg, LAMP_OFF, T + 3 * MIN);
  assert.deepEqual(step(state, cfg, ON, T + 4 * MIN), []);
  assert.equal(state.pending, null);
});

test('прежнее правило: через BULB_STALE_HOURS при роутере в сети — по роутеру', () => {
  const { cfg, state } = started();
  const events = drive(state, cfg, LAMP_OFF, T + 3 * MIN, T + 9 * HOUR);
  assert.deepEqual(events.map((e) => e.type), ['off', 'bulb_stale', 'on']);
  assert.equal(state.bulbTrusted, false);
  assert.equal(state.since, new Date(T + 3 * MIN + 8 * HOUR).toISOString());
  assert.deepEqual(step(state, cfg, ON, T + 9 * HOUR + MIN).map((e) => e.type), ['bulb_back']);
});

test('роутер не в сети или не задан — света нет, пока нет лампы', () => {
  for (const router of [false, null]) {
    const state = { ...fresh(T), power: true, bulbTrusted: true };
    assert.equal(decide(state, config(), false, router, T + 20 * HOUR).power, false);
  }
});

test('по роутеру отключение по графику получает начало графика', () => {
  const cfg = config(), state = fresh(T);
  drive(state, cfg, ON, T, T + 2 * MIN);
  state.bulbTrusted = false;
  state.sched = sched({ '2026-11-10': day([['2026-11-10T12:00:00.000Z', '2026-11-10T14:00:00.000Z']]) });
  state.lastCheckAt = new Date(T + 150 * MIN).toISOString();
  const events = drive(state, cfg, ALL_OFF, T + 151 * MIN, T + 152 * MIN);
  assert.equal(events[0].realStart, at('2026-11-10T12:00:00Z'));
  assert.equal(state.since, '2026-11-10T12:00:00.000Z');
});

test('перерыв в проверках — «нет данных», кандидат сохраняется', () => {
  const { cfg, state } = started();
  step(state, cfg, LAMP_OFF, T + 3 * MIN);
  const [e] = step(state, cfg, LAMP_OFF, T + 60 * MIN);
  assert.equal(e.type, 'off');
  assert.equal(e.at, T + 3 * MIN);
  assert.deepEqual(state.gaps, [{ start: new Date(T + 3 * MIN).toISOString(), end: new Date(T + 60 * MIN).toISOString() }]);
  assert.equal(unknownWithin(state, T, T + 2 * HOUR, T + 61 * MIN), 57 * MIN);
});

test('короткий перезапуск не теряет кандидата', () => {
  const { cfg, state } = started();
  step(state, cfg, LAMP_OFF, T + 3 * MIN);
  const restored = JSON.parse(JSON.stringify(state));
  const [e] = step(restored, cfg, LAMP_OFF, T + 5 * MIN);
  assert.equal(e.type, 'off');
  assert.equal(e.at, T + 3 * MIN);
});

test('«без света» не включает часы без данных', () => {
  const state = fresh(T);
  state.history = [{ start: new Date(T).toISOString(), end: new Date(T + 3 * HOUR).toISOString(), scheduled: true }];
  state.gaps = [{ start: new Date(T + HOUR).toISOString(), end: new Date(T + 2 * HOUR).toISOString() }];
  assert.equal(offWithin(state, T, T + 5 * HOUR, T + 5 * HOUR), 2 * HOUR);
});

test('давняя проверка — неизвестно', () => {
  const { cfg, state } = started();
  assert.equal(view(state, cfg, T + 3 * MIN).power, 'on');
  assert.deepEqual(view(state, cfg, T + HOUR), { power: 'unknown', reason: 'stale' });
});

test('отключение через полночь: конец — настоящий, а не полночь', () => {
  const state = fresh(T);
  state.sched = sched({
    '2026-11-10': day([['2026-11-10T20:00:00.000Z', '2026-11-10T22:00:00.000Z']]),
    '2026-11-11': day([['2026-11-10T22:00:00.000Z', '2026-11-11T00:00:00.000Z']]),
  });
  const c = classifyOff(state, config(), at('2026-11-10T20:05:00Z'), at('2026-11-10T20:05:00Z'));
  assert.equal(c.plannedEnd, at('2026-11-11T00:00:00Z'));
});
