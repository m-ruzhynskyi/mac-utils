"use strict";
// MU Link в MU Station: сервер канала (server.js), пункт «Связать с Mac…» в трее и окно с кодом.
// Без связанного Mac порт закрыт, ключ ПК не создаётся, Share работает как раньше. Удалённые функции (блокировка, файлы,
// ссылки, общий буфер) — только связанному Mac (docs/mu-link-protocol.md §6.1). ДБЖ (§6.3) — power-monitor.js: только чтение
// и только при связанном Mac; сам Share при пропаже света ПК не выключает. Перезагрузка, выключение и сон по команде
// человека с Mac — power-control.js (§6.8).
const fs = require("fs");
const path = require("path");
const { spawn } = require("child_process");
const { Identity } = require("./identity");
const { LinkStore } = require("./store");
const { windowsSealer } = require("./sealed-file");
const { LinkServer } = require("./server");
const { PowerMonitor, UpsSearch } = require("./power-monitor");
const { ClipSync, startWatcher } = require("./clip");
const links = require("./links");
const i18n = require("../i18n");
const clipIO = require("./clipboard-io");
const powerControl = require("./power-control");
const { systemTool } = require("./system-tool");
const dropTarget = require("./drop-target");
const filesOut = require("./files-out");
const sendToMac = require("./send-to-mac");

const PRELOAD = path.join(__dirname, "pair-preload.js");
const PAGE = path.join(__dirname, "pair.html");

/** Заблокировать Windows (LockWorkStation). null — получилось, строка — причина. */
function lockWindows(run = spawn, { platform = process.platform, env = process.env } = {}) {
  if (platform !== "win32") return Promise.resolve("unsupported");
  return new Promise((resolve) => {
    let child;
    try { child = run(systemTool("rundll32.exe", env), ["user32.dll,LockWorkStation"], { windowsHide: true, stdio: "ignore" }); } catch (e) { return resolve(String(e.message || e)); }
    child.on("error", (e) => resolve(String(e.message || e)));
    child.on("exit", (code) => resolve(code === 0 ? null : `exit ${code}`));
  });
}

/**
 * Картинка в буфер Windows как изображение (§6.2): одна запись, буфер не держится и не отслеживается.
 * Буфер занят другой программой — 3 попытки с паузой 100 мс, потом `clipboard-busy`. null — положено.
 * Electron 44: `clipboard.write` с `image/png` (writeImage удалён — clipboard-io.js). Настоящая ошибка — в журнал.
 */
async function writeClipboardImage(electron, png, attempts = 3, { log = () => {}, pauseMs = 100, io = clipIO } = {}) {
  const image = electron.nativeImage.createFromBuffer(png);
  if (image.isEmpty()) return "bad-image";
  let last = null;
  for (let i = 0; i < attempts; i++) {
    try {
      await io.writeImagePng(electron, png);
      if (i > 0) log(`clip: картинка в буфер Windows записана с попытки ${i + 1} (до этого: ${last})`);
      return null;
    } catch (e) {
      last = clipIO.reason(e);
      if (i + 1 < attempts) await new Promise((r) => setTimeout(r, pauseMs));
    }
  }
  log(`clip: картинка в буфер Windows не записана после ${attempts} попыток: ${last}`);
  return "clipboard-busy";
}

/** Ключ ПК создаётся при первой нужде (связывание), а не при запуске Share у всех. */
function lazyIdentity(file, options) {
  let id = null;
  const get = () => (id ||= new Identity(file, options));
  return { get problem() { return id ? id.problem : null; }, prepareForPairing: () => get().prepareForPairing(),
    get publicKey() { return get().publicKey; }, sign: (m) => get().sign(m), sign2: (label, th) => get().sign2(label, th) };
}

/** Строки состояния для трея и окна (чистая функция — в тестах). */
function describe(state) {
  const lines = [];
  const online = state.macs.filter((m) => m.online);
  for (const m of state.macs) {
    lines.push(!m.online ? i18n.t("link.tray.macOffline", { name: m.name })
      : m.rtt != null ? i18n.t("link.tray.macOnlineRtt", { name: m.name, rtt: m.rtt }) : i18n.t("link.tray.macOnline", { name: m.name }));
  }
  let problem = null;
  if (state.problem === "tailscale") problem = i18n.t("link.problem.tailscale");
  else if (state.problem) problem = i18n.t("link.problem.norton", { problem: state.problem });
  // Аудит F6: отвязка (или другая правка) не записалась — важнее порта и Tailscale, видно и в трее.
  if (state.unsaved) {
    problem = state.unsaved.revoked.length
      ? i18n.t("link.problem.unpairNotSaved", { name: state.unsaved.revoked.join(", "), error: state.unsaved.error })
      : i18n.t("link.problem.notSaved", { error: state.unsaved.error });
    lines.push(problem);
  }
  // Версия 2: старая Mac Utils — связь без защиты сеанса или отказ; ключ без DPAPI. Видно в трее, в окне и на странице связи.
  const warnings = [];
  for (const m of state.macs) {
    if (m.old === "legacy") warnings.push(i18n.t("link.old.legacy", { name: m.name }));
    if (m.old === "refused") warnings.push(i18n.t("link.old.refused", { name: m.name }));
    if (m.old === "downgrade") warnings.push(i18n.t("link.old.downgrade", { name: m.name }));
  }
  if (state.storage === "locked") warnings.push(i18n.t("link.storage.locked"));
  else if (state.storage === "broken") warnings.push(i18n.t("link.storage.broken"));
  else if (state.storage === "plain") warnings.push(i18n.t("link.storage.plain"));
  lines.push(...warnings);
  if (!problem && warnings.length) problem = warnings.join(". ");
  return { lines, problem, warnings, anyOnline: online.length > 0 };
}

function init(electron, options = {}) {
  const { app, BrowserWindow, ipcMain } = electron;
  const userData = options.userData || app.getPath("userData");
  const log = options.log || (() => {});
  // Выключатели каталога «Функции» MU Station (ui/catalog.js): "clip", "files", "ups". Нет — всё включено, как раньше.
  const featureOn = (id) => { try { return typeof options.featureOn === "function" ? options.featureOn(id) !== false : true; } catch (_) { return true; } };
  // Аудит F12: список пар и ключ ПК — под DPAPI (только Windows).
  const sealer = options.sealer !== undefined ? options.sealer : windowsSealer(electron);
  const store = new LinkStore(path.join(userData, "mu-link.json"), { sealer });
  const identityFile = path.join(userData, "mu-link-identity.json");
  const identity = lazyIdentity(identityFile, { sealer, log });
  // Прежний открытый ключ — под печать сразу, а не при первой связи.
  if (sealer && fs.existsSync(identityFile)) { try { void identity.publicKey; } catch (e) { log(`link: ключ ПК не запечатан: ${e && e.message}`); } }
  const storageState = () => (["locked", "broken"].includes(store.fileState) ? store.fileState
    : identity.problem || (process.platform === "win32" && !sealer ? "plain" : null));
  const storage = storageState();
  if (storage) log(`link: защита файлов ключа — ${{ locked: "файл запечатан, DPAPI недоступна", broken: "файл не расшифрован, копия рядом", plain: "DPAPI недоступна, файлы открыты" }[storage]}`);
  // ДБЖ (§6.3): только чтение состояния для связанного Mac; при пропаже света Share ПК не выключает (решение 29.11).
  const power = new PowerMonitor({ log, paired: () => store.hasPairs,
    pushStatus: () => server.pushStatus(),
    onChange: () => options.onTrayChange?.() });
  // Ссылки с Mac (§6.5): выключатель в трее, по умолчанию вкл.
  const linkPrefs = new links.LinkPrefs(path.join(userData, "links.json"));
  // Общий буфер (§6.4): включает Mac; наблюдатель буфера живёт, только пока синхронизация включена.
  // Electron 44: чтение и запись буфера — Promise (clipboard-io.js).
  const clip = new ClipSync({
    log,
    readText: () => clipIO.readText(electron),
    readImagePng: () => clipIO.readImagePng(electron),
    writeText: (text) => clipIO.writeText(electron, text),
    sendText: (text) => server.sendClipText(text),
    sendImage: (png) => { const img = electron.nativeImage.createFromBuffer(png); const sz = img.getSize(); return server.sendClipImage(png, sz.width, sz.height); },
  });
  let watcher = null;
  // Буфер переносит RDP с этого же Mac (§6.6, server/rules.js): общий буфер MU Link стоит в обе стороны, решение Mac
  // (clip-sync) помнится и возвращается, когда RDP закроют.
  let viaRdp = false, macWants = { on: false, secrets: false };
  const syncClip = (state) => {
    macWants = { on: !!state.on, secrets: !!state.secrets };
    const effective = viaRdp || !featureOn("clip") ? { ...macWants, on: false } : macWants;
    clip.setSync(effective);
    if (effective.on && !watcher && process.platform === "win32") {
      watcher = startWatcher(require("child_process").spawn, (c) => clip.noteChange(c), { helper: options.helper, log, onGiveUp: () => { watcher = null; } });
    }
    if (!effective.on && watcher) { watcher.stop(); watcher = null; }
  };
  function setClipboardViaRdp(on) {
    if (viaRdp === !!on) return;
    viaRdp = !!on;
    log(`link: общий буфер ${viaRdp ? "на паузе — буфер переносит RDP с этого Mac" : "снова по решению Mac — RDP больше не переносит буфер"}`);
    syncClip(macWants);
  }
  // §7.2 «Папка под курсором»: постоянный помощник mu-drop.exe (без окна), прогревается сразу — первый ответ за 1 с.
  const cursor = new dropTarget.DropHelper({ exe: options.dropHelper || null, log });
  cursor.start();
  const canWrite = dropTarget.cachedWritable();
  const server = new LinkServer({ identity, store, storage: storageState, version: options.version || app.getVersion(), lock: () => lockWindows(), log,
    dropTarget: () => dropTarget.resolve({ helper: cursor, canWrite }),
    // Курсор — только пока идёт стрим Sunshine с этого Mac (§7.2): addr — адрес сеанса MU Link.
    streamActive: (addr) => cursor.sunshine(addr),
    filesBatches: path.join(userData, "mu-link-batches.json"),
    // Папка пакета на каждом file-offer проверяется заново, теми же правилами, что и курсор (ревью pc-files №2, Р2-9).
    filesPlaceOk: (dir) => dropTarget.placeOk(dir, { helper: cursor }),
    onFileBatch: (b) => { try { options.onFileBatch?.(b); } catch (_) {} },
    // §6.8: перезагрузка, выключение и сон по команде человека с Mac; «Питание с Mac» в «Функциях» (по умолчанию включено).
    powerControl: (action, { force }) => powerControl.perform(action, { force }),
    powerEnabled: () => featureOn("power"),
    writeImage: async (png) => {
      clip.noteOwnImageWrite();
      const error = await writeClipboardImage(electron, png, 3, { log });
      // Буфер Windows отдаёт картинку перекодированной: запомнить её такой, чтобы не вернуть на Mac (одно короткое чтение).
      let back = null;
      if (!error) { try { back = await clipIO.readImagePng(electron); } catch (e) { log(`clip: картинка с Mac записана, обратное чтение: ${clipIO.reason(e)}`); } }
      clip.noteOwnImageWrite(back);
      return error;
    },
    // «ДБЖ для Mac» выключен — Mac видит «ДБЖ не найден» (§6.3: source unknown), ДБЖ не опрашивается.
    power: () => (featureOn("ups") ? power.power() : null),
    clipText: (text) => clip.receiveText(text), onClipSync: syncClip,
    clipPaused: () => (viaRdp ? "off" : null),
    clipDisabled: () => !featureOn("clip"),
    filesEnabled: () => featureOn("files"),
    app: options.appName,
    onFileReceived: (file) => { try { options.onFileReceived?.(file); } catch (_) {} },
    extraStatus: () => (typeof options.extraStatus === "function" ? options.extraStatus() : null),
    openUrl: (url) => links.openUrl(url, (href, o) => electron.shell.openExternal(href, o), log, linkPrefs),
    // Файлы с Mac (§7.2): «Рабочий стол\С Mac» (рабочий стол может быть в OneDrive — путь берём у Windows).
    filesFolder: () => path.join(app.getPath("desktop"), "С Mac"), filesIndex: path.join(userData, "mu-link-files.json") });
  // Недокачанное старше 7 дней — убрать при запуске и потом раз в час (Mac выключили посреди передачи).
  server.files.cleanup().catch(() => {});
  setInterval(() => server.files.cleanup().catch(() => {}), 3600000).unref?.();
  let win = null;
  const alive = (w) => w && !w.isDestroyed();
  const trusted = (event) => alive(win) && event?.sender === win.webContents;

  const view = () => { const st = server.state; return { ...st, ...describe(st) }; };
  server.on("state", () => {
    if (alive(win)) win.webContents.send("link:state", view());
    options.onTrayChange?.();
  });
  // Связали Mac — опросить ДБЖ сразу (до связывания у друзей ДБЖ не опрашивается).
  server.on("paired", ({ name }) => { log(`link: связан с «${name}»`); if (featureOn("ups")) power.wake(); else upsSearch?.look(); syncExplorer(); });
  server.on("unpaired", () => syncExplorer());

  // ---------- файлы ПК → Mac (§7.3) ----------
  // «Отправить на Mac» в Проводнике: есть, только когда Mac связан и функция включена (каталог «Функции»: sendToMac).
  const explorer = new sendToMac.ExplorerMenu({ exe: process.execPath, launcher: options.dropHelper || null, packaged: !!app.isPackaged, shell: electron.shell, log });
  function syncExplorer() {
    const on = store.hasPairs && featureOn("sendToMac");
    explorer.apply({ on, label: i18n.t("link.sendToMac.menu") }).catch((e) => log(`files-out: Проводник: ${e && e.message}`));
  }
  i18n.onChange?.(() => syncExplorer());
  server.sender.on("event", (e) => { try { options.onSendEvent?.(e); } catch (_) {} });
  server.on("sender", () => { try { options.onSendEvent?.({ type: "state" }); } catch (_) {} });
  // Проводник запускает команду на каждый выделенный файл: mu-drop.exe пишет путь в канал (или второй экземпляр MU Station
  // отдаёт пути сюда) — пока запуски идут, это один пакет.
  const gatherer = new sendToMac.Gatherer((paths) => {
    sendPaths(paths).then((r) => { if (r) options.onSendRejected?.(r); }, (e) => { log(`files-out: ${e && e.message}`); options.onSendRejected?.("io"); });
  });
  // Имя канала — по SID пользователя от помощника (ревью pc-files №2, Р2-5: «bob» и «DOMAIN\bob» не делят канал);
  // помощника нет — по имени пользователя. mu-drop.exe send пробует оба.
  let pipe = null, disposed = false;
  if (process.platform === "win32") {
    Promise.resolve(cursor.ready).then(() => {
      if (disposed) return;
      pipe = sendToMac.startPipe({ name: sendToMac.pipeName(cursor.sid || require("os").userInfo().username), onPaths: (p) => gatherer.add(p), log });
    });
  }
  // Идёт или готовится пакет — новые пути ждут в очереди и уходят следующим пакетом (а не «занято»).
  const pipeline = sendToMac.sendPipeline({ enabled: () => featureOn("sendToMac"), paired: () => store.hasPairs, busy: () => server.sender.busy,
    collect: (paths) => filesOut.collect(paths), warnBytes: filesOut.OUT.warnBytes, confirmLarge: options.confirmLarge,
    sendFiles: (items) => server.sendFiles(items), onResult: (r) => { if (r) options.onSendRejected?.(r); }, log });
  const queue = pipeline.queue;
  server.sender.on("event", (e) => { if (["done", "failed", "cancelled", "unsupported"].includes(e?.type)) setImmediate(() => queue.next()); });
  const sendPaths = pipeline.sendPaths;

  function openWindow() {
    if (!server.pairing.isOpen) server.openPairing();
    if (alive(win)) { if (win.isMinimized()) win.restore(); win.show(); win.focus(); return win; }
    win = new BrowserWindow({ width: 460, height: 560, minWidth: 420, minHeight: 480, title: i18n.t("link.pair.windowTitle"),
      autoHideMenuBar: true, backgroundColor: "#0E1013", icon: options.icon,
      webPreferences: { preload: PRELOAD, contextIsolation: true, sandbox: true, nodeIntegration: false } });
    win.webContents.on?.("will-navigate", (e) => e.preventDefault());
    win.webContents.setWindowOpenHandler?.(() => ({ action: "deny" }));
    win.loadFile(PAGE);
    // Сменили язык — окно перезагружается, preload берёт новый словарь (заголовок окна — <title> страницы, pair.js).
    i18n.reloadOnChange(win);
    // Закрыли окно — код больше не нужен: порт закрывается, если связанных Mac нет.
    win.on("closed", () => { win = null; if (server.pairing.isOpen) server.closePairing(); });
    return win;
  }

  ipcMain.handle("link:state", (e) => (trusted(e) ? view() : null));
  ipcMain.handle("link:newCode", (e) => { if (trusted(e)) server.openPairing(); return trusted(e) ? view() : null; });
  ipcMain.handle("link:unpair", (e, pub) => { if (trusted(e) && typeof pub === "string") server.unpair(pub); return trusted(e) ? view() : null; });
  ipcMain.handle("link:rename", (e, name) => { if (trusted(e)) server.rename(String(name || "")); return trusted(e) ? view() : null; });

  ipcMain.handle("link:allowOld", (e, on) => { if (trusted(e)) server.setAllowOld(on === true); return trusted(e) ? view() : null; });

  function trayItems() {
    const d = describe(server.state);
    return [
      { label: i18n.t("link.tray.pair"), click: openWindow },
      ...d.lines.map((label) => ({ label, enabled: false })),
      // Друг без Mac: в трее только то, что имеет смысл (ревью #229) — ссылки и ДБЖ при связанном Mac.
      ...(store.hasPairs ? [{ label: i18n.t("link.tray.openLinks"), type: "checkbox", checked: linkPrefs.enabled,
        click: () => { linkPrefs.set(!linkPrefs.enabled); log(`link: открытие ссылок с Mac ${linkPrefs.enabled ? "вкл" : "выкл"}`); options.onTrayChange?.(); } }] : []),
      ...powerTrayItems(power, { paired: store.hasPairs }),
    ];
  }

  server.start();
  if (featureOn("ups")) power.start();
  // Новая установка: ДБЖ нашёлся — «ДБЖ для Mac» включается сам (options.upsSearch, ui/index.js). Нет — поиска нет.
  const upsSearch = options.upsSearch ? new UpsSearch({ log, ...options.upsSearch }) : null;
  upsSearch?.start();
  syncExplorer();
  /** Выключатели каталога поменялись: общий буфер и опрос ДБЖ — по ним, Mac узнаёт новое состояние ДБЖ сразу. */
  function applyFeatures() {
    syncClip(macWants);
    syncExplorer();
    if (featureOn("ups")) { power.start(); power.wake(); } else { power.stop(); power.forget(); }
    try { server.pushStatus(); } catch (_) {}
  }
  // Windows сменила питание (свет пропал / вернулся) — опросить ДБЖ сразу (если связан Mac).
  try {
    electron.powerMonitor?.on?.("on-battery", () => { if (featureOn("ups")) power.wake(); else upsSearch?.look(); });
    electron.powerMonitor?.on?.("on-ac", () => { if (featureOn("ups")) power.wake(); else upsSearch?.look(); });
  } catch (_) {}
  return { server, store, power, clip, linkPrefs, trayItems, openWindow, view, setClipboardViaRdp, applyFeatures, get clipboardViaRdp() { return viaRdp; },
    sendPaths, gather: (paths) => gatherer.add(paths), cancelSend: () => server.sender.cancel(), senderState: () => server.senderState(),
    // why — почему Share выходит (в журнал и в причину закрытия связи с Mac).
    dispose(why) { if (why) server.stopWhy = `Share выходит: ${why}`; server.stop(); power.stop(); upsSearch?.stop(); watcher?.stop(); cursor.stop(); disposed = true; try { pipe?.close(); } catch (_) {} } };
}

/** ДБЖ в трее — одна строка состояния, только при связанном Mac (без Mac ДБЖ не опрашивается). Выключения в Share нет. */
function powerTrayItems(power, { paired = false } = {}) {
  if (!paired) return [];
  return [{ type: "separator" }, { label: power.line(), enabled: false }];
}

module.exports = { init, lockWindows, describe, lazyIdentity, writeClipboardImage, powerTrayItems };
