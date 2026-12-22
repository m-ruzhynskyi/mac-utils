"use strict";
// Тост с именем человека (private) и защита от захвата: ui/toast.js + capture-shield.js.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const { createToaster } = require("../ui/toast");
const { createShield } = require("../capture-shield");

const wait = (ms) => new Promise((r) => setTimeout(r, ms));
function setup({ affinity = 0x11, live = false } = {}) {
  const w = { affinity, live, sent: [], win: null };
  class BrowserWindow extends EventEmitter {
    constructor() { super(); w.win = this; this.webContents = Object.assign(new EventEmitter(), { send: (...a) => w.sent.push(a) }); }
    setAlwaysOnTop() {} setContentProtection() {} setBounds() {} loadFile() { return Promise.resolve(); } isDestroyed() { return false; }
    showInactive() { this.visible = true; } hide() { this.visible = false; } destroy() {}
  }
  const ipcMain = { on() {}, removeAllListeners() {} }, screen = { getPrimaryDisplay: () => ({ workArea: { x: 0, y: 0, width: 1920, height: 1040 } }) };
  w.toaster = createToaster({ BrowserWindow, ipcMain, screen }, { shield: createShield((_win, done) => done(w.affinity), 5), broadcasting: () => w.live });
  w.show = (over) => { w.toaster.show({ title: "Саша показывает экран", private: true, ...over }); w.win.webContents.emit("did-finish-load"); };
  w.content = () => w.sent.at(-1)[0] === "toast:show"; // что сейчас на странице
  return w;
}

test("свой эфир, защита не подтверждена — имя не показано ни разу; обычный тост показывается", () => {
  for (const affinity of [0, 0x1, null]) {
    const w = setup({ affinity, live: true });
    w.show();
    assert.ok(!w.win.visible && !w.sent.some(([c]) => c === "toast:show"));
    const plain = setup({ affinity, live: true });
    plain.show({ private: false });
    assert.ok(plain.win.visible && plain.content());
    w.toaster.dispose(); plain.toaster.dispose();
  }
});

test("защита есть — показан и в эфире; слетела — имя сразу убрано", async () => {
  const w = setup({ live: true });
  w.show(); assert.ok(w.win.visible && w.content());
  w.affinity = 0; await wait(25);
  assert.ok(!w.win.visible && !w.content());
  w.toaster.dispose();
});

test("своего эфира нет — показан и без защиты; эфир начался — убран", () => {
  const w = setup({ affinity: 0 });
  w.show(); assert.ok(w.win.visible && w.content());
  w.live = true; w.toaster.broadcastStarted();
  assert.ok(!w.win.visible && !w.content());
  w.toaster.dispose();
});
