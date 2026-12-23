"use strict";
// Ревью pc-files №2 (Р2-10): папка под курсором на настоящей Windows (CI windows-latest) — точки соединения, имена 8.3,
// пути «\\?\», SUBST и настоящий помощник bin\mu-drop.exe (его собирает cl перед npm test). На других системах — skip.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { execFileSync, execFile } = require("child_process");
const D = require("../../link/drop-target");
const S = require("../../link/send-to-mac");

const WIN = process.platform === "win32";
const EXE = path.join(__dirname, "..", "..", "bin", "mu-drop.exe");
const skip = !WIN ? "только Windows" : !fs.existsSync(EXE) ? "нет bin\\mu-drop.exe (собирается в CI)" : false;

/** Настоящий помощник, но «под курсором» — заданный путь (окно Проводника). */
async function realHelper(t) {
  // Помощник и канал не держат процесс живым (unref) — на время теста держит таймер, иначе ready не дождаться.
  const keep = setInterval(() => {}, 1000);
  t.after(() => clearInterval(keep));
  const h = new D.DropHelper({ exe: EXE });
  t.after(() => h.stop());
  assert.equal(await h.start(), true, "помощник готов");
  return h;
}
const explorerAt = (h, p) => ({ known: h.known, attrs: (x) => h.attrs(x), query: async () => ({ cls: "CabinetWClass", path: p, name: path.win32.basename(p) }) });

/** Папка теста в «Документах» (разрешено) и в AppData\Roaming (запрещено); убираются после теста. */
function places(t, h) {
  const id = `mu-r2-${process.pid}-${crypto.randomBytes(3).toString("hex")}`;
  const docs = h.known.documents;
  fs.mkdirSync(docs, { recursive: true });
  const ok = path.join(docs, id), bad = path.join(process.env.APPDATA, id);
  fs.mkdirSync(ok, { recursive: true }); fs.mkdirSync(bad, { recursive: true });
  t.after(() => { fs.rmSync(ok, { recursive: true, force: true }); fs.rmSync(bad, { recursive: true, force: true }); });
  return { ok, bad };
}

test("Р2-10: точка соединения в «Документах» на AppData — default; обычная папка рядом — folder", { skip, timeout: 60_000 }, async (t) => {
  const h = await realHelper(t);
  const { ok, bad } = places(t, h);
  const link = path.join(ok, "Ярлык"), real = path.join(ok, "Звіти");
  fs.symlinkSync(bad, link, "junction");
  fs.mkdirSync(real);
  assert.equal((await D.resolve({ helper: explorerAt(h, link) })).kind, "default");
  const r = await D.resolve({ helper: explorerAt(h, real) });
  assert.equal(r.kind, "folder");
  assert.equal(r.dir.toLowerCase(), real.toLowerCase());
});

test("Р2-10: короткое имя 8.3 разворачивается до длинного — проверка по настоящему пути", { skip, timeout: 60_000 }, async (t) => {
  const h = await realHelper(t);
  const { ok, bad } = places(t, h);
  // Имя — латиницей: cmd печатает в кодовой странице OEM, кириллица в выводе исказится.
  const longOk = path.join(ok, "Long folder name for eight dot three"), longBad = path.join(bad, "Long folder name for eight dot three");
  fs.mkdirSync(longOk); fs.mkdirSync(longBad);
  const short = (p) => execFileSync("cmd.exe", ["/d", "/s", "/c", `"for %I in ("${p}") do @echo %~sI"`],
    { encoding: "utf8", windowsVerbatimArguments: true }).trim();
  const sOk = short(longOk), sBad = short(longBad);
  if (sOk.toLowerCase() === longOk.toLowerCase() || !sOk.includes("~")) return t.skip("на томе выключены имена 8.3 (fsutil 8dot3name)");
  const r = await D.resolve({ helper: explorerAt(h, sOk) });
  assert.equal(r.kind, "folder");
  assert.equal(r.dir.toLowerCase(), longOk.toLowerCase(), "длинное имя");
  assert.equal((await D.resolve({ helper: explorerAt(h, sBad) })).kind, "default", "8.3 в AppData — всё равно AppData");
});

test("Р2-10: путь «\\\\?\\C:\\…» — как обычный; «\\\\?\\UNC\\…» и GLOBALROOT — default", { skip, timeout: 60_000 }, async (t) => {
  const h = await realHelper(t);
  const { ok, bad } = places(t, h);
  const r = await D.resolve({ helper: explorerAt(h, `\\\\?\\${ok}`) });
  assert.equal(r.kind, "folder");
  assert.equal(r.dir.toLowerCase(), ok.toLowerCase(), "без префикса");
  assert.equal((await D.resolve({ helper: explorerAt(h, `\\\\?\\${bad}`) })).kind, "default");
  assert.equal((await D.resolve({ helper: explorerAt(h, "\\\\?\\UNC\\localhost\\c$\\Users") })).kind, "default");
  assert.equal((await D.resolve({ helper: explorerAt(h, "\\\\?\\GLOBALROOT\\Device\\HarddiskVolume1\\Users") })).kind, "default");
});

test("Р2-10: диск SUBST — проверка по настоящему пути (на AppData — default)", { skip, timeout: 60_000 }, async (t) => {
  const h = await realHelper(t);
  const { ok, bad } = places(t, h);
  const free = "QRSTUVWXYZ".split("").filter((l) => !fs.existsSync(`${l}:\\`));
  if (free.length < 2) return t.skip("нет свободных букв дисков");
  const [a, b] = free;
  execFileSync("subst", [`${a}:`, ok]); execFileSync("subst", [`${b}:`, bad]);
  t.after(() => { try { execFileSync("subst", [`${a}:`, "/d"]); } catch (_) {} try { execFileSync("subst", [`${b}:`, "/d"]); } catch (_) {} });
  fs.mkdirSync(`${a}:\\Звіти`);
  const r = await D.resolve({ helper: explorerAt(h, `${a}:\\Звіти`) });
  assert.equal(r.kind, "folder", "SUBST на «Документы» — их папка");
  assert.equal(r.dir.toLowerCase(), path.join(ok, "Звіти").toLowerCase());
  assert.equal((await D.resolve({ helper: explorerAt(h, `${b}:\\`) })).kind, "default", "SUBST на AppData — default");
});

test("Р2-2, Р2-5: настоящий mu-drop.exe — SID и OneDrive в ready; «s» с адресами (без Sunshine — пусто); send — в канал по SID", { skip, timeout: 60_000 }, async (t) => {
  const h = await realHelper(t);
  assert.match(h.sid, /^S-1-5-/);
  assert.ok("oneDrive" in h.known, "known.oneDrive (может быть пустым)");
  const s = await h.ask("s");
  assert.equal(s.sun, 0, "на CI Sunshine нет");
  assert.deepEqual(s.peers, []);
  assert.equal(await h.sunshine("100.64.0.2"), false);
  // send: канал MU Station по SID получает пути.
  const got = [];
  const server = S.startPipe({ name: S.pipeName(h.sid), onPaths: (p) => got.push(...p) });
  t.after(() => server.close());
  await new Promise((r) => (server.listening ? r() : server.once("listening", r)));
  // Асинхронно: execFileSync держал бы цикл событий, канал этого же процесса не читался бы, а mu-drop ждёт читателя
  // (FlushFileBuffers) — взаимная блокировка.
  await new Promise((res, rej) => execFile(EXE, ["send", "--app", "C:\\нет\\MU Station.exe", "C:\\Users\\u\\Pictures\\a.jpg", "C:\\Users\\u\\b.txt"],
    { timeout: 30_000 }, (e) => (e ? rej(e) : res())));
  const until = Date.now() + 3000;
  while (got.length < 2 && Date.now() < until) await new Promise((r) => setTimeout(r, 50));
  assert.deepEqual(got.sort(), ["C:\\Users\\u\\Pictures\\a.jpg", "C:\\Users\\u\\b.txt"]);
});
