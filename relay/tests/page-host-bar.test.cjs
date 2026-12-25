// Плашка ведущего в MU Station: что страница ей сообщает и что делает по её кнопкам.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync(`${__dirname}/../src/index.html`, 'utf8');
const block = html.slice(html.indexOf('// <host-bar>'), html.indexOf('// </host-bar>'));

function page({ live = true, switches = true } = {}) {
  const states = [], calls = [];
  let command;
  const world = {
    myId: '4829173056',
    window: { mu: { barState: (s) => states.push(JSON.parse(JSON.stringify(s))), onBarCommand: (cb) => { command = cb; }, setMuted: (m) => calls.push(['muted', [...m]]) } },
    capture: live ? {} : null, liveViewers: [{ name: 'Саша', id: '1' }], requests: [{}], useHelperAudio: true, hostMonitors: { switching: false, note: 'x' },
    store: { get: (_k, d) => d, set: (k, v) => calls.push([k, [...v]]) }, canSwitchMonitors: () => true, $: () => ({ style: {} }), showMutePanel() {},
    passing() {}, stopHost: (m, show) => calls.push(['stop', m, show === world.passing]), switchCapture: async (n) => { calls.push(['switch', n]); return switches; }, announceDisplays: async () => {}, renderLiveText() {}, Date, Number, String,
  };
  const tellBar = vm.runInNewContext(`${block}; tellBar`, world);
  return { states, calls, tellBar, command: (c) => command(c) };
}

test('состояние эфира: зрители, запросы, звук; без эфира — молчим', () => {
  const p = page(); p.tellBar();
  assert.deepEqual(p.states, [{ id: '4829173056', viewers: ['Саша'], requests: 1, attempt: 0, attempts: 7, sound: true, muted: [], monitors: true }]);
  const off = page({ live: false }); off.tellBar(); off.command({ type: 'stop' });
  assert.deepEqual([off.states, off.calls], [[], []]);
});

test('кнопки: завершить, звук программ, экран; неудачное переключение — switched: 0', async () => {
  const p = page();
  await p.command({ type: 'stop' });
  await p.command({ type: 'mute', muted: ['a.exe'] });
  await p.command({ type: 'monitor', n: 2 });
  assert.deepEqual(p.calls, [['stop', 'Трансляция остановлена', true], ['mu-muted-apps', ['a.exe']], ['muted', ['a.exe']], ['switch', 2]]);
  assert.equal(p.states.at(-1).switched, 2);
  const bad = page({ switches: false }); await bad.command({ type: 'monitor', n: 2 });
  assert.equal(bad.states.at(-1).switched, 0);
  await bad.command({ type: 'monitor', n: 'x' }); await bad.command(null);
  assert.equal(bad.states.length, 1);
});
