import test from 'node:test';
import assert from 'node:assert/strict';
import { dateIn, dayStart, fmtSpan, hm, hourIn } from '../lib/time.mjs';
import { intervals, mergeDays } from '../lib/schedule.mjs';
import { HOME, HOUR, at, day, sched } from './helpers.mjs';

test('начало суток в дни перевода часов', () => {
  assert.equal(dayStart('2026-03-29', HOME), at('2026-03-28T22:00:00Z'));
  assert.equal(dayStart('2026-03-30', HOME), at('2026-03-29T21:00:00Z'));
  assert.equal(dayStart('2026-10-25', HOME), at('2026-10-24T21:00:00Z'));
  assert.equal(dayStart('2026-10-26', HOME), at('2026-10-25T22:00:00Z'));
});

test('пояса с разными датами перехода: разница меняется', () => {
  // Между переходом в Америке (8 марта) и в Европе (29 марта) разница на час меньше.
  const winter = at('2026-03-01T12:00:00Z'), between = at('2026-03-15T12:00:00Z');
  assert.equal(hm(winter, 'America/New_York'), '07:00');
  assert.equal(hm(between, 'America/New_York'), '08:00');
  assert.equal(hm(winter, HOME), hm(between, HOME));
});

test('полночь — это 0 часов, а не 24', () => {
  assert.equal(hourIn(at('2026-11-10T22:00:00Z'), HOME), 0);
});

test('промежуток через полночь получателя', () => {
  const now = at('2026-11-10T12:00:00Z');
  assert.equal(fmtSpan(at('2026-11-10T21:00:00Z'), at('2026-11-10T23:00:00Z'), HOME, now), 'сегодня 23:00–01:00');
  assert.equal(dateIn(at('2026-11-10T21:00:00Z'), HOME), '2026-11-10');
});

test('куски по разные стороны полуночи склеиваются', () => {
  const s = sched({
    '2026-11-10': day([['2026-11-10T20:00:00Z', '2026-11-10T22:00:00Z']]),
    '2026-11-11': day([['2026-11-10T22:00:00Z', '2026-11-11T00:00:00Z'], ['2026-11-11T05:00:00Z', '2026-11-11T07:00:00Z']]),
  });
  assert.deepEqual(intervals(s).map((i) => (i.end - i.start) / HOUR), [4, 2]);
});

test('вчерашний день остаётся в графике, позавчерашний уходит', () => {
  const merged = mergeDays({ '2026-11-08': day([]), '2026-11-09': day([]) }, { '2026-11-10': day([]) }, at('2026-11-10T10:00:00Z'), HOME);
  assert.deepEqual(Object.keys(merged).sort(), ['2026-11-09', '2026-11-10']);
});
