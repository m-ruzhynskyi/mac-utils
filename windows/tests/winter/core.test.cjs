"use strict";
// JS-ядро «Зимы» против общих векторов: fixtures/winter-vectors.json посчитан Swift-ядром Mac (MUWinter, ветка feature/winter)
// программой fixtures/make-vectors.swift. Числа должны совпадать — одинаковое зерно даёт одинаковые сугробы и снег.
const test = require("node:test");
const assert = require("node:assert/strict");
const V = require("./fixtures/winter-vectors.json");
const { WinterRandom } = require("../../winter/core/random");
const { WinterConstants } = require("../../winter/core/constants");
const { Drift, visibleSpans, span } = require("../../winter/core/drift");
const { windAt, SnowField, ShedField } = require("../../winter/core/snow");
const { Garland } = require("../../winter/core/garland");
const S = require("../../winter/core/settings");

const near = (a, b, eps = 2e-6, msg) => assert.ok(Math.abs(a - b) <= eps, `${msg || ""} ${a} ≠ ${b}`);
const nearAll = (a, b, eps, msg) => { assert.equal(a.length, b.length, msg); a.forEach((x, i) => near(x, b[i], eps, `${msg}[${i}]`)); };

test("константы совпадают с Mac", () => {
  for (const [k, v] of Object.entries(V.constants)) assert.deepEqual(WinterConstants[k], v, k);
  assert.deepEqual(Object.keys(WinterConstants).sort(), Object.keys(V.constants).sort());
});

test("ГПСЧ как в макете и на Mac", () => {
  const r = new WinterRandom(42);
  V.prng42.forEach((x) => assert.equal(r.next(), x));
  const z = new WinterRandom(0);
  V.prng0.forEach((x) => assert.equal(z.next(), x));
});

test("сугробы: высота, низ шапки, пик", () => {
  for (const d of V.drifts) {
    const dr = new Drift({ kind: d.kind, seed: d.seed, left: d.left, width: d.width, edgeY: d.edgeY, fill: d.fill, dip: d.dip ? span(d.dip[0], d.dip[1]) : null });
    nearAll(d.xs.map((x) => dr.height(x)), d.height, 2e-6, `${d.kind}/${d.seed} height`);
    nearAll(d.xs.map((x) => dr.bottom(x)), d.bottom, 2e-6, `${d.kind}/${d.seed} bottom`);
    near(dr.peak, d.peak, 2e-6, "peak");
  }
});

test("видимые куски кромки", () => {
  const occ = [[200, 250, 100, 200], [650, 100, 300, 150], [400, 280, 10, 10], [500, 400, 100, 100]].map(([x, y, w, h]) => ({ x, y, w, h }));
  const got = visibleSpans(span(100, 700), 300, occ, span(0, 690), 12).map((s) => [s.a, s.b]);
  assert.deepEqual(got, V.visible);
});

test("ветер", () => {
  const out = [];
  for (const [wind, k] of [["gusts", 3], ["left", 5], ["right", 1]]) {
    const s = { ...S.defaultWinterSettings(), wind, windStrength: k };
    for (const t of [0, 1.7, 13.2, 40.5]) { const w = windAt(t, s, false); out.push([w.speed, w.gust]); }
  }
  out.forEach((w, i) => { near(w[0], V.wind[i][0], 2e-6, "speed"); near(w[1], V.wind[i][1], 2e-6, "gust"); });
  const c = windAt(3, { ...S.defaultWinterSettings(), wind: "left" }, true);
  assert.deepEqual([c.speed, c.gust], V.windCalmLeft);
});

test("снег: число снежинок, общий предел, детерминированный шаг", () => {
  assert.deepEqual([1, 3, 5].map((d) => SnowField.target(1920, 1080, { ...S.defaultWinterSettings(), density: d })), V.snowTarget);
  assert.equal(SnowField.target(1920, 1080, { ...S.defaultWinterSettings(), performance: "eco" }), V.snowTargetEco);
  assert.deepEqual(SnowField.budget([995, 700, 300]), V.budget);
  const s = S.defaultWinterSettings();
  const sf = new SnowField(800, 600, 5);
  sf.setCount(40, s);
  for (let i = 0; i < 120; i++) sf.step(1 / 60, i / 60, windAt(i / 60, s, false), s, false);
  sf.flakes.slice(0, 12).forEach((f, i) => {
    const [x, y, layer, r] = V.snowAfter2s[i];
    near(f.x, x, 1e-5, "x"); near(f.y, y, 1e-5, "y"); assert.equal(f.layer, layer); near(f.radius, r, 1e-6, "r");
  });
});

test("гирлянда: дуги, огоньки, режимы", () => {
  const s = S.defaultWinterSettings();
  const g = new Garland(1440, 24, s, false);
  assert.equal(g.spans, V.garlandSpans);
  g.bulbs(2.5, 0.3).slice(0, 9).forEach((b, i) => {
    const [x, y, color, kind] = V.garlandBulbs[i];
    near(b.x, x); near(b.y, y); assert.equal(b.color, color); assert.equal(["bulb", "star", "tree"][kind], b.kind);
  });
  V.garlandModes.forEach((m, i) => {
    const gm = new Garland(1440, 24, { ...s, garlandMode: m }, false), b = gm.bulbs();
    nearAll([0, 4, 7].map((j) => gm.level(b[j], 3.3)), V.garlandLevels[i], 2e-6, m);
  });
  const gc = new Garland(1440, 24, { ...s, garlandMode: "chase" }, true);
  assert.equal(gc.mode, V.garlandCalm[0]);
  assert.equal(gc.bulbs(3, 1)[2].y === gc.bulbs()[2].y ? "still" : "moves", V.garlandCalm[1]);
  assert.equal(g.bottom, V.garlandBottom);
});

test("осыпание", () => {
  const sh = new ShedField(5);
  sh.burst(new Drift({ kind: "window", seed: 3, left: 100, width: 300, edgeY: 200, fill: 1 }), 0.4);
  const n0 = sh.parts.length;
  for (let i = 0; i < 30; i++) sh.step(1 / 30, 20, () => 260);
  near(n0, V.shed[0], 0); near(sh.parts.length, V.shed[1], 0);
  near(sh.parts[0].x, V.shed[2], 1e-5); near(sh.parts[0].y, V.shed[3], 1e-5);
});

test("пресеты атмосферы", () => {
  const b = S.applyAtmosphere("blizzard", S.defaultWinterSettings());
  assert.deepEqual([b.density, b.speed, b.windStrength], V.blizzard);
  assert.equal(S.matchingAtmosphere(b), V.matchingAfterBlizzard);
});
