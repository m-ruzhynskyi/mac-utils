// Конец просмотра и трансляции на странице: закончили сами, связь пропала, «Подключиться снова», остановка у ведущего.
// Из index.html берутся куски «Смотреть … onAccepted» и «reconnectHost … stopHost»; DOM, сокет и часы подменены.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync(`${__dirname}/../src/index.html`, 'utf8');
const cut = (from, to) => {
  const a = html.indexOf(from), b = html.indexOf(to, a);
  assert.ok(a > 0 && b > a, `кусок «${from}» на месте`);
  return html.slice(a, b);
};
const ID = '2222222222';
const flush = async () => { for (let i = 0; i < 20; i++) await Promise.resolve(); };

function element() {
  const classes = new Set(), attrs = {};
  const el = {
    style: { display: 'none' }, children: [], text: '', attrs,
    classList: { add: (c) => classes.add(c), remove: (c) => classes.delete(c), toggle: (c, on) => (on ? classes.add(c) : classes.delete(c)), contains: (c) => classes.has(c) },
    appendChild(child) { el.children.push(child); return child; },
    getAttribute: (k) => attrs[k] ?? null, removeAttribute: (k) => { delete attrs[k]; },
    set textContent(v) { el.text = String(v); if (!v) el.children = []; }, get textContent() { return el.text; },
    set innerHTML(v) { el.text = String(v); el.children = []; }, get innerHTML() { return el.text; },
    set src(v) { attrs.src = v; }, get src() { return attrs.src; },
  };
  return el;
}

function page({ mu = {}, live = async (ids) => Object.fromEntries(ids.map((id) => [id, false])), entry = null } = {}) {
  const nodes = new Map(), sockets = [], timers = [], events = [], pagehide = [], calls = { shares: 0, limitAsked: 0 };
  const $ = (id) => { if (!nodes.has(id)) nodes.set(id, element()); return nodes.get(id); };
  $('code').value = ID;
  class WebSocket {
    constructor(url) { this.url = url; this.readyState = 0; this.sent = []; sockets.push(this); }
    send(data) { this.sent.push(data); }
    close(code) { this.closed = code; }
  }
  const context = vm.createContext({
    $, WebSocket, URL: { createObjectURL: () => 'blob:1', revokeObjectURL() {} }, Blob: class {},
    document: { createElement: () => element() }, performance: { now: () => 0 },
    window: { mu: { ...mu, shareEvent: mu === null ? undefined : (e) => events.push({ ...e }) }, addEventListener: (type, fn) => { if (type === 'pagehide') pagehide.push(fn); } },
    setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; }, clearTimeout: (n) => { if (timers[n - 1]) timers[n - 1].fn = null; },
    fetchLive: live, history: () => (entry ? [entry] : []), digits: (v) => (/^\d{10}$/.test(v) ? v : ''), display: (id) => id,
    esc: (v) => v, authParam: () => '', getMyName: () => 'Я', wsBase: 'ws://x', pageKeySupported: () => true, retryPageKey: async () => false,
    AUTH_ERRORS: {}, CLOSE_CODES: { 4403: 'id-claimed', 4408: 'auth-timeout', 4429: 'rate-limited' }, authText: (c, m) => m || `ошибка ${c}`, VIDEO_MODES: [], VIEW_ACK_EVERY: 30,
    jpegIsBridge: () => true, visited() {}, renderMonitors() {}, resetMonitors() {}, onViewerDisplays() {}, setMarksOff() {}, onSwitchResult() {}, addMark() {},
    gameReceive() {}, viewGameSend() {}, gamePeerGone() {}, viewerChallenge() {}, playPCM() {}, playH264() {}, viewStatsFlush() {}, closeDecoder() {},
    renderSwitchButton() {}, showRequest() {}, tellBar() {}, hostAttempt: 0, announceDisplays() {}, hostClosed() {},
    share: () => { calls.shares++; },
    openHost: async () => context.hostUp,
    hostUp: false,
    dailyLimitReached: async () => { calls.limitAsked++; return context.limit; }, dailyLimitText: () => 'ЛИМИТ', limit: false,
  });
  vm.runInContext(`
    let myId = '1111111111', pageKeyReady = Promise.resolve(), pageKey = {}, watchingId = null, viewSocket = null, watching = false, hostName = '';
    let viewHostKey = null, viewError = null, viewRid = null, viewMyPub = null, lastUrl = null, latestFrame = null, waitKey = false, viewFreezeAt = null, viewStale = false;
    let capture = null, hostSocket = null, audience = [], hostVideoMode = '', liveViewers = [];
    const hostMarks = [], hostMonitors = {}, requests = [], game = {};
    const hostSigDecision = () => 'accept';
    ${cut('function status(text)', '\nfunction ')}
    ${cut('function fillCard(', '\n}\n')}\n}
    ${cut('function statusCard(', '\n}\n')}\n}
    ${cut('// ---- Смотреть ----', '// <host-sig>')}
    ${cut('let viewKind = "", viewHostVideo', 'function playPCM')}
    ${cut('// Связь оборвалась — захват не останавливаем', '$("watch").onclick = watch;')}
    this.setCapture = () => { capture = { timer: { cancel() {} }, stream: { getTracks: () => [] } }; hostSocket = new WebSocket('host'); return hostSocket; };
    this.reconnectHost = reconnectHost; this.watch = watch; this.stopHost = stopHost; this.hostStopped = hostStopped; this.passing = passing; this.status = status;
    this.get = () => ({ watching, viewSocket, capture });
  `.replace(cut('function setViewVideo(', '\nfunction stopWatch'), 'function setViewVideo(kind, host) { viewKind = kind; viewHostVideo = host; }\n'), context);
  const socket = () => sockets.at(-1);
  const say = (m) => socket().onmessage({ data: JSON.stringify(m) });
  const box = $('status');
  return {
    $, context, sockets, timers, events, pagehide, calls, socket, say,
    title: () => box.children[0]?.text ?? box.text,
    lines: () => box.children.filter((c) => c.className === 'muted').map((c) => c.text),
    buttons: () => (box.children.find((c) => c.className === 'row')?.children ?? []).map((b) => b.text),
    press: (label) => box.children.find((c) => c.className === 'row').children.find((b) => b.text === label).onclick(),
    frozen: () => $('stage').classList.contains('frozen'),
    async start() {
      await context.watch(); socket().onopen(); say({ type: 'waiting' }); say({ type: 'accepted', name: 'Саша' }); await flush();
      socket().onmessage({ data: new Uint8Array([1, 2]).buffer });
    },
    async drop(code = 1006) { socket().onclose({ code }); await flush(); },
    async nextTimer() { const t = timers.findLast((x) => x.fn); const fn = t.fn; t.fn = null; await fn(); await flush(); return t.ms; },
  };
}

test('ведущий закончил: короткое сообщение без картинки, приложение закроет окно, повторов нет', async () => {
  const p = page(); await p.start();
  p.say({ type: 'ended' });
  assert.equal(p.title(), 'Трансляция закончилась');
  assert.deepEqual(p.lines(), ['Саша больше не показывает экран.']);
  assert.deepEqual(p.buttons(), ['Закрыть']);
  assert.equal(p.$('screen').getAttribute('src'), null, 'кадра не осталось');
  assert.equal(p.frozen(), false);
  assert.deepEqual(p.events, [{ kind: 'finished', name: 'Саша', hosting: false }]);
  assert.equal(p.timers.filter((t) => t.fn).length, 0);
});

test('связь у ведущего пропала и не вернулась: последний кадр, причина, «Подключиться снова» в том же окне', async () => {
  const p = page(); await p.start();
  p.say({ type: 'reconnecting' });
  assert.equal(p.title(), 'Саша: пропала связь');
  assert.ok(p.frozen());
  p.say({ type: 'ended' });
  assert.equal(p.title(), 'Связь оборвалась');
  assert.deepEqual(p.lines(), ['Саша: связь пропала и не вернулась за 45 секунд.', 'На экране последний кадр.']);
  assert.deepEqual(p.buttons(), ['Подключиться снова', 'Закрыть']);
  assert.ok(p.$('screen').getAttribute('src'), 'кадр на месте');
  assert.equal(p.events[0].kind, 'lost');
  p.press('Подключиться снова');
  assert.equal(p.sockets.length, 2, 'одна новая попытка');
  assert.ok(p.socket().url.includes(ID));
  p.socket().onopen(); p.say({ type: 'accepted', name: 'Саша' }); await flush();
  assert.ok(p.frozen(), 'до нового кадра — притушен');
  p.socket().onmessage({ data: new Uint8Array([1, 2]).buffer });
  assert.equal(p.$('status').style.display, 'none');
  assert.equal(p.frozen(), false);
});

test('ведущий вернулся, потом закончил сам: это обычный конец, а не обрыв', async () => {
  const p = page(); await p.start();
  p.say({ type: 'reconnecting' }); p.say({ type: 'resumed' });
  assert.equal(p.frozen(), false);
  p.say({ type: 'ended' });
  assert.equal(p.title(), 'Трансляция закончилась');
});

test('обрыв у зрителя: попытки со счётом, затем причина по /status', async () => {
  for (const [live, title] of [
    [async (ids) => ({ [ids[0]]: false }), 'Сейчас экран не показывают'],
    [async () => { throw new Error('offline'); }, 'Нет связи с сервером'],
    [async (ids) => ({ [ids[0]]: true }), 'Не удалось подключиться'],
    [async () => ({ error: 'rate-limited' }), 'Не удалось подключиться'],
  ]) {
    const p = page({ live }); await p.start();
    const pauses = [];
    await p.drop();
    for (let i = 1; i <= 7; i++) {
      assert.equal(p.title(), 'Связь прервалась');
      assert.equal(p.lines()[0], `Подключаюсь снова, попытка ${i} из 7.`);
      pauses.push(await p.nextTimer()); await p.drop();
    }
    assert.deepEqual(pauses, [1, 2, 4, 8, 15, 15, 15].map((s) => s * 1000));
    assert.equal(p.title(), title);
    assert.deepEqual(p.buttons(), ['Подключиться снова', 'Закрыть']);
    assert.equal(p.sockets.length, 8);
  }
});

test('«Закрыть» во время попыток прекращает их', async () => {
  const p = page(); await p.start(); await p.drop();
  p.press('Закрыть');
  assert.equal(p.timers.filter((t) => t.fn).length, 0);
  assert.equal(p.$('status').style.display, 'none');
  assert.equal(p.$('screen').getAttribute('src'), null);
});

test('отказ и первое неудачное подключение: без повторов; уведомления нет — смотреть ещё не начали', async () => {
  const p = page(); await p.context.watch(); p.socket().onopen(); p.say({ type: 'waiting' });
  assert.equal(p.title(), 'Ждём ответа');
  assert.deepEqual(p.buttons(), ['Отменить запрос']);
  p.say({ type: 'declined' });
  assert.equal(p.title(), 'Вам не разрешили смотреть');
  assert.deepEqual(p.buttons(), ['Попросить ещё раз', 'Закрыть']);
  assert.deepEqual(p.events, []);
  const q = page(); await q.context.watch(); await q.drop();
  assert.equal(q.title(), 'Сейчас экран не показывают');
  assert.equal(q.sockets.length, 1);
});

test('«Попросить ещё раз» сразу после отказа: relay держит паузу (4429) — карточка с причиной и кнопкой', async () => {
  const p = page(); await p.context.watch(); p.socket().onopen(); p.say({ type: 'declined' });
  p.press('Попросить ещё раз');
  p.socket().onopen(); await p.drop(4429);
  assert.equal(p.title(), 'Не удалось подключиться');
  assert.deepEqual(p.lines(), ['ошибка rate-limited']);
  assert.deepEqual(p.buttons(), ['Подключиться снова', 'Закрыть']);
  p.press('Подключиться снова');
  assert.equal(p.sockets.length, 3, 'кнопка работает: сокет обнулён');
});

test('коды 4xxx во время повторов: кадр остаётся притушенным; ключ и ID новой попыткой не исправить', async () => {
  for (const [code, buttons] of [[4429, ['Подключиться снова', 'Закрыть']], [4408, ['Подключиться снова', 'Закрыть']], [4403, ['Закрыть']]]) {
    const p = page(); await p.start(); await p.drop(); await p.nextTimer();
    p.say({ type: 'error', message: '<b>причина</b>' }); await p.drop(code);
    assert.deepEqual(p.lines(), ['<b>причина</b>', 'На экране последний кадр.'], 'текстом');
    assert.deepEqual(p.buttons(), buttons);
    assert.ok(p.frozen());
    assert.equal(p.events.at(-1).kind, code === 4403 ? 'refused' : 'failed');
    assert.equal(p.context.get().viewSocket, null);
  }
});

test('«Закрыть», пока выясняется причина: карточка не возвращается', async () => {
  let answer; const p = page({ live: () => new Promise((r) => { answer = r; }) });
  await p.start(); await p.drop();
  for (let i = 0; i < 6; i++) { await p.nextTimer(); await p.drop(); }
  const last = p.timers.findLast((t) => t.fn); last.fn(); await p.drop();
  p.press('Закрыть'); answer({ [ID]: false }); await flush();
  assert.equal(p.$('status').style.display, 'none');
});

test('имя ведущего — текстом (подпись из истории важнее), разметка из него не выполняется', async () => {
  const p = page({ entry: { id: ID, name: 'Mac', label: '<img src=x>' } }); await p.start();
  p.say({ type: 'ended' });
  assert.equal(p.lines()[0], '<img src=x> больше не показывает экран.');
  assert.equal(p.$('status').children[1].children.length, 0);
});

test('старое приложение без shareEvent: страница работает как обычно', async () => {
  const p = page(); p.context.window.mu = { version: '1' }; await p.start();
  p.say({ type: 'ended' });
  assert.equal(p.title(), 'Трансляция закончилась');
});

test('ведущий: 7 попыток (44 с), затем остановка с причиной и «Начать снова»', async () => {
  const p = page(); p.context.setCapture();
  const done = p.context.reconnectHost('1111111111'); await flush();
  const pauses = [];
  for (let i = 1; i <= 7; i++) {
    assert.equal(p.$('liveText').text, `Нет связи. Пробую снова, ${i} из 7`);
    pauses.push(await p.nextTimer());
  }
  await done;
  assert.equal(pauses.reduce((a, b) => a + b, 0), 44_000);
  assert.equal(p.context.get().capture, null, 'захват остановлен');
  assert.equal(p.title(), 'Трансляция остановилась');
  assert.deepEqual(p.lines(), ['Связь с сервером прервалась.', 'Зрители ваш экран больше не видят.']);
  assert.equal(p.events.at(-1).kind, 'host-stopped');
  p.press('Начать снова');
  assert.equal(p.calls.shares, 1);
});

test('ведущий закрыл окно посреди эфира: сокет закрыт кодом 1000 — зрители узнают сразу', () => {
  const p = page(); const socket = p.context.setCapture();
  p.pagehide.forEach((fn) => fn());
  assert.equal(socket.closed, 1000);
});

test('трансляция остановилась, пока смотрят чужую: её картинку сообщение не закрывает', async () => {
  const p = page(); await p.start(); p.context.setCapture();
  p.context.hostStopped('Связь с сервером прервалась.');
  assert.equal(p.$('status').style.display, 'none');
  assert.equal(p.context.get().watching, true);
  const note = p.$('hostNote');
  assert.equal(note.style.display, 'block', 'причина — в углу');
  assert.deepEqual(note.children.slice(0, 2).map((c) => c.text), ['Трансляция остановилась', 'Связь с сервером прервалась.']);
  note.children.at(-1).children.find((b) => b.text === 'Закрыть').onclick();
  assert.equal(note.style.display, 'none');
  assert.equal(p.context.get().watching, true);
});

test('итог своего действия гаснет сам и по клику; следующее сообщение старый срок не трогает', () => {
  const p = page(), box = p.$('status');
  const stop = () => { p.context.setCapture(); p.context.stopHost('Трансляция остановлена', p.context.passing); return p.timers.at(-1); };

  let timer = stop();
  assert.deepEqual([box.text, box.style.display, timer.ms], ['Трансляция остановлена', '', 5000]);
  timer.fn();
  assert.deepEqual([box.text, box.style.display, box.onclick], ['', 'none', null]);

  timer = stop(); box.onclick();
  assert.equal(box.style.display, 'none');
  assert.equal(timer.fn, null, 'клик снял таймер');

  timer = stop(); p.context.status('Подключаюсь…');
  assert.equal(timer.fn, null, 'новое сообщение не погаснет по чужому сроку');
  assert.deepEqual([box.text, box.style.display, box.onclick, box.classList.contains('passing')], ['Подключаюсь…', '', null, false]);
});

test('ошибка и остановка не по своей воле ждут человека', () => {
  const p = page(), box = p.$('status');
  p.context.setCapture(); p.context.stopHost('Нет ключа');
  assert.deepEqual([box.style.display, box.onclick, p.timers.filter((t) => t.fn).length], ['', null, 0]);
  p.context.setCapture(); p.context.hostStopped('Связь с сервером прервалась.');
  assert.deepEqual([box.style.display, box.onclick, p.timers.filter((t) => t.fn).length], ['', null, 0]);
});

test('кнопки «Завершить», «Отключиться» и отмена выбора показывают гаснущий итог', () => {
  for (const code of ['$("stop").onclick = () => stopHost("Трансляция остановлена", passing);', 'stopWatch(); passing("Вы отключились от трансляции");',
    'return passing("Трансляция отменена");']) assert.ok(html.includes(code), code);
});

test('дневной лимит сервера: зритель после обрыва видит причину сразу, без семи попыток', async () => {
  const p = page(); await p.start(); p.context.limit = true;
  await p.drop(); await p.nextTimer();
  assert.equal(p.title(), 'Сервер трансляций недоступен');
  assert.equal(p.lines()[0], 'ЛИМИТ');
  assert.deepEqual(p.buttons(), ['Подключиться снова', 'Закрыть']);
  assert.equal(p.sockets.length, 1, 'новых подключений не было');
  assert.equal(p.timers.filter((t) => t.fn).length, 0, 'и не будет');
  assert.equal(p.calls.limitAsked, 1);
});

test('подключиться не вышло: лимит и сбой сервера называются по-своему, а не «нет связи»', async () => {
  for (const [error, line] of [['daily-limit', 'ЛИМИТ'], ['server', 'Он временно не работает. Попробуйте позже.']]) {
    const asked = [];
    const p = page({ live: async (ids, fresh) => { asked.push(fresh); throw new Error(error); } });
    await p.context.watch(); await p.drop();
    assert.equal(p.title(), 'Сервер трансляций недоступен');
    assert.equal(p.lines()[0], line);
    assert.deepEqual(asked, [true], 'один вопрос, мимо памяти сервера');
  }
});

test('дневной лимит сервера: ведущий останавливается после первой попытки с причиной', async () => {
  const p = page(); p.context.setCapture(); p.context.limit = true;
  const done = p.context.reconnectHost('1111111111'); await flush();
  await p.nextTimer(); await done;
  assert.equal(p.context.get().capture, null);
  assert.deepEqual(p.lines(), ['ЛИМИТ', 'Зрители ваш экран больше не видят.']);
  assert.equal(p.calls.limitAsked, 1);
});
