import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { loadState, saveState } from '../lib/state.mjs';

function dir(t) {
  const d = mkdtempSync(join(tmpdir(), 'power-bot-'));
  t.after(() => rmSync(d, { recursive: true, force: true }));
  return d;
}
const load = (file) => loadState(file, { adminId: '1', now: 1000 });

test('первый запуск — пустое состояние без предупреждений', (t) => {
  const { state, problem } = load(join(dir(t), 'state.json'));
  assert.equal(state.power, null);
  assert.equal(problem, null);
});

test('запись через временный файл, прошлая версия — в .bak, права 600', (t) => {
  const d = dir(t), file = join(d, 'state.json');
  saveState(file, { power: true });
  saveState(file, { power: false });
  assert.equal(JSON.parse(readFileSync(file)).power, false);
  assert.equal(JSON.parse(readFileSync(`${file}.bak`)).power, true);
  assert.equal(statSync(file).mode & 0o777, 0o600);
  assert.ok(!readdirSync(d).includes('state.json.tmp'));
});

test('порченый файл не затирается: берётся копия, порченый сохраняется', (t) => {
  const d = dir(t), file = join(d, 'state.json');
  saveState(file, { power: true, history: [{ start: 'a', end: 'b' }] });
  saveState(file, { power: true, history: [{ start: 'a', end: 'b' }] });
  writeFileSync(file, '{"power": tr');
  const { state, problem } = load(file);
  assert.equal(state.history.length, 1);
  assert.match(problem, /копия/);
  assert.equal(readFileSync(join(d, 'state.json.corrupt-1000'), 'utf8'), '{"power": tr');
});

test('порчены оба файла — пустое состояние, оба сохранены', (t) => {
  const d = dir(t), file = join(d, 'state.json');
  writeFileSync(file, 'x');
  writeFileSync(`${file}.bak`, 'y');
  const { state, problem } = load(file);
  assert.equal(state.power, null);
  assert.match(problem, /с пустого/);
  assert.equal(readdirSync(d).filter((f) => f.includes('corrupt')).length, 2);
});

test('прежний формат переносится', (t) => {
  const file = join(dir(t), 'state.json');
  writeFileSync(file, JSON.stringify({
    power: false, since: 's', bulbTrusted: true, bulbOfflineSince: 'o', morningSent: '2026-01-01',
    panelId: 7, sent: [{ id: 3, at: 'a' }], users: [{ id: '2', tz: 'UTC', name: 'x' }],
  }));
  const { state } = load(file);
  assert.equal(state.bulbOfflineSince, 'o');
  assert.deepEqual(state.morning, { '*': '2026-01-01' });
  assert.equal(state.panels['1'].id, 7);
  assert.equal(state.sent[0].chat, '1');
  assert.equal(state.users.length, 1);
  assert.deepEqual(state.gaps, []);
});

test('кандидат переживает короткий перезапуск, но не долгий простой', (t) => {
  const file = join(dir(t), 'state.json');
  saveState(file, { pending: { value: false, count: 1, firstAt: 'x' }, lastCheckAt: new Date(1000).toISOString() });
  const at = (now) => loadState(file, { adminId: '1', now, staleMs: 180000 }).state.pending;
  assert.equal(at(1000 + 180000).count, 1);
  assert.equal(at(1000 + 180001), null);
});
