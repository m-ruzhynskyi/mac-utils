"use strict";
// JS-ядро «Зимы» против ОБЩЕЙ спецификации Mac и Windows: fixtures/spec-constants.json (= docs/winter-constants.json) и
// fixtures/spec-vectors.json (= Tests/Fixtures/winter/vectors.json), их ведёт MU · Зима на ветке feature/winter
// (WinterSpecTests.makeVectors). Контракт меняется — копии обновляются отсюда же (строка в .audit/winter-shared.log).
const test = require("node:test");
const assert = require("node:assert/strict");
const V = require("./fixtures/spec-vectors.json");
const K = require("./fixtures/spec-constants.json");
const { WinterRandom } = require("../../winter/core/random");
const { WinterConstants } = require("../../winter/core/constants");
const { Drift, visibleSpans, span } = require("../../winter/core/drift");
const { windAt, SnowField } = require("../../winter/core/snow");
const { Garland } = require("../../winter/core/garland");
const { ShakeDetector } = require("../../winter/core/surfaces");
const { WinterScene } = require("../../winter/core/scene");
const { winterState } = require("../../winter/core/policy");
const S = require("../../winter/core/settings");

const r6 = (v) => Math.round(v * 1e6) / 1e6;
const eq6 = (got, want, msg) => assert.ok(Math.abs(r6(got) - want) <= 1.5e-6, `${msg}: ${r6(got)} ≠ ${want}`);
const all6 = (got, want, msg) => { assert.equal(got.length, want.length, msg); got.forEach((g, i) => eq6(g, want[i], `${msg}[${i}]`)); };
const hex = (n) => "#" + n.toString(16).toUpperCase().padStart(6, "0");

test("константы: все ключи общей спецификации, значения совпадают", () => {
  for (const [k, v] of Object.entries(K)) {
    assert.ok(k in WinterConstants, `нет ${k}`);
    if (Array.isArray(v)) all6(WinterConstants[k], v, k); else eq6(WinterConstants[k], v, k);
  }
  assert.deepEqual(Object.keys(WinterConstants).sort(), Object.keys(K).sort());
});

test("random", () => {
  for (const c of V.random) { const r = new WinterRandom(c.seed); all6(c.values.map(() => r.next()), c.values, `seed ${c.seed}`); }
});

test("drifts: высоты при fill 1 и 0.5, низ шапки", () => {
  for (const c of V.drifts) {
    const dip = c.dip ? span(c.dip[0], c.dip[1]) : null;
    const d = new Drift({ kind: c.kind, seed: c.seed, left: c.left, width: c.width, edgeY: c.edgeY, fill: 1, dip });
    const h = new Drift({ kind: c.kind, seed: c.seed, left: c.left, width: c.width, edgeY: c.edgeY, fill: 0.5, dip });
    all6(c.x.map((x) => d.height(x)), c.heightFull, `${c.kind}/${c.seed} full`);
    all6(c.x.map((x) => h.height(x)), c.heightHalf, `${c.kind}/${c.seed} half`);
    all6(c.x.map((x) => d.bottom(x)), c.bottom, `${c.kind}/${c.seed} bottom`);
  }
});

test("growth", () => {
  for (const c of V.growth) {
    const d = new Drift({ kind: c.kind, seed: 1, left: 0, width: 100, edgeY: 0 });
    d.grow(c.seconds, c.density);
    eq6(d.fill, c.fill, `${c.kind} d${c.density}`);
  }
});

test("visibility", () => {
  for (const c of V.visibility) {
    const occ = c.occluders.map(([x, y, w, h]) => ({ x, y, w, h }));
    const got = visibleSpans(span(c.edge[0], c.edge[1]), c.y, occ, span(c.clip[0], c.clip[1]), c.capHeight).map((s) => [s.a, s.b]);
    assert.deepEqual(got, c.visible);
  }
});

test("wind", () => {
  for (const c of V.wind) {
    const s = { ...S.defaultWinterSettings(), wind: c.mode, windStrength: c.strength };
    all6(c.t.map((t) => windAt(t, s, false).speed), c.speed, `${c.mode}/${c.strength} speed`);
    all6(c.t.map((t) => windAt(t, s, false).gust), c.gust, `${c.mode}/${c.strength} gust`);
  }
});

test("garland: дуги, огоньки, уровни", () => {
  for (const c of V.garland) {
    const g = new Garland(c.width, c.y0, { ...S.defaultWinterSettings(), garlandMode: c.mode }, c.calm);
    assert.equal(g.spans, c.spans);
    const bulbs = g.bulbs(c.time, c.gust).slice(0, 7);
    bulbs.forEach((b, i) => {
      const w = c.bulbs[i];
      eq6(b.x, w.x, `${c.mode} x${i}`); eq6(b.y, w.y, `${c.mode} y${i}`);
      assert.equal(b.kind, w.kind); assert.equal(hex(b.color), w.color);
    });
    [0, 0.7, 2.2].forEach((t, j) => all6(bulbs.map((b) => g.level(b, t)), c.level[j], `${c.mode}/${c.calm} level t=${t}`));
  }
});

test("flakes: число снежинок и общий предел", () => {
  assert.deepEqual([1, 2, 3, 4, 5].map((d) => SnowField.target(1440, 900, { ...S.defaultWinterSettings(), density: d })), V.flakes.targets1440x900);
  assert.deepEqual(SnowField.budget(V.flakes.budget.in), V.flakes.budget.out);
});

const rules = { noDriftApps: new Set(), showInCapture: false };
const sceneWith = (frame) => {
  const sc = new WinterScene({ key: "s", w: 1440, h: 900 }, 9);
  const s = S.defaultWinterSettings();
  sc.updateSurfaces({ windows: [{ id: 1, pid: 2, frame }], taskbar: null, settings: s, rules, now: 0 });
  sc.advanceGrowth(900, 3);
  return { sc, s };
};

test("sceneDrag: медленный сдвиг, потом рывок", () => {
  const frame = { x: 100, y: 300, w: 400, h: 300 };
  const { sc, s } = sceneWith(frame);
  eq6(sc.windowDrifts.get(1).fill, V.sceneDrag[0].fill, "t0");
  for (const c of V.sceneDrag.slice(1)) {
    sc.updateSurfaces({ windows: [{ id: 1, pid: 2, frame: { ...frame, x: c.x } }], taskbar: null, settings: s, rules, now: c.t });
    eq6(sc.windowDrifts.get(1).fill, c.fill, `t=${c.t}`);
  }
});

test("shake: развороты → номер стряхивания и наполнение", () => {
  const frame = { x: 300, y: 300, w: 500, h: 300 };
  const { sc, s } = sceneWith(frame);
  const det = new ShakeDetector();
  let x = frame.x;
  V.shake.forEach((c, i) => {
    const t = (i + 1) / 60;
    const k = det.moved(1, c.dx, 0, t);
    assert.equal(k === null ? -1 : k, c.burst, `burst t=${c.t}`);
    x += c.dx;
    sc.updateSurfaces({ windows: [{ id: 1, pid: 2, frame: { ...frame, x } }], taskbar: null, settings: s, rules, now: t });
    eq6(sc.windowDrifts.get(1).fill, c.fill, `fill t=${c.t}`);
  });
});

test("policy (Windows: Moonlight.exe впереди)", () => {
  const s = { ...S.defaultWinterSettings(), enabled: true };
  const describe = (st) => st.state === "off" ? "off" : st.state === "paused" ? `paused:${st.reason}` : `running:${st.performance}${st.calm ? ":calm" : ""}`;
  const cond = { none: {}, battery: { onBattery: true }, reduceMotion: { reduceMotion: true }, moonlightFront: { frontmostExe: "Moonlight.exe" } };
  for (const c of V.policy) assert.equal(describe(winterState(s, cond[c.conditions])), c.state, c.conditions);
});

test("presets", () => {
  for (const c of V.presets) {
    const s = S.applyAtmosphere(c.id, S.defaultWinterSettings());
    for (const k of ["snowOn", "density", "speed", "wind", "windStrength", "garlandOn", "garlandMode", "palette"]) assert.equal(s[k], c[k], `${c.id}.${k}`);
  }
});

test("snowman: ком катят по земле, второй ком встаёт ярусом", () => {
  const sc = new WinterScene({ key: "s", w: 1440, h: 900 }, 5); // зерно по умолчанию у Mac — 5 (форма земли)
  sc.updateSurfaces({ windows: [], taskbar: null, settings: S.defaultWinterSettings(), rules: { noDriftApps: new Set() }, now: 0 });
  sc.advanceGrowth(1200, 3);
  const a = sc.addBall(100);
  sc.beginDrag(a, { x: 100, y: sc.decor.item(a).y - 3 });
  let x = 100;
  const roll = [];
  for (let i = 1; i <= 50; i++) {
    x += 3;
    sc.dragDecor({ x, y: sc.decor.item(a).y - 3 }, 1);
    if (i % 10 === 0) roll.push({ x, r: sc.decor.item(a).tiers[0], y: sc.decor.item(a).y });
  }
  sc.endDrag(1);
  const b = sc.addBall(600);
  const t = sc.decor.item(a);
  sc.beginDrag(b, { x: 600, y: sc.decor.item(b).y });
  sc.dragDecor({ x: t.x, y: t.y + t.tierCenters[0] - t.tiers[0] - 2 }, 2);
  sc.endDrag(2);
  const sm = sc.decor.item(a);
  roll.forEach((s, i) => { assert.equal(s.x, V.snowman.roll[i].x); eq6(s.r, V.snowman.roll[i].r, `roll[${i}].r`); eq6(s.y, V.snowman.roll[i].y, `roll[${i}].y`); });
  all6(sm.tiers, V.snowman.tiers, "tiers");
  all6(sm.tierCenters, V.snowman.centers, "centers");
  assert.equal(sc.decor.snowmanCount, V.snowman.count);
});

test("вектор glow (Mac 3cab4fd): масштаб и длительность зверей, позы оленя, лисы, совы по u, шаг ноги", () => {
  const { GlowBeast, glowGaitFoot } = require("../../winter/core/glow");
  const V = require("./fixtures/spec-vectors.json").glow;
  for (const k of V.scale) {
    const b = new GlowBeast(k.kind, 0);
    assert.ok(Math.abs(b.s - k.scale) < 1e-6, `${k.kind} масштаб ${b.s} ≠ ${k.scale}`);
    assert.equal(b.duration, k.duration);
  }
  const deer = new GlowBeast("deer", 0); Object.assign(deer, { x0: 300, x1: 155, x2: 35 });
  const fox = new GlowBeast("fox", 0); Object.assign(fox, { x0: 100, x1: 250, x2: 500 });
  const owl = new GlowBeast("owl", 0);
  Object.assign(owl, { from: { x: -20, y: 160 }, via: { x: 200, y: 140 }, perchPoint: { x: 420, y: 300.5 }, to: { x: 1480, y: 80 } });
  for (const [name, b] of [["deer", deer], ["fox", fox], ["owl", owl]]) {
    for (const { u, pose } of V[name]) {
      const p = b.poseAt(u);
      assert.equal(p.mode, pose.mode, `${name} u=${u}: режим`);
      assert.equal(p.dir, pose.dir, `${name} u=${u}: направление`);
      for (const k of ["x", "y", "a", "g", "neck", "look", "turn", "land"]) assert.ok(Math.abs(p[k] - pose[k]) < 1e-5, `${name} u=${u}: ${k} ${p[k]} ≠ ${pose[k]}`);
    }
  }
  for (const f of V.gaitFoot) {
    const r = glowGaitFoot(f.g, 0.25, 0.62, 8.4, 3.6);
    assert.equal(r.down, f.down);
    assert.ok(Math.abs(r.dx - f.dx) < 1e-5 && Math.abs(r.dy - f.dy) < 1e-5, `шаг g=${f.g}`);
  }
});
