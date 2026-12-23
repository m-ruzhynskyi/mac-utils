"use strict";
// «Саша показывает экран» (share-people.js): о ком и когда сообщаем, скрытая страница, «Смотреть», «Больше не сообщать».
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { createSharePeople, createWatch, cleanPeople, GAP_MS } = require("../share-people");

const SASHA = "4829173056", MARKO = "4829173057";
const LIST = [{ id: SASHA, name: "Саша" }, { id: MARKO, name: "Марко" }];

function setup(file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "mu-people-")), "p.json")) {
  const w = { window: false, enabled: true, announced: [], sent: [], opened: 0, pages: [], file };
  w.people = createSharePeople({ file, announce: (p) => w.announced.push(p.name), openWindow: () => { w.opened++; }, send: (m) => w.sent.push(m), enabled: () => w.enabled, hasWindow: () => w.window,
    createBackground: (onFail) => { const p = { onFail, closed: false, close() { this.closed = true; } }; w.pages.push(p); return p; } });
  return w;
}
const openPages = (w) => w.pages.filter((p) => !p.closed).length;

test("первый опрос — точка отсчёта; один раз за трансляцию; короткий обрыв — не новая трансляция", () => {
  const watch = createWatch(), m = 60_000;
  assert.deepEqual(watch([SASHA], 0), []);
  assert.deepEqual(watch([SASHA, MARKO], m), [MARKO]);
  assert.deepEqual(watch([SASHA, MARKO], 2 * m), []);
  assert.deepEqual(watch([SASHA], 3 * m), []);
  assert.deepEqual(watch([SASHA, MARKO], 4 * m), [], "вернулся через минуту");
  for (let i = 5; i < 9; i++) watch([SASHA], i * m);
  assert.deepEqual(watch([SASHA, MARKO], 9 * m), [MARKO]);
});

test("опрос раз в 2 минуты: один попал на обрыв — второго уведомления нет; мост сообщает странице тот же срок", () => {
  const watch = createWatch(), step = 125_000;
  watch([], 0);
  assert.deepEqual(watch([SASHA], step), [SASHA]);
  assert.deepEqual(watch([], 2 * step), []);
  assert.deepEqual(watch([SASHA], 3 * step), []);
  for (const name of ["preload.js", "share-people-preload.js"]) {
    const found = /peopleGapMs: ([\d_]+)/.exec(fs.readFileSync(path.join(__dirname, "..", name), "utf8"));
    assert.equal(Number(found?.[1].replaceAll("_", "")), GAP_MS, name);
  }
});

test("скрытая страница — только без окна трансляции, при включённой функции и непустой истории", () => {
  const w = setup();
  w.people.sync(); assert.equal(w.pages.length, 0, "истории нет");
  w.people.update(LIST, true); w.people.sync(); assert.equal(openPages(w), 1);
  w.people.sync(); assert.equal(w.pages.length, 1, "вторая не нужна");
  w.window = true; w.people.sync(); assert.equal(openPages(w), 0);
  w.window = false; w.people.sync(); assert.equal(openPages(w), 1);
  w.enabled = false; w.people.sync(); assert.equal(openPages(w), 0);
  w.enabled = true; w.people.sync(); w.pages.at(-1).onFail(); assert.equal(openPages(w), 0, "не загрузилась — пауза");
  w.people.sync(); assert.equal(openPages(w), 0);
  w.people.dispose();
});

test("сообщаем о людях из истории, кроме отключённых и того, кого уже смотрим", () => {
  const w = setup();
  w.people.update(LIST, false); w.people.live({ live: [] });
  w.people.live({ live: [SASHA, MARKO, "1111111111", "x"], watching: MARKO });
  assert.deepEqual(w.announced, ["Саша"]);
  const quiet = setup();
  quiet.people.update(LIST, false); quiet.people.setMuted(SASHA, true); quiet.people.live({ live: [] });
  quiet.people.live({ live: [SASHA] });
  assert.deepEqual(quiet.announced, []);
  const again = setup(quiet.file); again.window = true;
  again.people.update(LIST, true);
  assert.deepEqual(again.sent.at(-1), { muted: [SASHA] }, "после перезапуска помнит, странице сообщает");
  again.people.setMuted(SASHA, false);
  assert.deepEqual(again.sent.at(-1), { muted: [] });
  w.people.dispose(); quiet.people.dispose(); again.people.dispose();
});

test("«Смотреть»: окно закрыто — подключение ждёт страницу, и только один раз; открыто — сразу; чужой ID — нет", () => {
  const w = setup();
  w.people.update(LIST, false);
  assert.equal(w.people.watch("1111111111"), false);
  assert.equal(w.people.watch(SASHA), true);
  assert.deepEqual([w.opened, w.sent.length], [1, 0]);
  w.window = true; w.people.update(LIST, true); w.people.update(LIST, true);
  assert.deepEqual(w.sent, [{ muted: [], watch: SASHA }, { muted: [] }]);
  w.people.watch(MARKO);
  assert.deepEqual(w.sent.at(-1), { watch: MARKO });
  w.people.dispose();
});

test("данные страницы пересобираются", () => {
  assert.deepEqual(cleanPeople([{ id: SASHA, name: "а\nб", hostKey: "x" }, { id: "12" }, null, { id: MARKO }]), [{ id: SASHA, name: "а б" }, { id: MARKO, name: MARKO }]);
  assert.deepEqual(cleanPeople("x"), []);
});
