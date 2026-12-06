// Read-only API для Mac Utils: только GET, только адрес Tailscale, Bearer-токен.
// Наружу не уходят id чатов, имена, адрес, id устройств и тексты ошибок облака.
import { createServer } from 'node:http';
import { createHash, timingSafeEqual } from 'node:crypto';
import { networkInterfaces } from 'node:os';
import { DAY, dateIn, dayStart } from './time.mjs';
import { intervals } from './schedule.mjs';
import { HISTORY_DAYS, unseenGaps, upsFresh, view } from './engine.mjs';

const iso = (t) => new Date(t).toISOString();

export function statusPayload(state, config, now) {
  const v = view(state, config, now);
  const list = intervals(state.sched);
  const current = list.find((i) => i.start <= now && now < i.end);
  const upcoming = list.find((i) => i.start > now);
  let next = null;
  if (v.power === 'off' && state.outage?.plannedEnd > now) next = { type: 'on', at: iso(state.outage.plannedEnd), source: 'schedule' };
  else if (upcoming) next = { type: 'off', at: iso(upcoming.start), until: iso(upcoming.end), source: 'schedule' };
  const known = state.power === null ? null : { power: state.power ? 'on' : 'off', since: state.since };
  return {
    v: 1,
    now: iso(now),
    power: v.power,
    reason: v.reason,
    since: v.power === 'unknown' ? null : state.since,
    // По ДБЖ время точное до двух его опросов, по лампе — до двух проверок.
    sinceUncertaintySec: (upsFresh(state, now) || state.offByUps) && config.ups?.url ? config.ups.pollSec * 2 : config.pollSec * 2,
    source: upsFresh(state, now) ? 'ups' : state.bulbTrusted ? 'lamp' : 'router',
    confidence: upsFresh(state, now) || state.bulbTrusted ? 'high' : 'low',
    lastKnown: known,
    lastCheckAt: state.lastCheckAt,
    pollSec: config.pollSec,
    sensors: [
      ...(state.sensors ? [{ kind: 'lamp', online: state.sensors.lamp }] : []),
      ...(state.sensors && state.sensors.router !== null ? [{ kind: 'router', online: state.sensors.router }] : []),
      // Добавочно (v1): ДБЖ ПК — online: свежие данные; mode: ac / battery / unknown. Адреса ПК в ответе нет.
      ...(state.ups?.lastAt ? [{ kind: 'ups', online: upsFresh(state, now), mode: state.ups.mode,
        percent: state.ups.percent ?? null, minutesLeft: state.ups.minutesLeft ?? null }] : []),
    ],
    cloud: state.tapoDownSince ? 'error' : 'ok',
    scheduledNow: current ? { start: iso(current.start), end: iso(current.end) } : null,
    next,
    group: state.sched?.group ?? null,
    scheduleFetchedAt: state.sched?.fetchedAt ?? null,
  };
}

const STATUSES = { ScheduleApplies: 'applies', WaitingForSchedule: 'waiting', EmergencyShutdowns: 'emergency' };

export function schedulePayload(state, config, date) {
  const day = state.sched?.days[date];
  if (!day) return null;
  return {
    v: 1,
    date,
    dayStart: iso(dayStart(date, config.homeTz)),
    group: state.sched.group,
    status: STATUSES[day.status] ?? 'waiting',
    updatedOn: state.sched.updatedOn,
    fetchedAt: state.sched.fetchedAt,
    outages: day.status === 'ScheduleApplies' ? day.outages.map(([start, end]) => ({ start, end })) : [],
  };
}

/** Всё, что есть: дни и отключения, склеенные через полночь, — Mac режет их по своим суткам. */
export function scheduleOverview(state, config) {
  if (!state.sched) return null;
  return {
    v: 1,
    group: state.sched.group,
    updatedOn: state.sched.updatedOn,
    fetchedAt: state.sched.fetchedAt,
    days: Object.keys(state.sched.days).sort().map((date) => schedulePayload(state, config, date)),
    outages: intervals(state.sched).map((i) => ({ start: iso(i.start), end: iso(i.end) })),
  };
}

export function historyPayload(state, config, days, now) {
  // На сутки раньше: у Mac в другом поясе первый день начинается не тогда же, когда дома.
  const from = dayStart(dateIn(now - days * DAY, config.homeTz), config.homeTz);
  const inside = (x) => Date.parse(x.end) > from;
  return {
    v: 1,
    from: iso(from),
    trackingSince: state.trackingSince,
    outages: [
      ...state.history.filter(inside).map((h) => ({ start: h.start, end: h.end, kind: kind(h.scheduled) })),
      ...(state.outage ? [{ start: state.outage.start, end: null, kind: kind(state.outage.scheduled) }] : []),
    ],
    // Перерывы внутри увиденного отключения — не «нет данных».
    gaps: unseenGaps(state, now).map(([start, end]) => ({ start: iso(start), end: iso(end) })).filter(inside),
  };
}
const kind = (scheduled) => (scheduled === true ? 'scheduled' : scheduled === false ? 'unscheduled' : 'unknown');

/** Адрес Tailscale этой машины (100.64.0.0/10) или null. */
export function tailscaleAddress(interfaces = networkInterfaces()) {
  return Object.values(interfaces).flat().find((a) => a && a.family === 'IPv4' && isTailscale(a.address))?.address ?? null;
}
const isTailscale = (ip) => {
  const m = /^100\.(\d+)\.\d+\.\d+$/.exec(ip);
  return Boolean(m && m[1] >= 64 && m[1] <= 127) || ip.toLowerCase().startsWith('fd7a:115c:a1e0:');
};
export const allowedHost = (host) => isTailscale(host) || host === '127.0.0.1' || host === '::1';

const digest = (s) => createHash('sha256').update(s).digest();

export function createApi({ config, getState, now = Date.now, log = console, pingMs = 25000, retryMs = 30000, maxStreams = 5 }) {
  const { token, port } = config.api;
  const streams = new Set();
  const expected = digest(`Bearer ${token}`);
  let server = null, retry = null, ping = null, closed = false;

  function reply(req, res, status, body) {
    if (body === undefined) { res.writeHead(status, { 'Cache-Control': 'no-store' }); return res.end(); }
    const { now: _, ...stable } = body;
    const etag = `"${createHash('sha1').update(JSON.stringify(stable)).digest('hex')}"`;
    const headers = { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-cache', ETag: etag };
    if (status === 200 && req.headers['if-none-match'] === etag) { res.writeHead(304, headers); return res.end(); }
    res.writeHead(status, headers);
    res.end(JSON.stringify(body));
  }

  const frame = (e) => `id: ${e.id}\nevent: ${e.type}\ndata: ${JSON.stringify(e.data)}\n\n`;

  function stream(req, res) {
    // Уснувший Mac оставляет мёртвое соединение: место освобождает самый старый поток.
    while (streams.size >= maxStreams) {
      const oldest = streams.values().next().value;
      streams.delete(oldest);
      oldest.destroy();
    }
    req.socket.setKeepAlive(true, pingMs);
    res.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8', 'Cache-Control': 'no-store', Connection: 'keep-alive' });
    res.write(': hello\n\n');
    const last = Number(req.headers['last-event-id']);
    if (req.headers['last-event-id'] !== undefined && Number.isFinite(last)) {
      for (const e of getState().events) if (e.id > last) res.write(frame(e));
    }
    streams.add(res);
    res.on('close', () => streams.delete(res));
  }

  function handle(req, res) {
    const given = digest(req.headers.authorization ?? '');
    if (!timingSafeEqual(given, expected)) return reply(req, res, 401, { error: 'unauthorized' });
    if (req.method !== 'GET') return reply(req, res, 405, { error: 'method_not_allowed' });
    const url = new URL(req.url, 'http://localhost');
    const state = getState();
    if (url.pathname === '/v1/events') return stream(req, res);
    if (url.pathname === '/v1/status') {
      if (!state.lastCheckAt) return reply(req, res, 503, { error: 'starting' });
      return reply(req, res, 200, statusPayload(state, config, now()));
    }
    if (url.pathname === '/v1/schedule') {
      const date = url.searchParams.get('date');
      if (date !== null && !/^\d{4}-\d{2}-\d{2}$/.test(date)) return reply(req, res, 400, { error: 'bad_date' });
      const body = date === null ? scheduleOverview(state, config) : schedulePayload(state, config, date);
      return body ? reply(req, res, 200, body) : reply(req, res, 404, { error: 'no_schedule' });
    }
    if (url.pathname === '/v1/history') {
      const days = Number(url.searchParams.get('days') ?? 7);
      if (!Number.isInteger(days) || days < 1 || days > HISTORY_DAYS) return reply(req, res, 400, { error: 'bad_days' });
      return reply(req, res, 200, historyPayload(state, config, days, now()));
    }
    return reply(req, res, 404, { error: 'not_found' });
  }

  // Ошибка API не должна ронять бота; Tailscale после загрузки Pi может подняться позже — пробуем снова.
  function listen() {
    if (closed) return;
    const host = config.api.host === 'tailscale' ? tailscaleAddress() : config.api.host;
    const again = (why) => {
      log.error(`api: ${why}; повтор через ${Math.round(retryMs / 1000)} с`);
      retry = setTimeout(listen, retryMs);
      retry.unref?.();
    };
    if (!host) return again('адрес Tailscale не найден');
    if (!allowedHost(host)) return log.error('api: API_HOST не из Tailscale — API выключен');
    server = createServer((req, res) => {
      try { handle(req, res); } catch (e) {
        log.error('api:', e.message);
        if (!res.headersSent) res.writeHead(500);
        res.end();
      }
    });
    let listening = false;
    // Ошибка после запуска (например, EMFILE) только в журнал: без обработчика она уронила бы бота.
    server.on('error', (e) => {
      if (listening) return log.error(`api: ${e.code || e.message}`);
      server = null;
      again(e.code || e.message);
    });
    server.listen(port, host, () => { listening = true; log.log(`api: слушаю порт ${server.address().port}`); });
  }

  return {
    start() {
      if (token.length < 32) { log.log('api: нет API_TOKEN (от 32 знаков) — API выключен'); return; }
      listen();
      ping = setInterval(() => { for (const res of streams) res.write(': ping\n\n'); }, pingMs);
      ping.unref?.();
    },
    /** Событие для подписчиков; запоминается, чтобы отдать пропущенное по Last-Event-ID. */
    publish(type, data) {
      const state = getState();
      const e = { id: ++state.eventSeq, type, data };
      state.events = [...state.events, e].slice(-50);
      for (const res of streams) res.write(frame(e));
    },
    address: () => server?.address() ?? null,
    server: () => server,
    stop() {
      closed = true;
      clearTimeout(retry);
      clearInterval(ping);
      for (const res of streams) res.end();
      streams.clear();
      server?.close();
    },
  };
}
