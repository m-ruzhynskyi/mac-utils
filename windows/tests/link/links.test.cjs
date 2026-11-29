"use strict";
// Ссылки Mac → ПК (MOON-5, §6.5): ПК сам проверяет ссылку и открывает только http/https как URL.href.
const test = require("node:test");
const assert = require("node:assert/strict");
const L = require("../../link/links");

test("http/https открываются как разобранный href", () => {
  assert.deepEqual(L.checkUrl("https://github.com/x/pull/224?tab=files#d"), { ok: true, href: "https://github.com/x/pull/224?tab=files#d" });
  assert.equal(L.checkUrl("HTTP://Example.COM/a").href, "http://example.com/a");
  assert.equal(L.checkUrl("https://пример.рф/").href, "https://xn--e1afmkfd.xn--p1ai/", "кириллица — в punycode");
});

test("всё остальное — bad-url, ничего не запускается", () => {
  for (const bad of ["file:///C:/Windows/System32/cmd.exe", "javascript:alert(1)", "data:text/html,x", "ms-settings:privacy",
    "vscode://file/x", "mailto:a@b.c", "ftp://e.com/", "\\\\server\\share", "C:\\Windows\\notepad.exe", "https://user:pw@e.com/",
    "https://e.com/a b", "https://e.com/\n", "https://", "не ссылка", "", null, 42, "https://e.com/" + "a".repeat(L.MAX_URL)]) {
    assert.deepEqual(L.checkUrl(bad), { ok: false, error: "bad-url" }, String(bad));
  }
});

test("openUrl: проверка до браузера; ошибка браузера — в ack; в журнал — только хост", async () => {
  const opened = [];
  const logs = [];
  const shell = async (href) => { opened.push(href); };
  assert.equal(await L.openUrl("file:///C:/x", shell, (l) => logs.push(l)), "bad-url");
  assert.deepEqual(opened, []);
  assert.equal(await L.openUrl("https://e.com/secret?token=1", shell, (l) => logs.push(l)), null);
  assert.deepEqual(opened, ["https://e.com/secret?token=1"]);
  assert.ok(logs.at(-1).includes("(e.com)") && !logs.at(-1).includes("token"));
  assert.equal(await L.openUrl("https://e.com/", async () => { throw new Error("no browser"); }), "no browser");
});

test("ревью #238, п. 4: «Открывать ссылки с Mac» выключено — disabled, браузер не трогается; настройка сохраняется", async () => {
  const fs = require("fs");
  const os = require("os");
  const path = require("path");
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "mu-links-")), "links.json");
  const prefs = new L.LinkPrefs(file);
  assert.equal(prefs.enabled, true, "по умолчанию вкл");
  prefs.set(false);
  const opened = [];
  assert.equal(await L.openUrl("https://example.com/", async (h) => opened.push(h), () => {}, prefs), "disabled");
  assert.deepEqual(opened, []);
  assert.equal(new L.LinkPrefs(file).enabled, false, "сохранено");
});
