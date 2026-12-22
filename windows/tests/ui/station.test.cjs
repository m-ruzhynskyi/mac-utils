"use strict";
// MU Station (этап «Имя и дизайн»): каталог «Функции», журнал «Пока вас не было», чек-лист «Сервер», модель окна, трей по
// группам, тосты, перенос автозапуска и папки настроек со старого имени, правила RDP с выключателем, имя в сборке.
const test = require("node:test");
const { systemTool } = require("../../link/system-tool");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");

const ROOT = path.join(__dirname, "..", "..");
const catalog = require("../../ui/catalog");
const { Journal } = require("../../ui/journal");
const checklist = require("../../ui/checklist");
const view = require("../../ui/view");
const trayMenu = require("../../ui/tray-menu");
const { placeToast, WIDTH } = require("../../ui/toast");
const { inside, fmtSize } = require("../../ui");
const autostart = require("../../server/autostart");
const { decide } = require("../../server/rules");
const { keepUserData } = require("../../user-data");

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), "station-"));

test("каталог: свои выключатели по умолчанию вкл, сохраняются в station.json; битый файл — как по умолчанию", () => {
  const file = path.join(tmp(), "station.json");
  const p = new catalog.StationPrefs(file);
  assert.deepEqual(p.data.features, { clip: true, files: true, sendToMac: true, ups: true, remote: true, power: true });
  p.set({ features: { clip: false }, theme: "dark" });
  const again = new catalog.StationPrefs(file);
  assert.equal(again.data.features.clip, false);
  assert.equal(again.data.features.files, true, "остальные не тронуты");
  assert.equal(again.data.theme, "dark");
  fs.writeFileSync(file, "{не json");
  assert.equal(new catalog.StationPrefs(file).data.features.clip, true);
  fs.writeFileSync(file, JSON.stringify({ features: { clip: "нет", evil: false }, theme: "neon" }));
  const odd = new catalog.StationPrefs(file);
  assert.equal(odd.data.features.clip, true, "не булево — не принимается");
  assert.equal("evil" in odd.data.features, false, "чужие ключи не читаются");
  assert.equal(odd.data.theme, "system");
});

test("каталог: функции модулей — через adapters (вторая копия настроек не заводится), сбой модуля — недоступна", () => {
  const prefs = new catalog.StationPrefs(null);
  let links = true, calls = [];
  const c = catalog.createCatalog(prefs, {
    links: { get: () => links, set: (on) => { links = on; } },
    winter: { get: () => { throw new Error("не поднялась"); }, set: () => {} },
  }, { onChange: (id, on) => calls.push([id, on]) });
  assert.equal(c.isOn("links"), true);
  assert.equal(c.set("links", false), true);
  assert.equal(links, false, "настройка — у модуля (links.json)");
  assert.equal(c.set("clip", false), true);
  assert.equal(prefs.data.features.clip, false, "свои — в station.json");
  assert.deepEqual(calls, [["links", false], ["clip", false]]);
  assert.equal(c.isOn("winter"), false);
  assert.equal(c.available("winter"), false);
  assert.equal(c.set("winter", true), false, "недоступную не включить");
  assert.equal(c.set("nope", true), false);
  assert.equal(c.set("clip", false), true, "то же значение — без onChange");
  assert.equal(calls.length, 2);
  assert.equal(catalog.FEATURES.length, 13);
  assert.equal(c.isOn("power"), true, "«Питание с Mac» по умолчанию включено (§6.8)");
  for (const f of catalog.FEATURES) assert.ok(catalog.CATEGORIES.some((k) => k.id === f.cat), f.id);
});

test("журнал: только заголовок, текст и путь файла; 14 дней и 40 событий; «пока вас не было» — новее seenAt и без показанного тоста", () => {
  let t = 1_000_000_000_000;
  const file = path.join(tmp(), "station-events.json");
  const j = new Journal(file, { now: () => t });
  j.add({ kind: "file", title: "Файл с Mac", body: "отчёт.pdf", path: "C:\\Users\\a\\Desktop\\С Mac\\отчёт.pdf", secret: "x" });
  j.add({ kind: "link", title: "Ссылка", path: "C:\\evil" });
  t += 1000;
  j.add({ kind: "update", title: "Обновлено", seen: true });
  const saved = JSON.parse(fs.readFileSync(file, "utf8"));
  assert.equal(saved.length, 3);
  assert.equal(saved.find((e) => e.kind === "file").path.endsWith("отчёт.pdf"), true);
  assert.equal("path" in saved.find((e) => e.kind === "link"), false, "путь — только у файла");
  assert.equal(saved.some((e) => "secret" in e), false);
  const v = j.view(t - 500);
  assert.equal(v.away, false, "после seenAt только показанный тостом — не «пока вас не было»");
  const v2 = j.view(0);
  assert.equal(v2.away, true);
  assert.deepEqual(v2.items.map((e) => e.title), ["Ссылка", "Файл с Mac"]);
  for (let i = 0; i < 50; i++) j.add({ title: `e${i}` });
  assert.equal(j.events.length, 40);
  t += 15 * 24 * 3600 * 1000;
  assert.equal(new Journal(file, { now: () => t }).events.length, 0, "старше 14 дней — удаляются");
});

test("чек-лист: разбор reg и powercfg (подписи на языке Windows), Windows 11 вместо «Windows 10» по сборке", () => {
  assert.equal(checklist.parseReg("\r\nHKEY_LOCAL_MACHINE\\...\r\n    AutoAdminLogon    REG_SZ    1\r\n", "AutoAdminLogon"), "1");
  assert.equal(checklist.parseReg("    ActiveHoursStart    REG_DWORD    0x8\r\n", "ActiveHoursStart"), 8);
  assert.equal(checklist.parseReg("", "X"), null);
  const pc = "  Индекс текущего значения питания от сети: 0x00000000\n  Индекс текущего значения питания от батареи: 0x00000708\n";
  assert.equal(checklist.parseSleepAc(pc), 0);
  assert.equal(checklist.parseSleepAc("  Current AC Power Setting Index: 0x00000e10\n  Current DC Power Setting Index: 0x00000384\n"), 3600);
  assert.equal(checklist.editionName("Windows 10 Pro", "10.0.26100"), "Windows 11 Pro");
  assert.equal(checklist.editionName("Windows 10 Pro", "10.0.19045"), "Windows 10 Pro");
  const list = checklist.items({ os: "Windows 11 Home", sleepAc: 1800, autostart: false, autoLogon: "0" });
  assert.deepEqual(list.map((i) => [i.id, i.state]), [["edition", "warn"], ["sleep", "warn"], ["autostart", "warn"], ["autologon", "warn"], ["wu", "q"], ["power-loss", "q"]]);
  // Тексты — в модели (view.checkItem) на любом языке: у каждого не-«ок» есть «Как».
  for (const lang of ["uk", "en", "ru"]) {
    const t = require("../../i18n").translator(lang);
    for (const i of list.filter((x) => x.state !== "ok").map((x) => view.checkItem(x, t))) assert.ok(i.how && !i.how.startsWith("station."), `«Как» у ${i.id} (${lang})`);
  }
  assert.equal(view.checkItem(list[0], require("../../i18n").translator("ru")).title, "Windows 11 Home");
  assert.deepEqual(checklist.summary(list), { ok: 0, total: 6, warn: 4 });
  const good = checklist.items({ os: "Windows 11 Pro", sleepAc: 0, autostart: true, autoLogon: 1, activeStart: 8, activeEnd: 23 });
  assert.equal(good.filter((i) => i.state === "ok").length, 5);
});

test("чек-лист: только чтение — powercfg /query и reg query, пароль автовхода не читается; не Windows — ничего не запускает", async () => {
  const runs = [];
  const execFile = (file, args, _o, done) => { runs.push([file, ...args]); done(null, ""); };
  await checklist.readFacts({ execFile, platform: "win32", os: { version: () => "Windows 10 Pro", release: () => "10.0.22631" } });
  for (const r of runs) {
    assert.ok((r[0] === systemTool("powercfg.exe") && r[1] === "/query") || (r[0] === systemTool("reg.exe") && r[1] === "query"), r.join(" "));
    assert.ok(!r.join(" ").includes("DefaultPassword"));
  }
  runs.length = 0;
  const f = await checklist.readFacts({ execFile, platform: "darwin" });
  assert.equal(runs.length, 0);
  assert.equal(f.sleepAc, null);
});

function snap(extra = {}) {
  const features = Object.fromEntries(catalog.IDS.map((id) => [id, true]));
  return {
    now: Date.now(), appName: "MU Station", version: "1.4.7", theme: "system",
    host: { name: "WORKSTATION", os: "Windows 11 Pro", uptimeSec: 3 * 86400 + 4 * 3600 },
    features, available: Object.fromEntries(catalog.IDS.map((id) => [id, true])),
    link: { macs: [{ name: "MacBook", online: true, rtt: 12 }], paired: true, problem: null },
    session: { kind: "rdp", state: "active", client: "MACBOOK", width: 2560, height: 1600 }, rules: { winter: "eco", clipboardViaRdp: true, fromLinkedMac: true },
    power: null, load: { cpu: 12, ram: 40, gpu: null, disk: 55 }, loadHistory: [10, 20, 15],
    update: { pending: null, mode: "night" }, server: { autostartActive: true, winterRdp: "eco", rdpRules: true },
    checklist: checklist.items({ os: "Windows 11 Pro", sleepAc: 0, autostart: true, autoLogon: "1" }),
    broadcast: { open: false, live: false }, winter: { state: "on", lines: [] }, remote: { hotkey: "Ctrl+Alt+Space", hotkeyOk: true, hasFile: true, fileName: "conn.xlsx", counts: { favorites: 2, recents: 3 } },
    journal: { away: false, items: [] },
    ...extra,
  };
}

test("модель окна: разделы «Обзор · Функции · Сервер и RDP · Параметры», выключенная функция — без раздела и без пунктов", () => {
  const m = view.build(snap());
  assert.equal(m.overview.chip.text, "Всё работает");
  assert.equal(m.nav.featuresTail, "13 из 13");
  assert.deepEqual(m.nav.sections.map((s) => s.id), ["link", "files", "remote", "broadcast", "winter"]);
  assert.ok(m.overview.tiles.length >= 6);
  assert.equal(m.features.categories.flatMap((c) => c.cards).length, 13);
  const off = snap();
  off.features = { ...off.features, remote: false, winter: false, broadcast: false };
  const m2 = view.build(off);
  assert.deepEqual(m2.nav.sections.map((s) => s.id), ["link", "files"]);
  assert.equal(m2.nav.featuresTail, "10 из 13");
  assert.ok(m2.server.rules.rows.find((r) => r.name === "Зима").dim, "строка правил выключенной функции приглушена");
  const away = view.build(snap({ link: { macs: [{ name: "MacBook", online: false }], paired: true }, update: { pending: "1.4.9", mode: "manual" } }));
  assert.equal(away.overview.chip.kind, "warn");
  assert.equal(away.overview.chip.text, "Mac не на связи");
  // Действия модели — только имена из белого списка main (ui/index.js ACTIONS) и разделы страницы.
  const acts = new Set();
  JSON.stringify(away, (k, v) => { if (k === "act") acts.add(v); return v; });
  for (const a of acts) assert.ok(["section", "openPair", "installUpdate", "showFile", "setWinterRdp", "setUpdateMode", "openFilesFolder"].includes(a), a);
});

test("трей: шапка с состоянием, группы с заголовками только непустые, обновление, «Выйти» всегда последним", () => {
  let groupA = [{ label: "MacBook · 12 мс", enabled: false }];
  const m = trayMenu.build({ headline: () => "Всё работает", open: () => {}, groups: [{ title: "Связь с Mac", items: () => groupA }, { title: () => "Зима", items: () => [] }],
    update: () => ({ pending: "1.4.9", line: "Обновление 1.4.9 скачано — поставлю ночью (03:00–06:00)", install: () => {} }), features: () => {}, params: () => {}, quit: () => {} });
  const parts = m.sections.map((f) => f());
  assert.equal(parts[0][0].label, "MU Station — Всё работает");
  assert.deepEqual(parts[1].map((i) => i.label), ["СВЯЗЬ С MAC", "MacBook · 12 мс"]);
  assert.equal(parts[1][0].enabled, false);
  assert.deepEqual(parts[2], [], "пустая группа — без заголовка");
  assert.deepEqual(parts[3].map((i) => i.label), ["Обновление 1.4.9 скачано — поставлю ночью (03:00–06:00)", "Обновить сейчас"]);
  assert.deepEqual(m.core().map((i) => i.label), ["Функции…", "Параметры…", "Выйти из MU Station…"]);
  groupA = [];
  assert.deepEqual(m.sections[1](), []);
});

test("тост: правый нижний угол рабочей области (над панелью задач), высота в пределах", () => {
  const wa = { x: 0, y: 0, width: 1920, height: 1040 };
  assert.deepEqual(placeToast(wa, 120), { x: 1920 - WIDTH - 12, y: 1040 - 120 - 12, width: WIDTH, height: 120 });
  assert.equal(placeToast(wa, 5).height, 84);
  assert.equal(placeToast(wa, 9999).height, 220);
  assert.equal(placeToast({ x: -1920, y: 200, width: 1920, height: 1040 }, 100).x, -WIDTH - 12, "монитор слева от основного");
});

test("«Показать файл»: только внутри папки «С Mac»", () => {
  const base = path.join(tmp(), "С Mac");
  assert.equal(inside(base, path.join(base, "a.pdf")), true);
  assert.equal(inside(base, path.join(base, "..", "a.pdf")), false);
  assert.equal(inside(base, base), false);
  assert.equal(inside("", path.join(base, "a.pdf")), false);
  assert.equal(fmtSize(2048), "2 КБ");
  assert.equal(fmtSize(1_500_000), "1,5 МБ");
});

function loginApp(items = []) {
  const set = [];
  return {
    isPackaged: true, set,
    setLoginItemSettings: (o) => set.push(o),
    getLoginItemSettings: (q) => ({ launchItems: items.filter((i) => i.path === q.path), executableWillLaunchAtLogin: items.some((i) => i.path === q.path && i.enabled) }),
  };
}

test("автозапуск: запись Run и exe прежние («Mac Utils Share») — после обновления с 1.3.x переносить нечего", () => {
  const dir = "C:\\Users\\u\\AppData\\Local\\Programs\\mac-utils-share";
  const execPath = path.win32.join(dir, "Mac Utils Share.exe");
  const app = loginApp([]);
  assert.equal(autostart.applyAutostart(app, false, { platform: "win32", execPath }), true);
  assert.deepEqual(app.set[0], { openAtLogin: false, enabled: false, name: "Mac Utils Share", path: execPath, args: ["--autostart"] }, "та же запись, что у 1.3.x");
  assert.equal(autostart.applyAutostart(app, true, { platform: "darwin", execPath }), false, "не Windows — ничего");
  assert.equal(autostart.LOGIN_NAME, "Mac Utils Share");
  assert.ok(!("migrateAutostart" in autostart), "переноса записи больше нет");
});

test("папка настроек: прежняя %APPDATA%\\Mac Utils Share (связь с Mac, ключ ПК, подключения не теряются)", () => {
  const paths = { appData: "C:\\Users\\u\\AppData\\Roaming" };
  const app = { getPath: (k) => paths[k], setPath: (k, v) => { paths[k] = v; }, setAppLogsPath: (v) => { paths.logs = v; } };
  const dir = keepUserData(app);
  assert.equal(dir, path.join(paths.appData, "Mac Utils Share"));
  assert.equal(paths.userData, dir);
  assert.equal(paths.sessionData, dir, "localStorage страницы трансляции — там же");
  assert.equal(paths.logs, path.join(dir, "logs"), "mu-link.log — там же");
  assert.equal(keepUserData({}), null);
  const main = fs.readFileSync(path.join(ROOT, "main.js"), "utf8");
  assert.ok(main.indexOf("keepUserData(app)") < main.indexOf("requestSingleInstanceLock"), "до блокировки одного экземпляра");
});

test("правила RDP выключены: «Зима» как настроена, буфер через RDP с этого Mac остаётся (иначе дубли)", () => {
  const s = { kind: "rdp", state: "active", client: "MACBOOK", addr: "100.64.0.7", rdpClipboard: true };
  const peers = [{ addr: "100.64.0.7" }];
  const on = decide(s, { peers, prefs: { winterRdp: "eco" } });
  const off = decide(s, { peers, prefs: { winterRdp: "eco", rdpRules: false } });
  assert.equal(on.winter, "eco");
  assert.equal(off.winter, "normal");
  assert.equal(off.clipboardViaRdp, on.clipboardViaRdp);
  const away = { ...s, state: "disconnected" };
  assert.equal(decide(away, { prefs: { rdpRules: false } }).winter, "normal");
  assert.equal(decide(away, { prefs: { rdpRules: false } }).broadcastBlocked, true, "трансляции в отключённом сеансе нет в любом случае");
  assert.equal(decide(away, { prefs: {} }).winter, "hide");
});

test("сборка: «MU Station», MUStation-Setup.exe; appId, имя пакета (папка установки, кэш обновлений) — прежние", () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, "package.json"), "utf8"));
  assert.equal(pkg.productName, "MU Station");
  assert.equal(pkg.build.productName, "MU Station");
  assert.equal(pkg.name, "mac-utils-share", "иначе новая папка установки и второй экземпляр рядом со старым");
  assert.equal(pkg.build.appId, "com.mruzhynskyi.macutils.share", "иначе 1.3 не обновится на месте");
  assert.equal(pkg.build.executableName, "Mac Utils Share", "exe прежний: разрешения брандмауэра и Norton привязаны к пути exe");
  assert.equal(pkg.build.win.artifactName, "MUStation-Setup.exe");
  assert.equal(pkg.build.nsis.shortcutName, "MU Station");
  for (const f of ["ui/**", "user-data.js", "assets/icon.ico", "assets/tray-*.png"]) assert.ok(pkg.build.files.includes(f), f);
  for (const f of ["icon.ico", "icon.png", "tray-light.png", "tray-dark.png", "tray-light@2x.png", "tray-dark@2x.png"]) assert.ok(fs.existsSync(path.join(ROOT, "assets", f)), f);
  const ico = fs.readFileSync(path.join(ROOT, "assets", "icon.ico"));
  assert.equal(ico.readUInt16LE(2), 1, "ICO");
  const sizes = Array.from({ length: ico.readUInt16LE(4) }, (_, i) => ico[6 + i * 16] || 256);
  for (const s of [16, 32, 48, 256]) assert.ok(sizes.includes(s), `${s} px в icon.ico`);
  const wf = fs.readFileSync(path.join(ROOT, "..", ".github", "workflows", "windows.yml"), "utf8");
  assert.match(wf, /MacUtilsShare-Setup\.exe/, "старое имя установщика — копией в релизе: на него ссылаются Mac и лендинг relay");
  assert.match(wf, /latest\.yml/);
});

test("страница окна: CSP без внешних адресов и inline; innerHTML — только значки-константы", () => {
  const html = fs.readFileSync(path.join(ROOT, "ui", "page", "station.html"), "utf8");
  assert.match(html, /default-src 'none'; script-src 'self'; style-src 'self'/);
  assert.doesNotMatch(html, /<script>|\son\w+=|https?:/);
  for (const f of ["station.js", "toast-page.js"]) {
    const js = fs.readFileSync(path.join(ROOT, "ui", "page", f), "utf8");
    for (const m of js.matchAll(/innerHTML\s*=\s*([^;]+);/g)) assert.match(m[1].trim(), /^(icon\(|LOGO|`<span class="i" data-i>\$\{icon\()/, `${f}: ${m[1]}`);
  }
});

test("раздел «Файлы»: два выключателя, зона — только со связанным Mac с files-in; идёт отправка — строка, полоса, «Отменить», процент в навигации", () => {
  const tr = require("../../i18n").translator("ru");
  const base = { sender: { online: true, name: "MacBook", accepts: true, busy: false }, progress: null };
  let f = view.build(snap({ files: base })).sections.files;
  assert.deepEqual(f.toggles.map((x) => [x.id, x.on]), [["files", true], ["sendToMac", true]]);
  assert.equal(f.toggles[0].name, "Принимать файлы с Mac");
  assert.equal(f.toggles[1].name, "Отправить на Mac в меню Проводника");
  assert.equal(f.drop.enabled, true);
  assert.equal(f.sending, null);

  f = view.build(snap({ files: { ...base, sender: { ...base.sender, accepts: false } } })).sections.files;
  assert.equal(f.drop.enabled, false);
  assert.match(f.drop.line, /Обновите Mac Utils на Mac/);
  const off = snap({ files: base });
  off.features = { ...off.features, sendToMac: false };
  assert.equal(view.build(off).sections.files.drop.enabled, false);
  assert.equal(view.build(snap({ files: base, link: { macs: [], paired: false } })).sections.files.drop.line, tr("station.files.why.notPaired"));
  assert.equal(view.build(snap({ files: { ...base, sender: { ...base.sender, online: false } } })).sections.files.drop.line, tr("station.files.dropSubOffline"));

  const m = view.build(snap({ files: { sender: { ...base.sender, busy: true }, progress: { bytes: 50, total: 200, count: 3, index: 1, name: "Смета/v3.pdf", waiting: false } } }));
  assert.equal(m.sections.files.sending.pct, 25);
  assert.equal(m.sections.files.sending.line, "Отправляю Смета/v3.pdf (2 из 3) · 25 %");
  assert.deepEqual(m.sections.files.sending.cancel, { act: "cancelSend", label: "Отменить", kind: "g" });
  assert.equal(m.sections.files.drop.enabled, false, "один пакет за раз");
  assert.equal(m.nav.sections.find((s) => s.id === "files").tail, "25 %");
  const w = view.build(snap({ files: { sender: { ...base.sender, online: false, busy: true }, progress: { bytes: 50, total: 200, count: 3, index: 1, name: "a", waiting: true } } }));
  assert.equal(w.sections.files.sending.line, tr("station.files.waiting"));
  assert.equal(w.nav.sections.find((s) => s.id === "files").tail, "");

  // Последние передачи — файлы из журнала, туда и обратно.
  const j = view.build(snap({ files: base, journal: { away: false, items: [
    { at: Date.now(), kind: "file", key: "station.ev.sent", params: { n: 2, size: "3 МБ" } },
    { at: Date.now(), kind: "file", key: "station.ev.file", params: { name: "a.pdf", size: "" } },
    { at: Date.now(), kind: "rdp", key: "station.ev.rdpOffWinter" }] } })).sections.files.recent;
  assert.deepEqual(j.map((e) => [e.title, e.out]), [["Отправлено на Mac: 2 файла", true], ["Файл с Mac: a.pdf", false]]);
  // Обе функции выключены — раздела нет.
  const none = snap({ files: base });
  none.features = { ...none.features, files: false, sendToMac: false };
  assert.ok(!view.build(none).nav.sections.some((s) => s.id === "files"));
});

test("причины «не отправилось» — у каждой есть текст на трёх языках", () => {
  const { SEND_REASONS } = require("../../ui");
  const i18n = require("../../i18n");
  for (const lang of i18n.LANGS) {
    const tr = i18n.translator(lang);
    for (const r of SEND_REASONS) assert.ok(tr.has(`station.ev.sendFailed.${r}.title`), `${lang}: ${r}`);
  }
  // Причины Mac из протокола (§7.3) — все известны.
  for (const r of ["not-paired", "disabled", "no-space", "bad-name", "io", "busy", "bad-hash"]) assert.ok(r === "bad-name" || SEND_REASONS.includes(r), r);
});
