"use strict";
// Общий буфер ПК ↔ Mac (MOON-1, §6.4): что передавать, 300 мс, защита от петли, пароли, буфер занят, пределы, ПК без связи.
const test = require("node:test");
const assert = require("node:assert/strict");
const C = require("../../link/clip");

/** Ручные таймеры: время двигаем сами. */
function clock() {
  let now = 0;
  let queue = [];
  return {
    now: () => now,
    timers: { set: (fn, ms) => { const t = { at: now + ms, fn }; queue.push(t); return t; }, clear: (t) => { queue = queue.filter((x) => x !== t); } },
    async advance(ms) {
      await new Promise((r) => setImmediate(r));
      now += ms;
      for (;;) {
        const due = queue.filter((t) => t.at <= now).sort((a, b) => a.at - b.at)[0];
        if (!due) break;
        queue = queue.filter((t) => t !== due);
        due.fn();
        await new Promise((r) => setImmediate(r));
      }
    },
  };
}

const change = (extra = {}) => ({ seq: 1, text: true, image: false, files: false, concealed: false, ours: false, ...extra });

function make(extra = {}) {
  const c = clock();
  const sent = [];
  let clipText = "привет";
  const sync = new C.ClipSync({ now: c.now, timers: c.timers, readText: () => clipText, readImagePng: () => Buffer.from("89504e470d0a1a0a00", "hex"),
    writeText: async () => {}, sendText: async (t) => { sent.push(["text", t]); return extra.result ?? null; },
    sendImage: async (p) => { sent.push(["image", p.length]); return null; }, ...extra.o });
  return { c, sent, sync, setText: (t) => { clipText = t; } };
}

test("строка наблюдателя и что передавать: текст, картинка; файлы, своё и скрытое — нет", () => {
  assert.deepEqual(C.parseWatchLine("change 42 1 0 0 0 0"), { seq: 42, text: true, image: false, files: false, concealed: false, ours: false });
  assert.equal(C.parseWatchLine("ready 41"), null);
  assert.equal(C.classify(change()), "text");
  assert.equal(C.classify(change({ text: false, image: true })), "image");
  assert.equal(C.classify(change({ text: false, files: true })), "skip", "файлы — функция 4");
  assert.equal(C.classify(change({ ours: true })), "skip");
  assert.equal(C.classify(change({ concealed: true })), "concealed", "пароль из менеджера — не уходит");
  assert.equal(C.classify(change({ concealed: true }), { secrets: true }), "text", "«Не передавать пароли» выключено");
});

test("выключено Mac — буфер не читается; включено — уходит последнее за 300 мс", async () => {
  const { c, sent, sync, setText } = make();
  sync.noteChange(change());
  await c.advance(1000);
  assert.deepEqual(sent, [], "без clip-sync on ничего");
  sync.setSync({ on: true, secrets: false });
  setText("раз"); sync.noteChange(change());
  await c.advance(100);
  setText("два"); sync.noteChange(change());
  await c.advance(100);
  setText("три"); sync.noteChange(change());
  await c.advance(299);
  assert.deepEqual(sent, []);
  await c.advance(1);
  assert.deepEqual(sent, [["text", "три"]], "много копий подряд — уходит последнее");
});

test("петля: записанное с Mac обратно не уходит (хэш и своя запись)", async () => {
  const { c, sent, sync, setText } = make();
  sync.setSync({ on: true });
  assert.equal(await sync.receiveText("с Mac"), null);
  setText("с Mac");
  sync.noteChange(change());
  await c.advance(400);
  assert.deepEqual(sent, [], "уведомление сразу после своей записи — своё");
  await c.advance(5000);
  sync.noteChange(change());
  await c.advance(400);
  assert.deepEqual(sent, [], "тот же текст позже — по хэшу тоже не уходит");
  setText("новое на ПК");
  sync.noteChange(change());
  await c.advance(400);
  assert.deepEqual(sent, [["text", "новое на ПК"]]);
  sync.noteOwnImageWrite();
  sync.noteChange(change({ text: false, image: true }));
  await c.advance(400);
  assert.equal(sent.length, 1, "картинка с Mac — своя запись");
});

test("пароли не уходят; большой текст не уходит; картинка уходит PNG", async () => {
  const { c, sent, sync, setText } = make();
  sync.setSync({ on: true, secrets: false });
  sync.noteChange(change({ concealed: true }));
  await c.advance(400);
  assert.deepEqual(sent, []);
  setText("я".repeat(C.MAX_TEXT_BYTES / 2 + 1));
  sync.noteChange(change());
  await c.advance(400);
  assert.deepEqual(sent, [], "больше 512 КиБ (UTF-8)");
  sync.noteChange(change({ text: false, image: true }));
  await c.advance(400);
  assert.deepEqual(sent, [["image", 9]]);
});

test("приём с Mac: выключено — off; велико — too-large; буфер занят — 3 попытки, clipboard-busy", async () => {
  let tries = 0;
  const { c, sync } = make({ o: { writeText: async () => { tries++; throw new Error("OpenClipboard failed"); } } });
  assert.equal(await sync.receiveText("x"), "off");
  sync.setSync({ on: true });
  assert.equal(await sync.receiveText("я".repeat(C.MAX_TEXT_BYTES)), "too-large");
  const p = sync.receiveText("x");
  await c.advance(100); await c.advance(100); await c.advance(100);
  assert.equal(await p, "clipboard-busy");
  assert.equal(tries, 3);
});

test("Mac пропал: остаётся только последнее скопированное и уходит после возвращения", async () => {
  let online = false;
  const sent = [];
  const { c, sync, setText } = make({ o: { sendText: async (t) => { if (!online) return "not-connected"; sent.push(t); return null; } } });
  sync.setSync({ on: true });
  setText("первое"); sync.noteChange(change()); await c.advance(400);
  setText("второе"); sync.noteChange(change()); await c.advance(400);
  assert.deepEqual(sent, []);
  online = true;
  sync.setSync({ on: true });
  await new Promise((r) => setImmediate(r));
  assert.deepEqual(sent, ["второе"], "только последнее");
});
