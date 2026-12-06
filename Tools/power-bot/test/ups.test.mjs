// ДБЖ ПК как датчик: разбор ViewPower, опрос (fetch подменён — сети нет), движок, тексты, API.
// viewpower-line.json — живой ответ ViewPower (сокращён), viewpower-battery.json — синтетика «Battery mode» (живого нет).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { parseUps, readUps, UPS_PATH, UPS_STALE_MS } from '../lib/ups.mjs';
import { step, upsFresh, upsStep, UPS_DISAGREE_MS, UPS_FRESH_MS, UPS_NODATA_MS } from '../lib/engine.mjs';
import { offMessage, onMessage, statusText } from '../lib/text.mjs';
import { statusPayload } from '../lib/api.mjs';
import { announceEvents } from '../lib/notify.mjs';
import { HOME, HOUR, MIN, at, config, day, fresh, recorder, sched } from './helpers.mjs';

const fixture = (name) => JSON.parse(readFileSync(new URL(`./fixtures/viewpower-${name}.json`, import.meta.url), 'utf8'));
const withInfo = (name, patch) => { const d = fixture(name); Object.assign(d.workInfo, patch); return d; };
const VP_NOW = fixture('line').workInfo.currentTime.time;

const T = at('2026-11-10T10:00:00Z');
const S = 1000;
const AC = { mode: 'ac', percent: 100, minutesLeft: null, low: false, reason: null };
const BAT = { mode: 'battery', percent: 80, minutesLeft: 25, low: false, reason: null };
const NODATA = { mode: 'unknown', percent: null, minutesLeft: null, low: false, reason: 'login' };
const ON = { bulbOnline: true, routerOnline: true };
const LAMP_OFF = { bulbOnline: false, routerOnline: true };

/** Свет есть по лампе с T, ДБЖ опрошен дважды «от сети». */
function started() {
  const cfg = config(), state = fresh(T);
  step(state, cfg, ON, T);
  step(state, cfg, ON, T + MIN);
  upsStep(state, cfg, AC, T + MIN + 10 * S);
  upsStep(state, cfg, AC, T + MIN + 20 * S);
  return { cfg, state, t: T + MIN + 20 * S };
}

// MARK: разбор

test('ViewPower: Line mode — свет есть; Battery mode — батарея, заряд и минуты', () => {
  assert.deepEqual(parseUps(JSON.stringify(fixture('line')), VP_NOW), { ...AC, percent: 100 }, 'на сети 0 минут — не «осталось 0»');
  assert.deepEqual(parseUps(fixture('battery'), VP_NOW), BAT);
  for (const m of ['ECO mode', 'Bypass mode', 'LINE MODE']) assert.equal(parseUps(withInfo('line', { workMode: m }), VP_NOW).mode, 'ac', m);
});

test('ViewPower: тест батареи, Standby, Fault, нет связи, незнакомое — unknown', () => {
  for (const m of ['Battery test mode', 'Battery Test', 'Standby mode', 'Fault mode', 'Shutdown mode', 'No connection', '----', '']) {
    assert.deepEqual(parseUps(withInfo('battery', { workMode: m }), VP_NOW), { mode: 'unknown', percent: null, minutesLeft: null, low: false, reason: 'mode' }, m);
  }
});

test('ViewPower: садится — предупреждение или ≤ 20 %; заряд null/"" — не 0 %; данные старше 60 с — unknown', () => {
  assert.equal(parseUps(withInfo('battery', { batteryCapacity: 20 }), VP_NOW).low, true);
  assert.equal(parseUps(withInfo('battery', { warnings: ['Battery low'] }), VP_NOW).low, true);
  assert.equal(parseUps(withInfo('line', { batteryCapacity: 10 }), VP_NOW).low, false);
  for (const v of [null, '', '----', 101]) assert.equal(parseUps(withInfo('battery', { batteryCapacity: v }), VP_NOW).percent, null, String(v));
  assert.equal(parseUps(fixture('battery'), VP_NOW + UPS_STALE_MS + 1).reason, 'stale');
});

test('ViewPower: «nologin», HTML, пусто — unknown с причиной', () => {
  assert.equal(parseUps('nologin', VP_NOW).reason, 'login');
  for (const t of ['<html></html>', '', '{}', '{"workInfo":1}']) assert.equal(parseUps(t, VP_NOW).reason, 'format', t);
});

// MARK: опрос

const response = (status, body) => ({ status, text: async () => body, body: { cancel: async () => {} } });

test('readUps: GET на reqMonitorData без перехода по редиректу; 200 — показание', async () => {
  let seen;
  const r = await readUps('http://pc.example:15178/', {
    fetchImpl: async (url, opts) => { seen = { url, opts }; return response(200, JSON.stringify(fixture('battery'))); }, now: () => VP_NOW,
  });
  assert.deepEqual(r, BAT);
  assert.equal(seen.url, `http://pc.example:15178${UPS_PATH}?${VP_NOW}`);
  assert.equal(seen.opts.method, 'GET');
  assert.equal(seen.opts.redirect, 'manual', 'редирект на вход не идём');
});

test('readUps: ПК не отвечает — null (норма); вход/ошибка — unknown с причиной', async () => {
  assert.equal(await readUps('http://pc', { fetchImpl: async () => { throw new TypeError('fetch failed'); } }), null);
  assert.equal(await readUps('http://pc', { fetchImpl: async () => { throw new DOMException('timeout', 'TimeoutError'); } }), null);
  assert.equal((await readUps('http://pc', { fetchImpl: async () => response(302, '') })).reason, 'login');
  assert.equal((await readUps('http://pc', { fetchImpl: async () => response(401, '') })).reason, 'login');
  assert.equal((await readUps('http://pc', { fetchImpl: async () => response(500, 'x') })).reason, 'http');
  assert.equal((await readUps('http://pc', { fetchImpl: async () => response(200, 'x'.repeat((1 << 20) + 1)) })).reason, 'format');
  assert.equal(await readUps('http://pc', { fetchImpl: async () => ({ status: 200, text: async () => { throw new Error('обрыв'); } }) }), null);
});

// MARK: движок

test('две «Battery mode» подряд — пропажа, время — первая; одна — ничего', () => {
  const { cfg, state, t } = started();
  assert.equal(state.power, true);
  assert.deepEqual(upsStep(state, cfg, BAT, t + 10 * S), []);
  assert.equal(state.power, true, 'один провал — не пропажа');
  const [e] = upsStep(state, cfg, BAT, t + 20 * S);
  assert.equal(e.type, 'off');
  assert.equal(e.via, 'ups');
  assert.equal(e.at, t + 10 * S);
  assert.equal(e.percent, 80);
  assert.equal(e.minutesLeft, 25);
  assert.equal(state.since, new Date(t + 10 * S).toISOString());
  const [back] = [upsStep(state, cfg, AC, t + 30 * S), upsStep(state, cfg, AC, t + 40 * S)][1];
  assert.equal(back.type, 'on');
  assert.equal(back.via, 'ups');
  assert.equal(back.lasted, 20 * S);
});

test('провал и сразу сеть — счёт сначала', () => {
  const { cfg, state, t } = started();
  upsStep(state, cfg, BAT, t + 10 * S);
  upsStep(state, cfg, AC, t + 20 * S);
  assert.deepEqual(upsStep(state, cfg, BAT, t + 30 * S), []);
  assert.equal(state.power, true);
});

test('перерыв в ответах дольше 30 с — показания не склеиваются', () => {
  const { cfg, state, t } = started();
  upsStep(state, cfg, BAT, t + 10 * S);
  assert.deepEqual(upsStep(state, cfg, BAT, t + 10 * S + UPS_FRESH_MS + S), [], 'после перерыва — снова первое');
  assert.equal(state.power, true);
});

test('ДБЖ свежий — лампа свет не меняет; ПК пропал — снова лампа', () => {
  const { cfg, state, t } = started();
  assert.ok(upsFresh(state, t));
  assert.deepEqual(step(state, cfg, LAMP_OFF, t + 5 * S), []);
  assert.deepEqual(step(state, cfg, LAMP_OFF, t + 15 * S), []);
  assert.equal(state.power, true, 'решает ДБЖ');
  assert.equal(state.pending, null);
  upsStep(state, cfg, null, t + 25 * S); // ПК выключили
  const later = t + UPS_FRESH_MS + 30 * S;
  assert.ok(!upsFresh(state, later));
  assert.deepEqual(step(state, cfg, LAMP_OFF, later), []);
  const [e] = step(state, cfg, LAMP_OFF, later + MIN);
  assert.equal(e.type, 'off');
  assert.equal(e.via, undefined, 'по лампе — как раньше');
});

test('ПК выключился посреди пропажи (ViewPower по своим настройкам) — «света нет» держится по лампе', () => {
  const { cfg, state, t } = started();
  upsStep(state, cfg, BAT, t + 10 * S);
  upsStep(state, cfg, BAT, t + 20 * S);
  assert.equal(state.power, false);
  for (let k = 3; k < 10; k++) assert.deepEqual(upsStep(state, cfg, null, t + k * 10 * S), []);
  assert.deepEqual(step(state, cfg, { bulbOnline: false, routerOnline: false }, t + 5 * MIN), []);
  assert.deepEqual(step(state, cfg, { bulbOnline: false, routerOnline: false }, t + 6 * MIN), []);
  assert.equal(state.power, false, 'ложного «свет появился» нет');
});

test('ДБЖ отвечает без данных 10 мин — одно сообщение админу; данные вернулись — одно «снова»', () => {
  const { cfg, state, t } = started();
  assert.deepEqual(upsStep(state, cfg, NODATA, t + 10 * S), []);
  assert.ok(!upsFresh(state, t + 10 * S), 'без данных — решает лампа');
  assert.deepEqual(upsStep(state, cfg, NODATA, t + 10 * S + UPS_NODATA_MS - S), []);
  assert.deepEqual(upsStep(state, cfg, NODATA, t + 10 * S + UPS_NODATA_MS), [{ type: 'ups_nodata', reason: 'login' }]);
  assert.deepEqual(upsStep(state, cfg, NODATA, t + 20 * S + UPS_NODATA_MS), [], 'один раз');
  assert.deepEqual(upsStep(state, cfg, AC, t + 30 * S + UPS_NODATA_MS), [{ type: 'ups_back' }]);
});

test('ПК не отвечает вовсе (выключен) — без сообщений', () => {
  const { cfg, state, t } = started();
  for (let k = 1; k < 200; k++) assert.deepEqual(upsStep(state, cfg, null, t + k * 10 * S), []);
});

test('лампа и ДБЖ не согласны дольше 5 мин — одно сообщение админу, решение за ДБЖ', () => {
  const { cfg, state, t } = started();
  let events = [];
  for (let k = 1; k * 10 * S <= UPS_DISAGREE_MS + 3 * MIN; k++) {
    const now = t + k * 10 * S;
    upsStep(state, cfg, AC, now);
    if (k % 6 === 0) events.push(...step(state, cfg, LAMP_OFF, now));
  }
  const notes = events.filter((e) => e.type === 'ups_disagree');
  assert.equal(notes.length, 1);
  assert.equal(notes[0].ups, true);
  assert.equal(notes[0].lamp, false);
  assert.equal(state.power, true);
});

test('по ДБЖ начало не подгоняется под график (время точное)', () => {
  const { cfg, state, t } = started();
  state.bulbTrusted = false;
  state.sched = sched({ '2026-11-10': day([['2026-11-10T09:30:00.000Z', '2026-11-10T12:00:00.000Z']]) });
  upsStep(state, cfg, BAT, t + 10 * S);
  const [e] = upsStep(state, cfg, BAT, t + 20 * S);
  assert.equal(e.realStart, null);
  assert.equal(state.since, new Date(t + 10 * S).toISOString());
});

// MARK: тексты и API

test('тексты: «по ДБЖ ПК» с зарядом и запасом; панель «точно и сразу»', () => {
  const { cfg, state, t } = started();
  upsStep(state, cfg, BAT, t + 10 * S);
  const [off] = upsStep(state, cfg, BAT, t + 20 * S);
  const text = offMessage(off, HOME, t + 20 * S);
  assert.match(text, /^⚡ <b>Свет пропал<\/b>/);
  assert.match(text, /\n🔋 по ДБЖ ПК · заряд 80 %, хватит на ≈ 25 мин/);
  assert.match(statusText(state, cfg, HOME, t + 25 * S), /🔋 по ДБЖ ПК · точно и сразу/);
  upsStep(state, cfg, AC, t + 30 * S);
  const [on] = upsStep(state, cfg, AC, t + 40 * S);
  const onText = onMessage(on, state, HOME, t + 40 * S);
  assert.match(onText, /^💡 <b>Свет появился<\/b>/);
  assert.match(onText, /\n🔋 по ДБЖ ПК(\n|$)/, 'без заряда — свет есть');
  // ПК пропал — панель снова «по датчику» (лампочка).
  assert.match(statusText(state, cfg, HOME, t + 40 * S + UPS_FRESH_MS + S), /🔌 по датчику/);
});

test('по лампе тексты прежние — строки ДБЖ нет', () => {
  const cfg = config(), state = fresh(T);
  step(state, cfg, ON, T); step(state, cfg, ON, T + MIN);
  step(state, cfg, LAMP_OFF, T + 2 * MIN);
  const [e] = step(state, cfg, LAMP_OFF, T + 3 * MIN);
  assert.doesNotMatch(offMessage(e, HOME, T + 3 * MIN), /ДБЖ/);
});

test('API: source ups и датчик ups, пока ДБЖ свежий; адреса ПК нет', () => {
  const { cfg, state, t } = started();
  const p = statusPayload(state, { ...cfg, ups: { url: 'http://100.64.0.9:15178', pollSec: 10 } }, t + 5 * S);
  assert.equal(p.source, 'ups');
  assert.equal(p.confidence, 'high');
  assert.deepEqual(p.sensors.find((x) => x.kind === 'ups'), { kind: 'ups', online: true, mode: 'ac', percent: 100, minutesLeft: null });
  assert.ok(!JSON.stringify(p).includes('100.64.0.9'));
  const later = statusPayload(state, cfg, t + UPS_FRESH_MS + S);
  assert.equal(later.source, 'lamp');
  assert.equal(later.sensors.find((x) => x.kind === 'ups').online, false);
  const noUps = statusPayload(fresh(T), cfg, T);
  assert.ok(!noUps.sensors.some((x) => x.kind === 'ups'), 'без датчика — как раньше');
});

test('админу: расхождение, нет данных, данные вернулись — только админу', async () => {
  const users = [{ id: '1', tz: HOME, admin: true }, { id: '2', tz: HOME, admin: false }];
  const { sent, send } = recorder(users);
  const ctx = { state: fresh(T), config: config(), send, now: () => T + 6 * MIN };
  await announceEvents([
    { type: 'ups_disagree', ups: true, lamp: false, since: T },
    { type: 'ups_nodata', reason: 'login' },
    { type: 'ups_back' },
  ], ctx);
  assert.deepEqual(sent.map((m) => m.to), ['1', '1', '1']);
  assert.match(sent[0].text, /ДБЖ ПК и лампочка не согласны[\s\S]*ДБЖ: свет есть, лампочка: света нет — уже 6 мин/);
  assert.match(sent[1].text, /ДБЖ ПК не даёт данных[\s\S]*ViewPower просит вход/);
  assert.match(sent[2].text, /ДБЖ ПК снова даёт данные/);
});

test('настройки: без UPS_URL датчика нет; опрос не чаще 5 с', () => {
  assert.equal(config().ups.url, null);
  assert.equal(config({ UPS_URL: 'http://pc:15178' }).ups.pollSec, 10);
  assert.equal(config({ UPS_URL: 'http://pc:15178', UPS_POLL_SEC: '1' }).ups.pollSec, 5);
});

// MARK: ревью #265

test('ревью: лампа не в доверии, свет пропал по ДБЖ, ПК выключился — роутер на ИБП не даёт ложного «Свет появился»', () => {
  const { cfg, state, t } = started();
  state.bulbTrusted = false; // выключатель лампы выключен дольше BULB_STALE_HOURS — проверка по роутеру
  upsStep(state, cfg, BAT, t + 10 * S);
  upsStep(state, cfg, BAT, t + 20 * S);
  assert.equal(state.power, false);
  assert.equal(state.offByUps, true);
  // ПК выключился (ViewPower по своим настройкам), роутер на ИБП ещё в сети, лампа выключена выключателем.
  for (let k = 1; k <= 5; k++) assert.deepEqual(step(state, cfg, LAMP_OFF, t + k * MIN), [], `проверка ${k}`);
  assert.equal(state.power, false);
  // Лампа в сети — свет появился (как раньше, двумя проверками).
  step(state, cfg, ON, t + 6 * MIN);
  const [e] = step(state, cfg, ON, t + 7 * MIN);
  assert.equal(e.type, 'on');
  assert.equal(state.offByUps, false);
});

test('ревью: «свет появился» по ДБЖ после выключения ПК — тоже годится', () => {
  const { cfg, state, t } = started();
  upsStep(state, cfg, BAT, t + 10 * S);
  upsStep(state, cfg, BAT, t + 20 * S);
  const back = t + 10 * MIN; // ПК включили — перерыв в ответах
  assert.deepEqual(upsStep(state, cfg, AC, back), []);
  const [e] = upsStep(state, cfg, AC, back + 10 * S);
  assert.equal(e.type, 'on');
  assert.equal(e.via, 'ups');
});

test('ревью: одно показание ДБЖ не даёт ему власти — лампа решает, пока ДБЖ не подтверждён', () => {
  const cfg = config(), state = fresh(T);
  step(state, cfg, ON, T); step(state, cfg, ON, T + MIN);
  upsStep(state, cfg, AC, T + MIN + 5 * S);
  assert.ok(!upsFresh(state, T + MIN + 6 * S), 'одно показание');
  upsStep(state, cfg, AC, T + MIN + 15 * S);
  assert.ok(upsFresh(state, T + MIN + 16 * S), 'два подряд');
  upsStep(state, cfg, BAT, T + MIN + 25 * S);
  assert.ok(upsFresh(state, T + MIN + 26 * S), 'смена режима без перерыва — ДБЖ по-прежнему главный');
});

test('ревью: свежесть — по часам ПК (заголовок Date), не Pi; большой ответ по Content-Length не читается', async () => {
  const pcNow = VP_NOW + 10 * S;
  const headers = (h) => ({ get: (k) => h[k.toLowerCase()] ?? null });
  const piFarAhead = () => VP_NOW + 10 * MIN; // часы Pi ушли на 10 мин
  const ok = await readUps('http://pc', {
    now: piFarAhead,
    fetchImpl: async () => ({ status: 200, headers: headers({ date: new Date(pcNow).toUTCString() }), text: async () => JSON.stringify(fixture('battery')) }),
  });
  assert.equal(ok.mode, 'battery');
  let read = false;
  const big = await readUps('http://pc', {
    fetchImpl: async () => ({ status: 200, headers: headers({ 'content-length': String(2 << 20) }), body: { cancel: async () => {} },
      text: async () => { read = true; return ''; } }),
  });
  assert.equal(big.reason, 'format');
  assert.equal(read, false);
});

test('ревью: sinceUncertaintySec по ДБЖ — два его опроса', () => {
  const { cfg, state, t } = started();
  const withUps = { ...cfg, ups: { url: 'http://pc', pollSec: 10 } };
  assert.equal(statusPayload(state, withUps, t + 5 * S).sinceUncertaintySec, 20);
  assert.equal(statusPayload(fresh(T), cfg, T).sinceUncertaintySec, cfg.pollSec * 2);
});

test('ревью: лампа выключена, ПК не включали, роутер в сети 2 ч — одно сообщение админу, свет не меняется', async () => {
  const { cfg, state, t } = started();
  state.bulbTrusted = false;
  upsStep(state, cfg, BAT, t + 10 * S);
  upsStep(state, cfg, BAT, t + 20 * S);
  const notes = [];
  for (let k = 1; k <= 12 * 60; k++) notes.push(...step(state, cfg, LAMP_OFF, t + k * MIN));
  assert.equal(state.power, false);
  assert.deepEqual(notes.map((e) => e.type), ['ups_router_only']);
  assert.equal(notes[0].since, t + MIN);
  const users = [{ id: '1', tz: HOME, admin: true }, { id: '2', tz: HOME, admin: false }];
  const { sent, send } = recorder(users);
  await announceEvents(notes, { state, config: cfg, send, now: () => t + 121 * MIN });
  assert.deepEqual(sent.map((m) => m.to), ['1']);
  assert.match(sent[0].text, /Свет, похоже, есть[\s\S]*роутер работает уже 2 ч[\s\S]*Включите лампочку или ПК/);
  // Лампу включили — свет появился, счётчик сброшен.
  step(state, cfg, ON, t + 13 * HOUR);
  const [on] = step(state, cfg, ON, t + 13 * HOUR + MIN);
  assert.equal(on.type, 'on');
  assert.equal(state.routerOnlySince, null);
});
