import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer, get, request } from 'node:http';
import { allowedHost, createApi, tailscaleAddress } from '../lib/api.mjs';
import { HOUR, at, config, day, fresh, sched } from './helpers.mjs';

const TOKEN = 't'.repeat(40);
const NOW = at('2026-11-10T10:00:00Z');
const quiet = { log() {}, error() {} };
const sample = () => ({
  ...fresh(NOW - 48 * HOUR), power: false, bulbTrusted: true, since: new Date(NOW - HOUR).toISOString(),
  lastCheckAt: new Date(NOW).toISOString(), sensors: { lamp: false, router: true },
  outage: { start: new Date(NOW - HOUR).toISOString(), plannedEnd: NOW + HOUR, scheduled: true },
  sched: sched({
    '2026-11-10': day([['2026-11-10T09:00:00.000Z', '2026-11-10T11:00:00.000Z']]),
    '2026-11-11': day([], 'WaitingForSchedule'),
  }),
  users: [{ id: '555000111', tz: 'UTC', name: 'Secret Name' }], panels: { 555000111: { id: 1 } },
});

async function start(t, state = sample(), extra = {}) {
  const cfg = { ...config(), api: { host: '127.0.0.1', port: 0, token: TOKEN } };
  const api = createApi({ config: cfg, getState: () => state, now: () => NOW, log: quiet, ...extra });
  api.start();
  t.after(() => api.stop());
  while (!api.address()) await new Promise((r) => setTimeout(r, 5));
  return { api, state, port: api.address().port };
}
function call(port, path, { method = 'GET', token = TOKEN, headers = {} } = {}) {
  return new Promise((resolve, reject) => {
    const req = request({ host: '127.0.0.1', port, path, method, agent: false, headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), ...headers } }, (res) => {
      let body = '';
      res.on('data', (c) => (body += c));
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: body && JSON.parse(body), raw: body }));
    });
    req.on('error', reject);
    req.end();
  });
}

test('без токена и с чужим токеном — 401, не GET — 405', async (t) => {
  const { port } = await start(t);
  assert.equal((await call(port, '/v1/status', { token: null })).status, 401);
  assert.equal((await call(port, '/v1/status', { token: 'x'.repeat(40) })).status, 401);
  assert.equal((await call(port, '/v1/status', { method: 'POST' })).status, 405);
  assert.equal((await call(port, '/nothing')).status, 404);
});

test('status: время в ISO, источник, график; личных данных нет', async (t) => {
  const { port } = await start(t);
  const r = await call(port, '/v1/status');
  assert.equal(r.status, 200);
  assert.equal(r.body.power, 'off');
  assert.equal(r.body.source, 'lamp');
  assert.deepEqual(r.body.next, { type: 'on', at: '2026-11-10T11:00:00.000Z', source: 'schedule' });
  for (const path of ['/v1/status', '/v1/history', '/v1/schedule']) {
    assert.doesNotMatch((await call(port, path)).raw, /555000111|Secret|"lamp":"|routerId|deviceId|Athens/);
  }
});

test('ETag: без изменений — 304', async (t) => {
  const { port, state } = await start(t);
  const first = await call(port, '/v1/status');
  const headers = { 'if-none-match': first.headers.etag };
  assert.equal((await call(port, '/v1/status', { headers })).status, 304);
  state.power = true;
  assert.equal((await call(port, '/v1/status', { headers })).status, 200);
});

test('schedule и history', async (t) => {
  const { port } = await start(t);
  const one = await call(port, '/v1/schedule?date=2026-11-10');
  assert.equal(one.body.status, 'applies');
  assert.equal(one.body.dayStart, '2026-11-09T22:00:00.000Z');
  assert.equal((await call(port, '/v1/schedule')).body.days.length, 2);
  assert.equal((await call(port, '/v1/schedule?date=2026-12-01')).status, 404);
  assert.equal((await call(port, '/v1/schedule?date=abc')).status, 400);
  const history = await call(port, '/v1/history?days=7');
  assert.equal(history.body.outages.at(-1).end, null);
  assert.equal((await call(port, '/v1/history?days=99')).status, 400);
});

test('до первой проверки — 503', async (t) => {
  const { port } = await start(t, fresh(NOW));
  assert.equal((await call(port, '/v1/status')).status, 503);
});

test('events: пропущенное по Last-Event-ID и новое', async (t) => {
  const { api, port } = await start(t);
  api.publish('power', { n: 1 });
  api.publish('power', { n: 2 });
  const text = await new Promise((resolve, reject) => {
    let body = '';
    const req = get({ host: '127.0.0.1', port, path: '/v1/events', agent: false, headers: { authorization: `Bearer ${TOKEN}`, 'last-event-id': '1' } }, (res) => {
      res.on('data', (c) => {
        body += c;
        if (body.includes('"n":3')) { req.destroy(); resolve(body); }
        else if (body.includes('"n":2')) api.publish('power', { n: 3 });
      });
    });
    req.on('error', reject);
  });
  assert.doesNotMatch(text, /"n":1/);
  assert.match(text, /id: 3\nevent: power/);
});

test('короткий токен — API выключен; чужой адрес не слушается', () => {
  for (const apiConfig of [{ host: '127.0.0.1', port: 0, token: 'short' }, { host: '0.0.0.0', port: 0, token: TOKEN }]) {
    const api = createApi({ config: { ...config(), api: apiConfig }, getState: sample, log: quiet });
    api.start();
    assert.equal(api.address(), null);
    api.stop();
  }
  assert.ok(allowedHost('100.64.0.1') && allowedHost('100.127.1.1'));
  assert.ok(!allowedHost('100.128.0.1') && !allowedHost('192.168.1.2') && !allowedHost('0.0.0.0'));
  assert.equal(tailscaleAddress({ eth0: [{ family: 'IPv4', address: '192.168.0.2' }], ts: [{ family: 'IPv4', address: '100.100.1.2' }] }), '100.100.1.2');
});

test('занятый порт не роняет бота', async (t) => {
  const busy = createServer();
  await new Promise((r) => busy.listen(0, '127.0.0.1', r));
  t.after(() => busy.close());
  const errors = [];
  const api = createApi({
    config: { ...config(), api: { host: '127.0.0.1', port: busy.address().port, token: TOKEN } },
    getState: sample, log: { log() {}, error: (...a) => errors.push(a.join(' ')) },
  });
  api.start();
  t.after(() => api.stop());
  await new Promise((r) => setTimeout(r, 50));
  assert.match(errors[0], /EADDRINUSE/);
});

test('мёртвые потоки не занимают места: новый вытесняет самый старый', async (t) => {
  const { port } = await start(t, sample(), { maxStreams: 2 });
  const open = () => new Promise((resolve, reject) => {
    const req = get({ host: '127.0.0.1', port, path: '/v1/events', agent: false, headers: { authorization: `Bearer ${TOKEN}` } }, (res) => {
      const closed = new Promise((done) => res.on('close', done));
      res.on('error', () => {});
      res.once('data', () => resolve({ req, res, closed }));
    });
    req.on('error', reject);
  });
  const first = await open(), second = await open(), third = await open();
  await first.closed;
  assert.equal(third.res.statusCode, 200);
  assert.equal(second.res.destroyed, false);
  second.req.destroy(); third.req.destroy();
});

test('ошибка сервера после запуска только пишется в журнал', async (t) => {
  const errors = [];
  const { api, port } = await start(t, sample(), { log: { log() {}, error: (m) => errors.push(m) } });
  api.server().emit('error', Object.assign(new Error('x'), { code: 'EMFILE' }));
  assert.deepEqual(errors, ['api: EMFILE']);
  assert.equal((await call(port, '/v1/status')).status, 200);
});

test('history: перерыв внутри увиденного отключения не отдаётся как «нет данных»', async (t) => {
  const state = sample(); // отключение идёт с 09:00
  state.gaps = [{ start: '2026-11-10T08:30:00.000Z', end: '2026-11-10T09:30:00.000Z' }];
  const { port } = await start(t, state);
  assert.deepEqual((await call(port, '/v1/history')).body.gaps, [{ start: '2026-11-10T08:30:00.000Z', end: '2026-11-10T09:00:00.000Z' }]);
});
