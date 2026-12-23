// Дневной лимит Durable Objects: сколько вопросов к комнатам стоит «кто в эфире», что отвечает сервер при исчерпанном лимите
// и как часто спрашивает страница.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const nodeCrypto = require('node:crypto');

const src = (name) => fs.readFileSync(`${__dirname}/../src/${name}`, 'utf8');
const source = ['limits.js', 'auth.js', 'csp.js', 'index.js'].map(src).join('\n').replace(/^import .*;$/gm, '')
  .replace('export default', 'const worker =').replace('export class Room', 'class Room').replace(/^export (async function|function|const)/gm, '$1');
const LIMIT = 'Exceeded allowed volume of requests in Durable Objects free tier.';
const ME = '1000000001', SASHA = '1000000002', MARKO = '1000000003';
const V2 = 'mu-share-2';

const { publicKey, privateKey } = nodeCrypto.generateKeyPairSync('ed25519');
const pub = publicKey.export({ format: 'jwk' }).x;

function world() {
  const w = { now: Date.UTC(2026, 11, 23, 14, 28), calls: [], live: new Set([SASHA]), owner: pub, error: null };
  const env = { AUTH_MODE: 'required', ROOMS: { idFromName: (n) => n, get: (name) => ({ fetch: async (url) => {
    const path = new URL(url instanceof Request ? url.url : url).pathname;
    w.calls.push(`${name}${path}`);
    if (w.error) throw new Error(w.error);
    if (path === '/owner') return Response.json({ pub: w.owner });
    return new Response(w.live.has(name) ? '1' : '0', { headers: { 'x-relay-revision': 'r' } });
  } }) } };
  const context = vm.createContext({ Date: { now: () => w.now }, Response, Request, Headers, URL, TextEncoder, crypto: globalThis.crypto, atob, btoa,
    console: { error() {} }, page: 'PAGE', landing: 'LANDING' });
  vm.runInContext(`${source}\nthis.worker = worker;`, context);
  const headers = { 'x-macutils-client': V2 };
  w.status = (ids, query = '') => {
    const sig = nodeCrypto.sign(null, Buffer.from(`mu-share/v2\nstatus\n${ME}\n${w.now}\n${ids.join(',')}`), privateKey).toString('base64url');
    return context.worker.fetch(new Request(`https://r.example/status${query}`, { method: 'POST', headers, body: JSON.stringify({ v: 2, id: ME, pub, ts: w.now, ids, sig }) }), env);
  };
  w.get = (path, extra = {}) => context.worker.fetch(new Request(`https://r.example${path}`, { headers: { ...headers, ...extra } }), env);
  return w;
}

test('/status: владелец и свежие ответы помнятся — старый клиент с опросом раз в 10 с тратит в разы меньше', async () => {
  const w = world();
  for (let i = 0; i < 12; i++) {
    const response = await w.status([SASHA, MARKO]);
    assert.equal(response.status, 200);
    w.now += 10_000;
  }
  const naive = 12 * 3;
  assert.ok(w.calls.length <= 13, `запросов к комнатам ${w.calls.length}, раньше было бы ${naive}`);
  assert.equal(w.calls.filter((c) => c.endsWith('/owner')).length, 1);
});

test('/status: ответ не старше 20 с; `fresh` спрашивает комнаты сразу', async () => {
  const w = world();
  assert.deepEqual(await (await w.status([SASHA])).json(), { [SASHA]: true });
  w.live.clear(); w.now += 5000;
  assert.deepEqual(await (await w.status([SASHA])).json(), { [SASHA]: true });
  assert.deepEqual(await (await w.status([SASHA], '?fresh=1')).json(), { [SASHA]: false });
  w.live.add(SASHA); w.now += 20_000;
  assert.deepEqual(await (await w.status([SASHA])).json(), { [SASHA]: true });
});

test('/status: отказ «не владелец» не запоминается, чужой ключ по памяти не проходит', async () => {
  const w = world();
  w.owner = null;
  assert.equal((await w.status([SASHA])).status, 403);
  w.owner = pub;
  assert.equal((await w.status([SASHA])).status, 200, 'ключ привязался — сразу можно');
});

test('лимит исчерпан: комната, host-check и /status отвечают 503 daily-limit с временем до 00:00 UTC, а не 500', async () => {
  const w = world(); w.error = LIMIT;
  const answers = [await w.get(`/room/${ME}?role=host`, { Upgrade: 'websocket' }), await w.get(`/room/${ME}/host-check`), await w.status([SASHA])];
  for (const response of answers) {
    assert.equal(response.status, 503);
    assert.equal(response.headers.get('x-relay-error'), 'daily-limit');
    assert.equal(response.headers.get('retry-after'), String(9 * 3600 + 32 * 60));
    assert.deepEqual(await response.json(), { error: 'daily-limit' });
  }
  assert.equal((await w.get('/version')).status, 200);
});

test('лимит исчерпан посреди опроса известным владельцем — тоже daily-limit; прочие сбои не маскируются', async () => {
  const w = world();
  await w.status([SASHA]);
  w.now += 30_000; w.error = LIMIT;
  assert.equal((await w.status([SASHA])).headers.get('x-relay-error'), 'daily-limit');
  w.error = 'boom';
  await assert.rejects(w.get(`/room/${ME}/host-check`), /boom/);
});

// ---- Страница ----
const html = src('index.html');
const cut = (from, to) => { const a = html.indexOf(from), b = html.indexOf(to, a); assert.ok(a > 0 && b > a, from); return html.slice(a, b); };
const poll = vm.runInNewContext(`${cut('// <live-poll>', '// </live-poll>')}; ({ livePollEvery, livePauseAfter, dailyLimitText })`, { Date, Infinity });

test('опрос страницы: список виден — раз в 30 с; скрыт — только для уведомлений приложения; старая MU Station — раз в минуту', () => {
  assert.equal(poll.livePollEvery({ visible: true, notices: false }), 30_000);
  assert.equal(poll.livePollEvery({ visible: false, notices: false }), Infinity);
  assert.equal(poll.livePollEvery({ visible: false, notices: true }), 60_000);
  assert.equal(poll.livePollEvery({ visible: false, notices: true, gapMs: 270_000 }), 120_000);
});

test('текст лимита: местное время сброса 00:00 UTC, в том числе через границу месяца', () => {
  const iso = (d) => d.toISOString();
  assert.match(poll.dailyLimitText(new Date('2026-12-23T14:28:00Z'), iso), /после 2026-12-24T00:00:00\.000Z\.$/);
  assert.match(poll.dailyLimitText(new Date('2026-12-31T23:59:59Z'), iso), /2027-01-01T00:00/);
});

function poller({ mu, visible = true, answer, keyReady = Promise.resolve() }) {
  const p = { now: 0, asked: 0, at: [], open: null };
  const button = { style: {}, getClientRects: () => [1] };
  const context = vm.createContext({ performance: { now: () => p.now }, window: { mu }, inBackground: false, live: null, document: { hidden: !visible, addEventListener() {} },
    pageKeyReady: keyReady, setInterval() {}, $: () => button, getComputedStyle: () => ({ visibility: 'visible' }), Set,
    history: () => [{ id: SASHA, last: 1 }], renderHistory() {}, tellLive() {}, fetchLive: async (ids) => { p.asked++; p.at.push(p.now); return answer(ids); } });
  vm.runInContext(`${cut('// <live-poll>', '// </live-poll>')}\n${cut('let liveAskedAt', '// ---- Метки и рисунки')}\nthis.tick = liveTick;`, context);
  p.open = () => button.onclick();
  p.run = async (seconds) => { for (let i = 0; i < seconds; i += 5) { context.tick(); await new Promise(setImmediate); p.now += 5000; } };
  return p;
}

test('опрос страницы за 10 минут: видимый список — 20 раз, браузер со скрытым — ни разу, при лимите — один', async () => {
  const ok = (ids) => ({ [ids[0]]: true });
  const seen = poller({ answer: ok }); await seen.run(600); assert.equal(seen.asked, 20);
  const hidden = poller({ visible: false, answer: ok }); await hidden.run(600); assert.equal(hidden.asked, 0);
  const notices = poller({ visible: false, mu: { peopleLive() {}, peopleGapMs: 270_000 }, answer: ok }); await notices.run(600); assert.equal(notices.asked, 5);
  const limited = poller({ answer: () => { throw new Error('daily-limit'); } }); await limited.run(600); assert.equal(limited.asked, 1);
});

test('первый опрос — только с загруженным ключом: до него ни таймер, ни кнопка не спрашивают, после — сразу', async () => {
  let ready;
  const p = poller({ keyReady: new Promise((resolve) => { ready = resolve; }), answer: (ids) => ({ [ids[0]]: true }) });
  await p.run(10); p.open(); await new Promise(setImmediate);
  assert.equal(p.asked, 0, 'без ключа сервер ответил бы 426');
  ready(); await new Promise(setImmediate);
  assert.deepEqual(p.at, [10_000], 'не ждём следующих 30 с');
  await p.run(60);
  assert.deepEqual(p.at, [10_000, 40_000], 'дальше — обычный шаг');
});

test('ключ не загрузился: опрос не замирает навсегда', async () => {
  const p = poller({ keyReady: Promise.reject(new Error('хранилище')), answer: () => ({}) });
  await new Promise(setImmediate);
  assert.equal(p.asked, 1);
});

test('fetchLive: 5xx и 429 — без второго запроса GET, причина видна вызывающему', async () => {
  for (const [status, body, reason] of [[503, { error: 'daily-limit' }, 'daily-limit'], [503, { error: 'unavailable' }, 'server'], [500, null, 'server'], [429, {}, 'rate-limited']]) {
    const sent = [];
    const context = vm.createContext({ appSigns: () => false, canSign: () => true, pageKey: { pub: 'p', sign: async () => 's' }, myId: ME, Date, JSON,
      fetch: async (url) => { sent.push(url); return { status, ok: false, json: async () => { if (!body) throw new Error('не JSON'); return body; } }; } });
    vm.runInContext(`${cut('let signedStatus = true;', 'let liveAskedAt')}\nthis.fetchLive = fetchLive;`, context);
    await assert.rejects(context.fetchLive([SASHA], true), new RegExp(reason));
    assert.deepEqual(sent, ['/status?auth=v2&fresh=1']);
  }
});

test('звук помощника: кусочки по 10 мс склеиваются до 40 мс без потерь; остаток после перерыва отбрасывается', () => {
  const { audioJoiner } = vm.runInNewContext(`${cut('// <audio-join>', '// </audio-join>')}; ({ audioJoiner })`, { Uint8Array, Infinity });
  const join = audioJoiner(), chunk = (v) => new Uint8Array(480).fill(v);
  const out = [];
  for (let i = 0; i < 8; i++) { const p = join(chunk(i + 1), i * 10); if (p) out.push(p); }
  assert.equal(out.length, 2, '100 сообщений в секунду → 25');
  assert.deepEqual([out[0].length, out[0][0], out[0][1], out[0][1920], out[1][1]], [1921, 2, 1, 4, 5]);
  join(chunk(9), 80);
  let first = null;
  for (let i = 0; !first; i++) first = join(chunk(20 + i), 1000 + i * 10);
  assert.equal(first[1], 20, 'старый остаток не попал в новую фразу');
});
