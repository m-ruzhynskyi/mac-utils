// Стрелка и рамка зрителя: обычная линия протокола (`stroke`), одинаковая у страницы и Mac (ShareShapeTests — те же числа).
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const html = fs.readFileSync(`${__dirname}/../src/index.html`, 'utf8');
const block = html.slice(html.indexOf('// <shapes>'), html.indexOf('// </shapes>'));
const shapePoints = vm.runInNewContext(`${block}; shapePoints`);
const round = (points) => JSON.parse(JSON.stringify(points)).map((p) => p.map((v) => Math.round(v * 1e4) / 1e4));

test('рамка — замкнутая ломаная из пяти точек', () => {
  assert.deepEqual(round(shapePoints('rect', [0.1, 0.2], [0.5, 0.6], 1600, 900)), [[0.1, 0.2], [0.5, 0.2], [0.5, 0.6], [0.1, 0.6], [0.1, 0.2]]);
});

test('стрелка: наконечник 2,5 % длинной стороны, на широком кадре не сплюснут', () => {
  const p = round(shapePoints('arrow', [0.2, 0.5], [0.6, 0.5], 1600, 900));
  assert.deepEqual(p, [[0.2, 0.5], [0.6, 0.5], [0.5781, 0.4787], [0.6, 0.5], [0.5781, 0.5213]]);
  const px = ([x, y]) => [x * 1600, y * 900];
  const side = (a, b) => Math.hypot(px(a)[0] - px(b)[0], px(a)[1] - px(b)[1]);
  assert.ok(Math.abs(side(p[1], p[2]) - 40) < 0.5);
});

test('клик без движения — ничего; у края кадра точки не выходят за 0…1', () => {
  assert.equal(shapePoints('arrow', [0.5, 0.5], [0.5, 0.5], 1600, 900).length, 0);
  for (const [x, y] of shapePoints('arrow', [0.5, 0.02], [0, 0], 1600, 900)) assert.ok(x >= 0 && x <= 1 && y >= 0 && y <= 1);
});

test('инструменты: смотреть, указать, перо, стрелка, рамка — с подписями', () => {
  assert.deepEqual([...html.matchAll(/data-tool="(\w+)"/g)].map((m) => m[1]), ['off', 'ping', 'draw', 'arrow', 'rect']);
});
