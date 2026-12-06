import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { segments, statsText, totals } from '../lib/stats.mjs';
import { createInvite, createHome, emptyRegistry, homeOfChat, removeMember, useInvite, INVITE_TTL } from '../lib/registry.mjs';
import { loadKey, open, seal } from '../lib/secrets.mjs';
import { HOME, HOUR, MIN, at, config, fresh } from './helpers.mjs';

const T0 = at('2026-11-10T00:00:00+02:00');
function tracked() {
  const s = fresh(T0 - 3 * 24 * HOUR);
  s.history = [
    { start: new Date(T0 + 6 * HOUR).toISOString(), end: new Date(T0 + 9 * HOUR + 40 * MIN).toISOString(), scheduled: true },
    { start: new Date(T0 + 14 * HOUR).toISOString(), end: new Date(T0 + 15 * HOUR).toISOString(), scheduled: false },
  ];
  s.power = true;
  s.since = s.history[1].end;
  s.lastCheckAt = new Date(T0 + 18 * HOUR).toISOString();
  return s;
}

test('лента дня: когда свет был, когда пропадал, сколько', () => {
  const s = tracked();
  const now = T0 + 18 * HOUR;
  const list = segments(s, T0, T0 + 24 * HOUR, now).map((x) => [x.kind, (x.end - x.start) / MIN]);
  assert.deepEqual(list, [['on', 360], ['off', 220], ['on', 260], ['off', 60], ['on', 180]]);
  const t = totals(s, T0, T0 + 24 * HOUR, now);
  assert.deepEqual([t.on / MIN, t.off / MIN, t.count, t.unplanned, t.longest / MIN], [800, 280, 2, 1, 220]);
  const text = statsText(s, config(), HOME, now);
  assert.match(text, /💡 00:00–06:00 · 6 ч\n⚡ 06:00–09:40 · 3 ч 40 мин\n💡 09:40–14:00 · 4 ч 20 мин\n⚡ 14:00–15:00 · 1 ч\n💡 15:00–сейчас · 3 ч/);
  assert.match(text, /Итого: свет 13 ч 20 мин · без света 4 ч 40 мин/);
  assert.match(text, /<b>Вчера<\/b>\n💡 00:00–24:00 · 24 ч/);
  assert.match(text, /Отключений 2, вне графика 1 · самое долгое 3 ч 40 мин/);
});

test('перерыв в проверках — «нет данных», а отключение внутри него считается целиком', () => {
  const s = tracked();
  s.gaps = [{ start: new Date(T0 + 13 * HOUR).toISOString(), end: new Date(T0 + 16 * HOUR).toISOString() }];
  const kinds = segments(s, T0, T0 + 24 * HOUR, T0 + 18 * HOUR).map((x) => x.kind);
  assert.deepEqual(kinds, ['on', 'off', 'on', 'unknown', 'off', 'unknown', 'on']);
});

test('без датчика — план по графику и подсказка', () => {
  const s = fresh(T0);
  s.sched = { group: '1.1', days: { '2026-11-10': { status: 'ScheduleApplies', outages: [[new Date(T0 + 8 * HOUR).toISOString(), new Date(T0 + 12 * HOUR).toISOString()]] } } };
  const text = statsText(s, { ...config(), sensorless: true }, HOME, T0 + 10 * HOUR);
  assert.match(text, /Датчика нет/);
  assert.match(text, /💡 00:00–08:00 · 8 ч\n⚡ 08:00–12:00 · 4 ч\n💡 12:00–24:00 · 12 ч/);
});

test('реестр: дом, приглашение на один раз и на сутки, владельца не убрать', () => {
  const reg = emptyRegistry();
  createHome(reg, { owner: '5', name: 'Оля', tz: 'Europe/Kyiv', now: 0 });
  assert.equal(homeOfChat(reg, '5').id, '5');
  const token = createInvite(reg, '5', 0);
  assert.equal(useInvite(reg, token, 1000), '5');
  assert.equal(useInvite(reg, token, 1000), null);
  const old = createInvite(reg, '5', 0);
  assert.equal(useInvite(reg, old, INVITE_TTL + 1), null);
  assert.equal(removeMember(reg, '5', '5'), false);
  assert.throws(() => createHome(reg, { owner: '5', name: 'Оля', tz: 'Europe/Kyiv', now: 0 }));
});

test('сессия шифруется; чужой ключ её не откроет', (t) => {
  const d = mkdtempSync(join(tmpdir(), 'power-bot-key-'));
  t.after(() => rmSync(d, { recursive: true, force: true }));
  const key = loadKey(join(d, 'a.key'));
  const sealed = seal(key, { token: 'tok' });
  assert.ok(!sealed.includes('tok'));
  assert.deepEqual(open(loadKey(join(d, 'a.key')), sealed), { token: 'tok' });
  assert.throws(() => open(loadKey(join(d, 'b.key')), sealed));
});
