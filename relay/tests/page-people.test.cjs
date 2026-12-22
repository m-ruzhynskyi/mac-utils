// Уведомление о начале трансляции в приложении для Windows: что страница отдаёт приложению и что делает по его сообщению.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync(`${__dirname}/../src/index.html`, 'utf8');
const block = html.slice(html.indexOf('// <people>'), html.indexOf('// </people>'));

function page(mu, list = []) {
  const calls = { watched: [], rendered: 0 }, code = { value: '' };
  const world = { window: { mu }, watching: true, watchingId: '1234567890', history: () => list, display: (id) => id, $: () => code, watch: () => calls.watched.push(code.value), renderHistory: () => { calls.rendered++; } };
  return { calls, ...vm.runInNewContext(`${block}; ({ initPeople, tellLive, muted: () => [...mutedPeople] })`, world) };
}

test('приложению уходят только ID, подпись и время последнего просмотра', () => {
  const sent = [];
  const p = page({ people: (l) => sent.push(JSON.parse(JSON.stringify(l))), onPeople() {} },
    [{ id: '1234567890', name: 'Mac', label: 'Саша', last: 5, hostKey: 'ключ' }, { id: '12', name: 'кривой' }, { id: '0987654321', last: 1 }]);
  p.initPeople();
  assert.deepEqual(sent, [[{ id: '1234567890', name: 'Саша', last: 5 }, { id: '0987654321', name: '0987654321', last: 1 }]]);
});

test('«Смотреть» в уведомлении подключает; «Больше не сообщать» видно в истории; чужой вид сообщения не действует', () => {
  let send;
  const p = page({ people() {}, onPeople: (cb) => { send = cb; } });
  p.initPeople();
  send({ watch: '1234567890' }); send({ watch: '1; alert' }); send(null);
  assert.deepEqual(p.calls.watched, ['1234567890']);
  send({ muted: ['1234567890'] });
  assert.deepEqual([...p.muted()], ['1234567890']);
  assert.equal(p.calls.rendered, 1);
});

test('опрос: приложению — кто в эфире и кого уже смотрим', () => {
  const sent = [];
  page({ peopleLive: (m) => sent.push(JSON.parse(JSON.stringify(m))) }).tellLive(['0987654321']);
  assert.deepEqual(sent, [{ live: ['0987654321'], watching: '1234567890' }]);
});

test('браузер и старое приложение: ничего не вызывается', () => {
  page(undefined).initPeople();
  page({}).initPeople();
  page(undefined).tellLive([]);
});
