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

test("ревью #236: Mac ушёл — выключено, скопированное без Mac не уходит потом", async () => {
  const sent = [];
  const { c, sync, setText } = make({ o: { sendText: async (t) => { sent.push(t); return "not-connected"; } } });
  sync.setSync({ on: true });
  setText("секрет"); sync.noteChange(change()); await c.advance(400);
  assert.equal(sync.pending?.text, "секрет", "обрыв в момент отправки — ждёт");
  sync.setSync({ on: false }); // сервер: сеанс Mac закрыт
  assert.equal(sync.pending, null, "забыто");
  setText("через час"); sync.noteChange(change()); await c.advance(400);
  sent.length = 0;
  sync.setSync({ on: true });
  await new Promise((r) => setImmediate(r));
  assert.deepEqual(sent, [], "после возвращения Mac старое не уходит");
});

test("ревью #236: картинка с Mac не возвращается, даже если уведомление опоздало", async () => {
  const png = Buffer.from("89504e470d0a1a0a00", "hex");
  const { c, sent, sync } = make({ o: { readImagePng: () => png } });
  sync.setSync({ on: true });
  sync.noteOwnImageWrite(png);
  await c.advance(5000);
  sync.noteChange(change({ text: false, image: true }));
  await c.advance(400);
  assert.deepEqual(sent, [], "та же картинка — по хэшу");
});

test("ревью #236: наблюдатель упал — перезапуск с паузой, не больше 3 раз; stop — без перезапуска", async () => {
  const { EventEmitter } = require("events");
  const children = [];
  const spawn = () => { const ch = new EventEmitter(); ch.stdout = new EventEmitter(); ch.stdin = { end() {} }; ch.kill = () => {}; children.push(ch); return ch; };
  const c = clock();
  const logs = [];
  let gaveUp = false;
  const w = C.startWatcher(spawn, () => {}, { helper: "mu-audio.exe", exists: () => true, log: (l) => logs.push(l), timers: c.timers, onGiveUp: () => { gaveUp = true; } });
  for (let i = 0; i < 3; i++) { children.at(-1).emit("exit", 1, null); await c.advance(2000); }
  assert.equal(children.length, 4, "запуск + 3 перезапуска");
  children.at(-1).emit("exit", 1, null);
  await c.advance(2000);
  assert.equal(children.length, 4);
  assert.ok(gaveUp);
  assert.ok(logs.some((l) => l.includes("код 1")));
  const w2 = C.startWatcher(spawn, () => {}, { helper: "mu-audio.exe", exists: () => true, timers: c.timers });
  w2.stop();
  children.at(-1).emit("exit", 0, null);
  await c.advance(5000);
  assert.equal(children.length, 5, "остановили сами — не перезапускаем");
  w.stop();
});

test("ревью #236 / бета3: буфер не держим — как clipsync: счётчик GetClipboardSequenceNumber, форматы без OpenClipboard, без PowerShell", () => {
  const fs = require("fs");
  const path = require("path");
  const cpp = fs.readFileSync(path.join(__dirname, "../../native/mu-audio.cpp"), "utf8");
  const watch = cpp.slice(cpp.indexOf("static int clipwatch()"), cpp.indexOf("int wmain("));
  const marker = cpp.slice(cpp.indexOf("static int clipMarker("), cpp.indexOf("static int clipwatch()"));
  const js = fs.readFileSync(path.join(__dirname, "../../link/clip.js"), "utf8").replace(/\/\/.*$/gm, "").replace(/\/\*[\s\S]*?\*\//g, "");
  assert.match(watch, /GetClipboardSequenceNumber\(\)/, "счётчик изменений");
  assert.match(watch, /Sleep\(250\)/, "опрос раз в 250 мс");
  for (const bad of [/OpenClipboard\s*\(/, /GetClipboardData\s*\(/, /SetClipboardViewer\s*\(/, /EmptyClipboard\s*\(/, /SetClipboardData\s*\(/, /AddClipboardFormatListener/]) {
    assert.ok(!bad.test(watch), `clipwatch: ${bad}`);
  }
  // Буфер открывается только чтобы прочитать DWORD-маркер «не в журнал/облако» — и сразу закрывается.
  assert.match(marker, /OpenClipboard\(nullptr\)[\s\S]*CloseClipboard\(\)/);
  assert.ok(!/SetClipboardData|EmptyClipboard/.test(marker));
  assert.match(cpp, /command == L"clipwatch"\) return clipwatch\(\)/);
  for (const bad of [/setInterval\s*\(/, /powershell/i, /clip-watch\.ps1"/]) assert.ok(!bad.test(js), `clip.js: ${bad}`);
  assert.deepEqual(C.HELPER_ARGS, ["clipwatch"]);
});

test("бета 1690345: чтение буфера асинхронное (Electron 44) — текст и картинка уходят; ошибка чтения — в журнал, не исключение", async () => {
  const logs = [];
  const { c, sent, sync } = make({ o: { readText: async () => "с ПК", readImagePng: async () => Buffer.from("89504e47", "hex"), log: (l) => logs.push(l) } });
  sync.setSync({ on: true });
  sync.noteChange(change());
  await c.advance(400);
  assert.deepEqual(sent, [["text", "с ПК"]], "Promise из readText — это текст, а не объект");
  sync.noteChange(change({ text: false, image: true }));
  await c.advance(400);
  assert.deepEqual(sent.at(-1), ["image", 4]);
  const bad = make({ o: { readText: async () => { throw new TypeError("readText is not a function"); }, log: (l) => logs.push(l) } });
  bad.sync.setSync({ on: true });
  bad.sync.noteChange(change());
  await bad.c.advance(400);
  assert.deepEqual(bad.sent, []);
  assert.ok(logs.some((l) => /текст из буфера Windows не прочитан: readText is not a function/.test(l)), logs.join("\n"));
});

test("бета 1690345: текст с Mac не записан — в журнале настоящая ошибка, Mac получает clipboard-busy", async () => {
  const logs = [];
  const { c, sync } = make({ o: { writeText: async () => { throw new Error("OpenClipboard: access denied"); }, log: (l) => logs.push(l) } });
  sync.setSync({ on: true });
  const p = sync.receiveText("x");
  await c.advance(100); await c.advance(100);
  assert.equal(await p, "clipboard-busy");
  assert.match(logs.at(-1), /не записан после 3 попыток: OpenClipboard: access denied/);
});

test("наблюдатель: «ready» и ошибки помощника (stderr) — в журнал", () => {
  const { EventEmitter } = require("events");
  let child;
  const spawn = (_f, _a, opts) => { assert.equal(opts.stdio[2], "pipe", "stderr читается"); child = new EventEmitter(); child.stdout = new EventEmitter(); child.stderr = new EventEmitter(); child.stdin = { end() {} }; child.kill = () => {}; return child; };
  const logs = [];
  const w = C.startWatcher(spawn, () => {}, { helper: "mu-audio.exe", exists: () => true, log: (l) => logs.push(l) });
  child.stdout.emit("data", Buffer.from("ready 12\n"));
  child.stderr.emit("data", Buffer.from("Add-Type : Cannot add type.\r\n  At line 7"));
  assert.ok(logs.includes("clip: наблюдатель буфера запущен (mu-audio.exe clipwatch)"));
  assert.ok(logs.some((l) => l.startsWith("clip: наблюдатель: Add-Type : Cannot add type. At line 7")));
  w.stop();
});

test("бета3: помощник не найден — понятная строка в журнале, наблюдателя нет", () => {
  const logs = [];
  assert.equal(C.startWatcher(() => { throw new Error("не должен запускаться"); }, () => {}, { helper: "C:\\x\\mu-audio.exe", exists: () => false, log: (l) => logs.push(l) }), null);
  assert.match(logs[0], /помощник mu-audio\.exe не найден .* ПК → Mac не работает/);
  assert.equal(C.startWatcher(() => {}, () => {}, { log: (l) => logs.push(l) }), null, "путь не задан");
});

test("бета3: изменение буфера ПК → строка помощника → текст на Mac; каждое изменение и результат — в журнал; \\r\\n → \\n", async () => {
  const { EventEmitter } = require("events");
  let child;
  const spawn = (file, args) => { assert.equal(file, "R:\\mu-audio.exe"); assert.deepEqual(args, ["clipwatch"]); child = new EventEmitter(); child.stdout = new EventEmitter(); child.stderr = new EventEmitter(); child.stdin = { end() {} }; child.kill = () => {}; return child; };
  const logs = [];
  const { c, sent, sync } = make({ o: { readText: async () => "строка 1\r\nстрока 2", log: (l) => logs.push(l) } });
  sync.setSync({ on: true });
  const w = C.startWatcher(spawn, (ch) => sync.noteChange(ch), { helper: "R:\\mu-audio.exe", exists: () => true, log: (l) => logs.push(l) });
  child.stdout.emit("data", Buffer.from("ready 10\nchange 11 1 0 0 0\n"));
  await c.advance(400);
  assert.deepEqual(sent, [["text", "строка 1\nстрока 2"]], "как clipsync: переводы строк Mac");
  assert.ok(logs.includes("clip: буфер ПК изменился (№11: текст)"), logs.join("\n"));
  assert.ok(logs.some((l) => /^clip: текст \(\d+ байт\) → Mac: ок$/.test(l)), logs.join("\n"));
  child.stdout.emit("data", Buffer.from("change 12 0 0 1 0\nchange 13 1 0 0 1\n"));
  assert.ok(logs.includes("clip: буфер ПК изменился (№12: файлы) — не через общий буфер"));
  assert.ok(logs.includes("clip: буфер ПК изменился (№13: текст, скрытое) — скрытое (пароль), на Mac не уходит"));
  w.stop();
});

test("бета3: петля с переводами строк — текст с Mac, прочитанный на ПК с \\r\\n, обратно не уходит", async () => {
  const logs = [];
  const { c, sent, sync, setText } = make({ o: { log: (l) => logs.push(l) } });
  sync.setSync({ on: true });
  assert.equal(await sync.receiveText("a\nb"), null);
  await c.advance(5000);
  setText("a\r\nb");
  sync.noteChange(change({ seq: 7 }));
  await c.advance(400);
  assert.deepEqual(sent, []);
  assert.ok(logs.includes("clip: тот же текст, что пришёл с Mac, — эхо, обратно не отправляю"));
});

test("ревью беты 3, п. 3: повторное копирование не теряется — A с Mac → C с ПК → снова A с ПК уходит; эхо отсекается один раз", async () => {
  const { c, sent, sync, setText } = make();
  sync.setSync({ on: true });
  assert.equal(await sync.receiveText("A"), null);
  await c.advance(5000);
  setText("A"); sync.noteChange(change({ seq: 2 }));
  await c.advance(400);
  assert.deepEqual(sent, [], "эхо записи с Mac (после окна 700 мс) — не уходит");
  setText("C"); sync.noteChange(change({ seq: 3 }));
  await c.advance(400);
  setText("A"); sync.noteChange(change({ seq: 4 }));
  await c.advance(400);
  assert.deepEqual(sent, [["text", "C"], ["text", "A"]], "A, скопированное на ПК после C, уходит на Mac");
  setText("A"); sync.noteChange(change({ seq: 5 }));
  await c.advance(400);
  assert.deepEqual(sent.at(-1), ["text", "A"], "тот же текст ещё раз (Ctrl+C снова) — тоже уходит");
  assert.equal(sent.length, 3);
});

test("ревью беты 3, п. 3: A с Mac, эхо отсечено, затем на ПК снова скопировали A — уходит (на Mac за это время могло смениться)", async () => {
  const { c, sent, sync, setText } = make();
  sync.setSync({ on: true });
  await sync.receiveText("A");
  await c.advance(5000);
  setText("A"); sync.noteChange(change({ seq: 2 })); await c.advance(400);
  assert.deepEqual(sent, []);
  setText("A"); sync.noteChange(change({ seq: 3 })); await c.advance(400);
  assert.deepEqual(sent, [["text", "A"]]);
});

test("ревью беты 3, п. 3: картинка — эхо один раз, повторное копирование той же картинки на ПК уходит", async () => {
  const png = Buffer.from("89504e470d0a1a0a00", "hex");
  const { c, sent, sync } = make({ o: { readImagePng: async () => png } });
  sync.setSync({ on: true });
  sync.noteOwnImageWrite(png);
  await c.advance(5000);
  sync.noteChange(change({ text: false, image: true, seq: 2 })); await c.advance(400);
  assert.deepEqual(sent, [], "эхо картинки с Mac");
  sync.noteChange(change({ text: false, image: true, seq: 3 })); await c.advance(400);
  assert.deepEqual(sent, [["image", 9]], "та же картинка, скопированная на ПК ещё раз, — уходит");
});
