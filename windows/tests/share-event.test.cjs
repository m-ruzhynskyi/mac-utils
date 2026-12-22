"use strict";
// Конец просмотра и эфира: что решает приложение по событию страницы (share-event.js).
const test = require("node:test");
const assert = require("node:assert/strict");
const { decide } = require("../share-event");
const { translator, LANGS } = require("../i18n");

const idle = { broadcasting: false, seen: false, canClose: true };

test("ведущий закончил — окно закрывается, короткий тост без кнопок", () => {
  const r = decide({ kind: "finished", name: "Саша", hosting: false }, { ...idle, seen: true });
  assert.equal(r.close, true);
  assert.deepEqual(r.toast, { title: "station.share.finished", body: "station.share.finishedBody", name: "Саша", show: false });
});

test("идёт своя трансляция или закрытие завершит приложение — окно остаётся", () => {
  assert.equal(decide({ kind: "finished", hosting: true }, idle).close, false);
  assert.equal(decide({ kind: "finished" }, { ...idle, broadcasting: true }).close, false);
  assert.equal(decide({ kind: "finished" }, { ...idle, canClose: false }).close, false);
});

test("обрыв: окно не закрывается никогда; тост с «Показать» — только если окна не видно", () => {
  for (const kind of ["lost", "not-live", "no-server", "failed", "host-stopped"]) {
    assert.deepEqual(decide({ kind, name: "Саша" }, { ...idle, seen: true }), { close: false, toast: null });
    const r = decide({ kind, name: "Саша" }, idle);
    assert.equal(r.close, false);
    assert.equal(r.toast.show, true);
  }
});

test("отказ, который повтором не исправить: тост не обещает подключиться снова", () => {
  assert.equal(decide({ kind: "refused", name: "Саша" }, idle).toast.body, "station.share.refusedBody");
  assert.deepEqual(decide({ kind: "refused", name: "Саша" }, { ...idle, seen: true }), { close: false, toast: null });
});

test("чужое и битое — ничего; имя — без управляющих знаков и не длиннее 60", () => {
  for (const raw of [null, 1, "finished", {}, { kind: "close" }, { kind: ["lost"] }]) assert.equal(decide(raw, idle), null);
  const { name } = decide({ kind: "lost", name: `a\nb${"я".repeat(200)}` }, idle).toast;
  assert.equal(name.length, 60);
  assert.ok(name.startsWith("a b"));
});

test("тексты тостов есть на трёх языках", () => {
  for (const lang of LANGS) {
    const t = translator(lang);
    for (const kind of ["finished", "lost", "host-stopped"]) {
      const { toast } = decide({ kind, name: "Саша" }, idle);
      for (const key of [toast.title, toast.body, "station.share.show"]) assert.ok(t.has(key) && !/[{}]/.test(t(key, { name: "Саша" })), `${lang} ${key}`);
    }
  }
});
