// MU Station (до 1.4 — «Mac Utils Share») — компаньон Mac Utils для Windows.
// Окно MU Station (ui/): «Обзор · Функции · Сервер и RDP · Параметры», трей по группам, свои тосты.
// Трансляция экрана по коду и просмотр — своё окно со страницей ретранслятора (та же, что в браузере), приложение добавляет:
// выбор экрана или окна с превью, системный звук (loopback) и автообновление.
// Этап «Сервер» (ПК 24/7 с входом по RDP): трей — ядро (tray.js), автозапуск, сеанс и правила RDP, тихие обновления (server/).
const { app, BrowserWindow, desktopCapturer, ipcMain, session, shell, screen, clipboard, dialog } = require("electron");
const { autoUpdater } = require("electron-updater");
const path = require("path");
const { spawn, execFile } = require("child_process");
const fs = require("fs");
const place = require("./overlay-place");
const monitorsList = require("./displays");
const guard = require("./guard");
const { createShareBar } = require("./share-bar");
const { createSharePeople } = require("./share-people");
const { createShield, parseAffinity } = require("./capture-shield");
const shareEvent = require("./share-event"); // конец просмотра и эфира: тост и закрытие окна
const marks = require("./marks");
const picker = require("./picker");
const shareScreen = require("./share-screen");
const trayCore = require("./tray");
const serverMod = require("./server");
const { keepUserData } = require("./user-data");
const { StationPrefs } = require("./ui/catalog");
const i18n = require("./i18n");

// Папка настроек — прежняя %APPDATA%\Mac Utils Share (user-data.js): до блокировки одного экземпляра и до app ready.
keepUserData(app);

const RELAY = guard.RELAY;
let window = null; // окно трансляции (страница ретранслятора); окно MU Station — ui/window.js
let chosen = null; // { source, audio }
let remoteConnections = null; // модуль «Удалённые подключения» (remote/index.js)
let muLink = null; // MU Link — прямой канал с Mac через Tailscale (link/index.js)
let winter = null; // «Зима» — снег и гирлянда поверх рабочего стола (winter/index.js), по умолчанию выключена
let station = null; // «Сервер»: сеанс Windows, правила RDP, тихие обновления, автозапуск (server/index.js)
let tray = null; // значок в трее (tray.js) — один, группы собирает ui/tray-menu.js
let ui = null; // окно MU Station, трей по группам, тосты, каталог «Функции» (ui/index.js)
let stationPrefs = null; // выключатели каталога и тема окна (ui/catalog.js) — до модулей: MU Link читает их при запуске
let screenPrefs = null; // «Экран трансляции» вкл/выкл (share-screen.js); null — до app ready
let quitReason = null; // почему Share выходит — в mu-link.log и в причину закрытия связи с Mac
let linkLog = () => {}; // журнал MU Link и жизни MU Station (после app ready — %APPDATA%\Mac Utils Share\logs\mu-link.log)
let quitting = false; // before-quit: Share выходит, закрытие окон — не повод «остаться в трее»
let broadcasting = false; // идёт эфир: захват начат и страница не сообщила `stopped`
let nextSource = null; // монитор, выбранный зрителем (switchTo): его отдаст следующий getDisplayMedia страницы
let previousSource = null; // экран до этого переключения: страница не получила поток (switchTo(0)) — возвращаемся на него
let sharePeople = null; // уведомление «Саша показывает экран» (share-people.js)
let shareBar = null; // плашка транслирующего поверх экрана, рисование, значок «Эфир» в трее (share-bar.js)
let barMonitor = null; // { n, until } — монитор, который ведущий сам выбрал на плашке: на него можно перейти и с окна
let pendingNotice = null; // уведомление «‹имя› переключает на монитор N» — ждёт окна меток, как метки
let overlay = null; // прозрачное окно поверх экрана ведущего: метки и рисунки зрителей
let tracker = null; // следит, где транслируемое окно, — метки ложатся точно на него
let audioHelper = null; // звук программ без выбранных (mu-audio.exe capture …)
let audioPending = 0; // байт звука, отправленных странице и ещё не подтверждённых (audio-ack): страница подвисла — не копим
const AUDIO_PENDING_MAX = 96_000; // ≈ 2 с звука 24 кГц моно
// Выбор источника — только по действию ведущего в окне приложения: клик или клавиша, которые Windows прислала окну
// (событие input-event видит только main, страница его не подделает), не раньше показа списка и не дольше USER_ACTION_MS.
// После выбора страница может начать захват (getDisplayMedia) в течение ARM_MS; дальше — только через новый выбор.
const USER_ACTION_MS = 5000, ARM_MS = 30_000;
const USER_INPUT = new Set(["mouseDown", "mouseUp", "rawKeyDown", "keyDown", "keyUp", "char", "gestureTap", "gestureTapDown", "touchStart", "touchEnd", "pointerDown", "pointerUp"]);
let lastInput = 0, inputs = 0; // время последнего клика или клавиши в главном окне и их счётчик
let listed = null; // { ids, inputs } — источники, показанные странице последним `sources`, и счётчик кликов на тот момент
let armedUntil = 0; // до какого времени getDisplayMedia страницы получает выбранный источник
const markRate = marks.createRate();

// Помощник mu-audio.exe (native/mu-audio.cpp): звук отдельных программ и положение окон.
const HELPER = app.isPackaged ? path.join(process.resourcesPath, "mu-audio.exe") : path.join(__dirname, "bin", "mu-audio.exe");
const hasHelper = () => fs.existsSync(HELPER);
// Помощник «Зимы» mu-winter.exe (native/mu-winter.cpp): только рамки окон, мониторы, панели задач и полноэкранный режим.
const WINTER_HELPER = app.isPackaged ? path.join(process.resourcesPath, "mu-winter.exe") : path.join(__dirname, "bin", "mu-winter.exe");
// Помощник файлов mu-drop.exe (native/mu-drop.cpp): папка под курсором, сеанс Sunshine, «Отправить на Mac» через канал.
const DROP_HELPER = app.isPackaged ? path.join(process.resourcesPath, "mu-drop.exe") : path.join(__dirname, "bin", "mu-drop.exe");

// Окно для меток: поверх того, что транслируется (экран или окно), сквозь него кликается.
// В саму трансляцию оно не попадает — иначе зритель видел бы свою метку дважды (свою и в видео).
// Окно меток ставит помощник (place) ровно на ФИЗИЧЕСКИЙ прямоугольник монитора транслируемой области, а странице меток
// область передаётся долями этого монитора (overlay-place.js). Без DIP-арифметики: окно, созданное на мониторе с другим
// масштабом, живёт с DPI основного монитора, и его DIP-границы уводят метки в сторону (журнал 1.1.17: метки левее окна).
// Готовится в начале трансляции, а не по первой метке: иначе первые метки терялись (страница меток ещё грузилась).
let overlayReady = false; // страница меток загружена
let target = null; // транслируемая область, физические пиксели; null — ещё не известна (окно: ждём помощника)
let monitor = null; // физическая рамка монитора этой области: на неё ставится окно меток
let clientRect = null; // клиентская область окна меток, если она не совпадает с рамкой (физические пиксели): доли считаются от неё
let placedOn = null; // монитор, на который окно меток поставлено (ответ помощника получен); null — метки ждут
let placing = null; // монитор, на который окно меток ставится сейчас (ждём помощника)
let placed = null; // где окно меток по словам помощника: { x, y, width, height, dpi }
let affinity = null; // исключение из захвата на окне меток по словам помощника (0x11 — исключено)
let protectOrder = 1; // 1 — защита после setIgnoreMouseEvents, 2 — до него (если первый порядок не встал)
// Метки поверх экрана — только при исключении из захвата, подтверждённом помощником (0x11). Не подтвердилось (старая
// Windows 10 — 0x1, отказ — 0x0, нет помощника) — окно меток не показывается вовсе, метки ведущий видит в окне
// приложения (страница рисует схему): иначе они попадают в видео и зритель видит каждую дважды, со сдвигом.
let marksInVideo = null; // null — ещё не проверено, false — окно меток исключено из захвата, строка — почему нет: метки идут в видео (код для журнала и страницы)
let verifyTimer = null;
const VERIFY_MS = Number(process.env.MU_OVERLAY_VERIFY_MS) || 15_000; // пока окно меток показано, исключение перепроверяется
const overlays = new Set(); // все созданные окна меток: должно жить одно
let protectErr = null, exStyle = null; // что сказал помощник о последней попытке: код ошибки Windows и расширенный стиль окна
let settled = false; // проверка защиты закончилась (исключено или нет): метки больше не ждут
let shielded = false; // защита после показа проверена помощником: до этого метки ждут, чтобы не попасть в видео
let checks = 0; // контрольных сверок рамки окна меток на этом мониторе (не больше MAX_CHECKS — без бесконечных циклов)
let checkTimer = null;
let trackedRect = null; // последняя рамка окна от помощника, физические пиксели
let overlayShown = false;
let sourceHidden = false; // транслируемое окно свёрнуто или скрыто: меток не показываем
const pendingMarks = [];
const EXCLUDE_FROM_CAPTURE = 0x11;
const MONITOR_ONLY = 0x1; // Windows 10 до 2004: вместо исключения окно в захвате чёрное
const CHECK_MS = 500, MAX_CHECKS = 3;

const sharedDisplay = () => place.sharedDisplay(chosen?.source, screen.getAllDisplays(), screen.getPrimaryDisplay());
const physOf = (display) => screen.dipToScreenRect(null, display.bounds);
const monitors = () => screen.getAllDisplays().map(physOf);

// HWND окна меток для помощника (Buffer: 8 байт на x64).
function hwndOf(win) {
  const handle = win.getNativeWindowHandle();
  return String(handle.length >= 8 ? handle.readBigUInt64LE(0) : handle.readUInt32LE(0));
}

// Окна, которых не должны видеть зрители (плашка, инструменты, уведомления): защиту подтверждает помощник.
const shield = createShield((win, done) => (hasHelper() ? runHelper(["protect", hwndOf(win)], (out) => done(parseAffinity(out))) : done(null)), VERIFY_MS);

function runHelper(args, done) {
  execFile(HELPER, args.map(String), { windowsHide: true, timeout: 3000 }, (error, stdout) => done(error ? "" : String(stdout || "")));
}

const rect = (r) => (r ? `${Math.round(r.x)},${Math.round(r.y)},${Math.round(r.width)}x${Math.round(r.height)}` : "-");
const hex = (n) => (n == null ? "-" : `0x${n.toString(16)}`);
const parsePlaced = (out) => {
  const [x, y, width, height, dpi] = out.trim().split(/\s+/).map(Number);
  return width && height ? { x, y, width, height, dpi } : null;
};
const fr = (f) => (f ? [f.fx, f.fy, f.fw, f.fh].map((v) => +v.toFixed(4)).join(";") : "-");

// Числа для разбора, если метки лягут не туда: мониторы, область, окно меток. Без содержимого экрана, имён окон и
// ID устройств: мониторы — номерами по порядку (1…), основной и транслируемый — их номера.
function logPlacement(event) {
  try {
    const file = path.join(app.getPath("logs"), "overlay.log");
    if (fs.existsSync(file) && fs.statSync(file).size > 256 * 1024) fs.rmSync(file);
    const all = screen.getAllDisplays(), primary = screen.getPrimaryDisplay(), shared = sharedDisplay();
    const number = (d) => (d ? all.findIndex((x) => x.id === d.id) + 1 || "-" : "-"); // id — только для сравнения
    const displays = all.map((d, i) => `${i + 1}:${rect(d.bounds)}@${d.scaleFactor}`).join(" ");
    const kind = /^window:/.test(chosen?.source?.id || "") ? "window" : "screen";
    fs.appendFileSync(file, `${new Date().toISOString()} ${event} ${kind} displays=[${displays}] primary=${number(primary)} source=${number(shared)} ` +
      `target=${rect(target)} monitor=${rect(monitor)} phys=${placed ? `${rect(placed)}@${placed.dpi}` : "-"} affinity=${hex(affinity)} order=${protectOrder} err=${protectErr ?? "-"} exstyle=${exStyle == null ? "-" : "0x" + exStyle.toString(16)} ` +
      `marks=${marksInVideo === null ? "-" : marksInVideo || "screen"} overlays=${overlays.size} build=${app.getVersion()} os=${require("os").release()}\n`);
  } catch (_) {}
}

// Строка в overlay.log с меткой времени; файл больше 256 КБ — начинается заново.
function appendOverlayLog(line) {
  try {
    const file = path.join(app.getPath("logs"), "overlay.log");
    if (fs.existsSync(file) && fs.statSync(file).size > 256 * 1024) fs.rmSync(file);
    fs.appendFileSync(file, `${new Date().toISOString()} ${line}\n`);
  } catch (_) {}
}
// Журнал кодера трансляции от страницы (режим hw/sw/jpeg, причина, размер, очередь, ошибки): только коды и числа —
// всё, кроме букв, цифр и знаков разметки, заменяется, длина ограничена. Начало эфира — ещё и сведения о видеокарте.
const PAGE_LOG = /[^A-Za-z0-9 =().:;,_+\-[\]]/g;
function logPage(line) {
  if (typeof line !== "string") return;
  appendOverlayLog(`page ${line.replace(PAGE_LOG, "?").slice(0, 400)}`);
  if (line.startsWith("encoder start")) logGpu();
}
// Почему не работает аппаратное кодирование: видеокарты (вендор, модель — название и PCI-код модели, драйвер; без
// LUID и других ID экземпляра), статусы ускорения Chromium (video_encode, gpu_compositing…), флаги запуска, которые
// могут его отключить, строка рендерера ANGLE (там же Direct3D и версия драйвера), гибридная графика (optimus,
// amdSwitchable) и профили аппаратного кодера, если Chromium их сообщает. Сведения «complete» собираются до 5 с;
// не успели — «basic» (там только вендор и PCI-код модели).
const GPU_VENDORS = { 0x10de: "nvidia", 0x1002: "amd", 0x1022: "amd", 0x8086: "intel", 0x1414: "microsoft", 0x5143: "qualcomm", 0x15ad: "vmware", 0x106b: "apple" };
const GPU_FLAGS = ["disable-gpu", "disable-gpu-compositing", "disable-software-rasterizer", "disable-accelerated-video-encode",
  "disable-accelerated-video-decode", "ignore-gpu-blocklist", "use-angle", "use-gl", "disable-features", "enable-features"];
const GPU_AUX = ["glRenderer", "displayType", "optimus", "amdSwitchable", "inProcessGpu", "sandboxed", "passthroughCmdDecoder"];
const clean = (v, max = 80) => String(v ?? "-").replace(PAGE_LOG, "_").replace(/ /g, "_").slice(0, max);
async function logGpu() {
  try {
    const status = Object.entries(app.getGPUFeatureStatus() || {}).map(([k, v]) => `${clean(k)}=${clean(v)}`).join(" ");
    const flags = GPU_FLAGS.filter((f) => app.commandLine?.hasSwitch(f)).map((f) => `${f}=${clean(app.commandLine.getSwitchValue(f) || "1")}`);
    const info = (await Promise.race([app.getGPUInfo("complete").catch(() => null), new Promise((resolve) => setTimeout(resolve, 5000))])) ||
      (await app.getGPUInfo("basic"));
    const devices = (info?.gpuDevice || []).map((d, i) => `${i + 1}:${GPU_VENDORS[d.vendorId] || "other"}(${hex(d.vendorId)})` +
      ` model=${hex(d.deviceId)} name=${clean(d.deviceString)} driver=${clean(d.driverVendor)}:${clean(d.driverVersion)}${d.active ? " active" : ""}`);
    appendOverlayLog(`gpu devices=[${devices.join(" ") || "-"}] status=[${status || "-"}] flags=[${flags.join(" ") || "-"}] ` +
      `electron=${clean(process.versions.electron)} chrome=${clean(process.versions.chrome)}`);
    const aux = info?.auxAttributes || {};
    const fields = Object.keys(aux).filter((k) => GPU_AUX.includes(k) || /encode/i.test(k))
      .map((k) => `${clean(k)}=${clean(typeof aux[k] === "object" ? JSON.stringify(aux[k]) : aux[k], 300)}`);
    appendOverlayLog(`gpu aux ${fields.join(" ") || "-"}`);
  } catch (_) {}
}

// Разбор метки (первые 10 за трансляцию): точка зрителя `p`, область долями окна меток `fr`, где окно меток по словам
// помощника (`phys`, физические пиксели и DPI) и где страница нарисовала метку, — в долях захваченной области `q`.
// `q` должна совпасть с `p`; совпала, а у зрителя метка не там — захватывается не та область, что мы отслеживаем.
let marksLogged = 0;
function logMark(report) {
  if (marksLogged >= 10 || !overlay || overlay.isDestroyed() || !report) return;
  marksLogged++;
  try {
    const pair = (a) => (a ? a.map((v) => (typeof v === "number" ? +v.toFixed(4) : v)).join(";") : "-");
    const [cx, cy] = report.point || [0, 0];
    // Точка холста → физические пиксели: доля окна меток × его физический размер (DPR страницы не нужен).
    const drawn = placed && report.innerWidth && report.innerHeight
      ? { x: placed.x + (cx / report.innerWidth) * placed.width, y: placed.y + (cy / report.innerHeight) * placed.height } : null;
    const area = report.area;
    const line = `${new Date().toISOString()} mark ${sharedDisplay() ? "screen" : "window"} p=${pair(report.mark)} ` +
      `q=${drawn && target ? pair(place.share(drawn, target)) : "-"} capture=${rect(target)} monitor=${rect(monitor)} ` +
      `phys=${placed ? `${rect(placed)}@${placed.dpi}` : "-"} fr=${fr(report.region)} ` +
      `page=${report.innerWidth}x${report.innerHeight}@${report.dpr} ` +
      `area=${area ? `${Math.round(area.x)},${Math.round(area.y)},${Math.round(area.w)}x${Math.round(area.h)}` : "-"} ` +
      `point=${pair(report.point)} overlay=${rect(overlay.getContentBounds())} affinity=${hex(affinity)} order=${protectOrder}`;
    fs.appendFileSync(path.join(app.getPath("logs"), "overlay.log"), line + "\n");
  } catch (_) {}
}

// По-старому, в DIP Electron (дважды: первый раз Windows считает размер по прежнему монитору).
function placeByDip(mine, want) {
  const bounds = screen.getDisplayMatching(screen.screenToDipRect(null, want)).bounds;
  mine.setBounds(bounds);
  setTimeout(() => { if (!mine.isDestroyed()) mine.setBounds(bounds); }, 50);
}

// Окно меток — на физический прямоугольник монитора. Переезд на монитор с другим DPI Windows сопровождает WM_DPICHANGED,
// и окно получает размер по новому DPI, — поэтому ответ помощника сверяется и при расхождении ставим ещё раз.
// fresh — новый монитор (а не исправление после контрольной сверки): счётчик сверок заново.
function placeOverlay(fresh = true) {
  if (!overlay || overlay.isDestroyed() || !monitor) return;
  const mine = overlay, want = monitor;
  placedOn = null; placing = want;
  if (fresh) { checks = 0; clientRect = null; }
  if (!hasHelper()) {
    placeByDip(mine, want);
    placedOn = want; placing = null; flushMarks();
    return;
  }
  const attempt = (n) => runHelper(["place", hwndOf(mine), want.x, want.y, want.width, want.height], (out) => {
    if (mine !== overlay || mine.isDestroyed() || placing !== want) return; // окно закрыто или ставится уже на другой монитор
    placed = parsePlaced(out);
    if (!place.same(placed, want) && n < 2) return attempt(n + 1);
    placedOn = want; placing = null;
    if (place.same(placed, want)) {
      clientRect = null;
      logPlacement("placed");
      scheduleCheck();
    } else {
      // Помощник окно на монитор не поставил (нет ответа, старый помощник, отказ Windows) — по-старому, в DIP.
      const away = !placed || !place.same(place.monitorOf(placed, monitors()), want);
      if (away) { placeByDip(mine, want); checks = MAX_CHECKS; } // сверять нечего: помощник окно не двигает
      // Система ужала окно (рабочая область без панели задач и т. п.): доли области считаем от фактического
      // прямоугольника окна, иначе метки уедут по вертикали (журнал: 1920x1040 вместо 1920x1080).
      else { clientRect = { x: placed.x, y: placed.y, width: placed.width, height: placed.height }; sendRegion(); }
      logPlacement(away ? "place-dip" : "place-mismatch");
    }
    flushMarks();
  });
  attempt(1);
}

// Самопроверка по ответу страницы: окно меток стоит на мониторе, а клиентская область страницы (innerWidth/Height × DPR)
// меньше — значит у окна осталась рамка или заголовок, и метка ляжет ниже и левее. Тогда доли области считаются от
// фактической клиентской области (заголовок сверху, боковые рамки поровну), в журнал — числа. Допуск: округление DPR.
function checkClient(report) {
  if (!report || !monitor || !place.same(placed, monitor) || !report.innerWidth || !report.innerHeight || !(report.dpr > 0)) return;
  const width = Math.round(report.innerWidth * report.dpr), height = Math.round(report.innerHeight * report.dpr);
  const dw = monitor.width - width, dh = monitor.height - height;
  const tolerance = (size) => Math.max(12, size * 0.01);
  if (Math.abs(dw) <= tolerance(monitor.width) && Math.abs(dh) <= tolerance(monitor.height)) return;
  if (dw < 0 || dh < 0) return; // страница больше окна — не рамка, трогать нечего
  const side = Math.round(dw / 2);
  const next = { x: monitor.x + side, y: monitor.y + Math.max(0, dh - side), width, height };
  if (place.same(clientRect, next)) return;
  clientRect = next;
  appendOverlayLog(`client-mismatch monitor=${rect(monitor)} client=${rect(next)} page=${report.innerWidth}x${report.innerHeight}@${report.dpr}`);
  sendRegion();
}

// Контрольная сверка: Chromium может поменять рамку окна меток уже после ответа помощника (WM_DPICHANGED обработан
// позже, move/resize окна). Через CHECK_MS после постановки или последнего move/resize помощник ставит окно ещё раз и
// сверяет; ушло — ставим заново. Не больше MAX_CHECKS сверок на монитор: без бесконечных циклов.
function scheduleCheck() {
  if (!hasHelper() || checks >= MAX_CHECKS || !overlay || overlay.isDestroyed()) return;
  const mine = overlay;
  clearTimeout(checkTimer);
  checkTimer = setTimeout(() => {
    if (mine !== overlay || mine.isDestroyed() || !overlayShown || placing || !placedOn) return;
    const want = placedOn;
    checks++;
    runHelper(["place", hwndOf(mine), want.x, want.y, want.width, want.height], (out) => {
      if (mine !== overlay || mine.isDestroyed() || placing || placedOn !== want) return;
      // place сама ставит окно на место: сошлось — сверка в журнал (place-check), нет — ставим заново (place-drift).
      const got = parsePlaced(out);
      if (place.same(got, want)) return logPlacement("place-check");
      placed = got;
      logPlacement("place-drift");
      placeOverlay(false);
    });
  }, CHECK_MS);
}

// Исключение из захвата ставит само приложение: SetWindowDisplayAffinity принимает только окна своего процесса.
// Помощник читает, что встало (GetWindowDisplayAffinity читает окно любого процесса). Не 0x11 — второй порядок:
// защита до setIgnoreMouseEvents (тот переписывает расширенный стиль окна), затем снова сквозные клики. И после него
// не 0x11 — метки всё равно показываем (`marksIntoVideo`): ведущая должна их видеть; зрители узнают, что метки идут в видео.
function protectOverlay() {
  const mine = overlay;
  mine.setIgnoreMouseEvents(true);
  mine.setContentProtection(true);
  if (!hasHelper()) return marksIntoVideo("no-helper");
  const check = (order) => runHelper(["protect", hwndOf(mine)], (out) => {
    if (mine !== overlay || mine.isDestroyed()) return;
    const match = /affinity=0x([0-9a-f]+)/i.exec(out);
    affinity = match ? parseInt(match[1], 16) : null;
    protectOrder = order;
    const err = /err=(\d+)/.exec(out), style = /exstyle=0x([0-9a-f]+)/i.exec(out);
    protectErr = err ? Number(err[1]) : null; exStyle = style ? parseInt(style[1], 16) : null;
    if (affinity !== EXCLUDE_FROM_CAPTURE && affinity !== MONITOR_ONLY && order === 1) {
      mine.setIgnoreMouseEvents(false);
      mine.setContentProtection(true);
      mine.setIgnoreMouseEvents(true);
      return check(2);
    }
    if (affinity !== EXCLUDE_FROM_CAPTURE && affinity !== MONITOR_ONLY && order === 2) {
      // Третий порядок: защита на скрытом окне, затем показ (журнал: на показанном окне affinity оставался 0x0 дважды).
      mine.hide();
      mine.setContentProtection(false);
      mine.setContentProtection(true);
      mine.showInactive();
      mine.setIgnoreMouseEvents(true);
      return check(3);
    }
    if (affinity !== EXCLUDE_FROM_CAPTURE) return marksIntoVideo(affinity === MONITOR_ONLY ? "old-windows" : affinity === null ? "no-answer" : "unprotected");
    shielded = true; settled = true;
    setMarksState(false);
    logPlacement("protect");
    scheduleVerify();
    flushMarks();
  });
  check(1);
}

// Исключение не встало: окно меток остаётся на экране — ведущий должен видеть, куда нажимают зрители, — и метки попадают
// в видео. Страница сообщает зрителям (`marks: "video"` в displays), и они свою копию метки не рисуют.
function marksIntoVideo(reason) {
  shielded = false; settled = true;
  clearTimeout(verifyTimer); verifyTimer = null;
  // WDA_MONITOR (старая Windows 10) делает окно в захвате чёрным — снимаем: лучше метка в видео, чем чёрный экран.
  if (affinity === MONITOR_ONLY && overlay && !overlay.isDestroyed()) overlay.setContentProtection(false);
  setMarksState(reason);
  logPlacement("unprotected");
  flushMarks();
}

// Где ведущий видит метки: странице — чтобы знала, идут ли метки в видео (`inVideo`). `covered` — главное окно приложения
// пересекается с транслируемой областью: тогда схема меток на странице сама попала бы в видео, и страница пишет только
// строку «… поставил метку».
let mainCovered = null;
function setMarksState(blocked) {
  if (marksInVideo === blocked) return;
  marksInVideo = blocked;
  sendMarksState();
}
function sendMarksState() {
  if (!window || window.isDestroyed()) return;
  mainCovered = mainWindowCovered();
  window.webContents.send("marks-state", { screen: true, inVideo: !!marksInVideo, reason: marksInVideo || "", covered: mainCovered });
}
// Главное окно (не свёрнутое) пересекается с транслируемой областью — в физических пикселях, как `target`.
// Области ещё нет — считаем, что пересекается (схему не показываем, пока не ясно).
function mainWindowCovered() {
  if (!window || window.isDestroyed() || window.isMinimized()) return false;
  if (!target) return true;
  const r = screen.dipToScreenRect(window, window.getBounds());
  return r.x < target.x + target.width && target.x < r.x + r.width && r.y < target.y + target.height && target.y < r.y + r.height;
}
function coveredChanged() { if (marksInVideo && mainWindowCovered() !== mainCovered) sendMarksState(); }

// Пока окно меток показано, исключение перепроверяется (смена монитора, DPI, перестановка окна Windows его не трогают
// по документации, но проверка дешёвая): ушло — заново оба порядка, не встало — метки только на странице.
function scheduleVerify() {
  clearTimeout(verifyTimer);
  if (!hasHelper() || !overlay || overlay.isDestroyed()) return;
  const mine = overlay;
  verifyTimer = setTimeout(() => {
    if (mine !== overlay || mine.isDestroyed() || !overlayShown || !shielded) return;
    runHelper(["protect", hwndOf(mine)], (out) => {
      if (mine !== overlay || mine.isDestroyed() || !overlayShown || !shielded) return;
      const match = /affinity=0x([0-9a-f]+)/i.exec(out);
      const now = match ? parseInt(match[1], 16) : null;
      if (now === EXCLUDE_FROM_CAPTURE) return scheduleVerify();
      affinity = now;
      logPlacement("protect-lost");
      shielded = false; settled = false;
      protectOverlay();
    });
  }, VERIFY_MS);
  verifyTimer.unref?.(); // проверка не держит приложение (и тесты) живыми
}

// Показ окна меток: показать, поставить на монитор (помощник), исключить из захвата. Метки ждут обоих ответов помощника.
function showOverlay() {
  overlay.showInactive(); overlayShown = true;
  placeOverlay();
  protectOverlay();
}

// Область изменилась: странице меток — где она долями окна; монитор другой — окно меток на него.
function layout() {
  if (!overlay || overlay.isDestroyed() || !target) return;
  if (overlayShown && !place.same(placedOn, monitor) && !place.same(placing, monitor)) placeOverlay();
  sendRegion();
}

function sendRegion() {
  if (!overlay || overlay.isDestroyed() || !overlayReady || !target) return;
  overlay.webContents.send("region", place.fractions(target, clientRect || monitor));
  flushMarks();
}

function flushMarks() {
  if (!overlayReady || !target || (!pendingMarks.length && !pendingNotice)) return;
  if (sourceHidden) { pendingMarks.length = 0; pendingNotice = null; return; }
  if (!overlayShown) showOverlay();
  if (!placedOn || !settled) return;
  for (const mark of pendingMarks.splice(0)) overlay.webContents.send("mark", mark);
  // Уведомление — только если исключение из захвата подтверждено помощником: иначе зрители увидели бы его в картинке
  // (без помощника и на старой Windows 10 о переключении говорит строка «В эфире» на странице).
  if (pendingNotice && affinity === EXCLUDE_FROM_CAPTURE) overlay.webContents.send("notice", pendingNotice);
  pendingNotice = null;
}

// rect — физические пиксели; монитор — тот, где большая часть области (у экрана — он сам).
function setTarget(rect, event) {
  target = rect;
  monitor = place.monitorOf(rect, monitors());
  logPlacement(event);
  layout();
  coveredChanged();
}

// Окно меток — в начале трансляции; область экрана известна сразу, область окна — после первой строки помощника.
function prepareOverlay() {
  // Окно от прошлой трансляции (отказ после выбора источника, перезагрузка страницы) — с его областью и помощником.
  hideOverlay();
  overlayReady = false; overlayShown = false; sourceHidden = false; target = null; monitor = null; trackedRect = null; marksLogged = 0;
  placedOn = null; placing = null; placed = null; clientRect = null; affinity = null; protectErr = null; exStyle = null; protectOrder = 1; shielded = false; settled = false; marksInVideo = null;
  // Окна меток прежних трансляций, если какое-то не закрылось, — закрыть: второе окно с метками было бы в видео.
  for (const old of overlays) if (!old.isDestroyed()) old.close();
  overlays.clear();
  const display = sharedDisplay() || screen.getPrimaryDisplay();
  overlay = new BrowserWindow({
    ...display.bounds,
    show: false, transparent: true, frame: false, resizable: false, movable: false, focusable: false,
    skipTaskbar: true, hasShadow: false, alwaysOnTop: true,
    // Больше рабочей области: иначе окно на весь монитор обрезается по панели задач (1235 → 1196).
    enableLargerThanScreen: true,
    webPreferences: { contextIsolation: true, preload: path.join(__dirname, "overlay-preload.js") },
  });
  const created = overlay;
  overlays.add(created);
  created.on("closed", () => overlays.delete(created));
  overlay.setAlwaysOnTop(true, "screen-saver");
  overlay.setIgnoreMouseEvents(true);
  overlay.on("move", scheduleCheck);
  overlay.on("resize", scheduleCheck);
  overlay.webContents.once("did-finish-load", () => { overlayReady = true; sendRegion(); });
  overlay.loadFile(path.join(__dirname, "overlay.html"));
  if (sharedDisplay()) setTarget(physOf(sharedDisplay()), "screen");
  else trackWindow();
}

// Транслируется окно — держим метки ровно над ним (id источника: «window:<HWND>:0»).
function trackWindow() {
  const match = /^window:(\d+):/.exec(chosen?.source?.id || "");
  if (!match || tracker) return;
  if (!hasHelper()) {
    // Без помощника рамку окна не узнать: метки на весь монитор — лучше, чем ничего, но в журнале видно почему.
    setTarget(physOf(screen.getPrimaryDisplay()), "no-helper");
    return;
  }
  const mine = tracker = spawn(HELPER, ["track", match[1]], { windowsHide: true });
  let rest = "";
  mine.stdout.on("data", (chunk) => {
    if (mine !== tracker) return; // строки остановленного помощника
    const lines = (rest + chunk.toString()).split("\n");
    rest = lines.pop();
    for (const line of lines) {
      if (!overlay || overlay.isDestroyed()) return;
      if (line.startsWith("hidden") || line.startsWith("gone")) { overlay.hide(); overlayShown = false; sourceHidden = true; continue; }
      const [x, y, width, height] = line.trim().split(" ").map(Number);
      if (!width || !height) continue;
      trackedRect = { x, y, width, height };
      sourceHidden = false;
      setTarget(trackedRect, "window");
      flushMarks();
    }
  });
  mine.on("exit", () => { if (tracker === mine) tracker = null; });
}

function hideOverlay() {
  if (tracker) { tracker.kill(); tracker = null; }
  clearTimeout(checkTimer); checkTimer = null;
  clearTimeout(verifyTimer); verifyTimer = null;
  if (overlay && !overlay.isDestroyed()) overlay.close();
  overlay = null; overlayReady = false; overlayShown = false; target = null; monitor = null; trackedRect = null;
  placedOn = null; placing = null; placed = null;
  pendingMarks.length = 0; pendingNotice = null;
}

// Что не идёт зрителям: только программы, отмеченные ведущим («🔇 Звук»), как `shareMutedApps` на Mac; сама MU Station
// исключает помощник. Звонки (UniTalk, Discord, Telegram…) сами не исключаются — зрители слышат весь звук системы.
// Имена — процессы Windows без учёта регистра; дочерние процессы отмеченной программы (Discord.exe) совпадают по имени.
function mutedProcesses(state) {
  const names = state.muted;
  return [...new Set(names.map((n) => n.toLowerCase()))].map((lower) => names.find((n) => n.toLowerCase() === lower));
}

function cleanNames(list) {
  return Array.isArray(list) ? list.filter((m) => typeof m === "string" && /^[^"\\/]{1,120}$/.test(m)).slice(0, 50) : [];
}

function stopAudio() {
  if (audioHelper) { audioHelper.kill(); audioHelper = null; }
}

// «Отправить на Mac» в Проводнике и «Отправить» (link/send-to-mac.js): MU Station.exe --send-to-mac <пути>. Уже запущена —
// пути придут в second-instance; первый запуск — отправим, когда поднимется MU Link (окно при этом не открываем).
const { pathsFromArgv } = require("./link/send-to-mac");
const sendAtStart = pathsFromArgv(process.argv);
let sendEarly = sendAtStart ? [...sendAtStart] : null; // пути, пришедшие до MU Link

if (!app.requestSingleInstanceLock()) app.quit();

// Любое окно приложения: без <webview> и без новых окон (главное окно ставит свой обработчик — внешние ссылки).
app.on("web-contents-created", (_e, contents) => {
  contents.on("will-attach-webview", (event) => event.preventDefault());
  contents.setWindowOpenHandler(() => ({ action: "deny" }));
});

function createWindow() {
  window = new BrowserWindow({
    width: 1200,
    height: 760,
    backgroundColor: "#111111",
    title: `MU Station · ${i18n.t("station.window.broadcast")}`,
    icon: path.join(__dirname, "assets", "icon.png"),
    autoHideMenuBar: true,
    // backgroundThrottling: false — свёрнутое окно не замедляет захват и кодирование кадров трансляции (до 60/с) до ~1 раза в секунду.
    webPreferences: { preload: path.join(__dirname, "preload.js"), contextIsolation: true, sandbox: true, nodeIntegration: false, backgroundThrottling: false },
  });
  // Закрыли окно трансляции — MU Station остаётся в трее (этап «Сервер»: ПК 24/7, MU Link и правила RDP живут без окна;
  // раньше закрытие рвало связь с Mac кодом 1000, бета 1690345). Выйти — «Выйти из MU Station…» в трее. Трея нет — выход.
  // Windows завершает сеанс (выключение, перезагрузка, выход) — причина выхода в журнал.
  window.on("session-end", sessionEnd);
  window.on("closed", () => {
    window = null;
    if (quitting) return; // Share уже выходит (трей, обновление, Windows) — окно закрывается вместе со всем
    // Страницы с эфиром больше нет: метки, звук и выбор источника — как при уходе страницы.
    hideOverlay(); stopAudio(); forgetChoice(); endBroadcast();
    sharePeople?.sync();
    refreshTray();
    if (!stayInTray() && !ui?.isOpen()) return quitWith("закрыто окно трансляции");
    linkLog("share: окно трансляции закрыто — MU Station остаётся в трее");
  });
  // Страница с эфиром ушла (перезагрузка, offline.html, падение): эфира больше нет.
  // Выбор источника новой странице не достаётся.
  window.webContents.on("did-start-navigation", (_e, _url, inPlace, isMainFrame) => {
    if (!isMainFrame || inPlace) return;
    if (broadcasting) { hideOverlay(); stopAudio(); endBroadcast(); }
    forgetChoice();
  });
  window.webContents.on("render-process-gone", () => { hideOverlay(); stopAudio(); forgetChoice(); endBroadcast(); });
  window.webContents.on("did-fail-load", () => endBroadcast());
  // Главное окно двигают, сворачивают — схема меток на странице только когда оно не над транслируемой областью.
  for (const event of ["move", "resize", "minimize", "restore"]) window.on(event, coveredChanged);
  // Клик или клавиша ведущего в окне — для выбора источника (USER_ACTION_MS).
  window.webContents.on("input-event", (_e, input) => { if (USER_INPUT.has(input?.type)) { lastInput = Date.now(); inputs++; } });
  // Страница уходит только на адреса ретранслятора (offline.html → «Повторить» — тоже туда); остальное не открывается.
  const stay = (event, url) => { if (!guard.navigationAllowed(event?.url ?? url)) event.preventDefault(); };
  window.webContents.on("will-navigate", stay);
  window.webContents.on("will-frame-navigate", stay);
  window.webContents.on("will-redirect", stay);
  sharePeople?.sync(); // окно открыто — скрытая страница не нужна
  window.loadURL(RELAY).catch(() => window.loadFile(path.join(__dirname, "offline.html")));
  window.webContents.on("did-fail-load", () => window.loadFile(path.join(__dirname, "offline.html")));
  // Новые окна не открываются; внешние ссылки — в браузере, только https и хосты из guard.EXTERNAL_HOSTS.
  window.webContents.setWindowOpenHandler(({ url }) => {
    if (guard.externalAllowed(url)) shell.openExternal(url);
    return { action: "deny" };
  });
}

// Окна самого приложения (главное, «Удалённые подключения», палитра, HUD, окно меток): Electron 35+ на Windows больше не прячет их
// из desktopCapturer.getSources. В список выбора и в choose они не попадают — главное окно в эфире дало бы картинку в картинке.
const sourceHwnd = (id) => (/^window:(\d+):/.exec(String(id || "")) || [])[1] || null;
function withoutOwnWindows(sources) {
  const own = new Set();
  for (const win of BrowserWindow.getAllWindows?.() || []) {
    try { const hwnd = sourceHwnd(win.getMediaSourceId()); if (hwnd) own.add(hwnd); } catch (_) {}
  }
  return sources.filter((s) => !own.has(sourceHwnd(s.id)));
}

// IPC главного окна — только из кадра страницы ретранслятора (event.senderFrame.url); остальным — отказ (denied).
const relayOnly = (fn, denied) => (event, ...args) => (guard.fromRelay(event) ? fn(event, ...args) : denied);

// Захват «взведён»: ведущий выбрал источник кликом не больше ARM_MS назад или зритель в эфире переключил монитор (switchTo).
const captureArmed = () => !!chosen && (!!nextSource || Date.now() <= armedUntil);

// Выбор закончился (эфир кончился, страница ушла): источник забыт — новый захват только через новый выбор.
function forgetChoice() {
  chosen = null; listed = null; armedUntil = 0;
}

app.whenReady().then(() => {
  // Ретранслятор пускает только приложения Mac Utils — добавляем их метку ко всем запросам к нему
  // (и к странице, и к WebSocket). В обычном браузере трансляции недоступны.
  session.defaultSession.webRequest.onBeforeSendHeaders(
    { urls: ["https://mac-utils-relay.mako-62d.workers.dev/*", "wss://mac-utils-relay.mako-62d.workers.dev/*"] },
    (details, callback) => {
      details.requestHeaders["X-MacUtils-Client"] = "mu-share-1";
      callback({ requestHeaders: details.requestHeaders });
    }
  );

  // Разрешения браузера: всё запрещено, кроме захвата экрана и звука для страницы ретранслятора (guard.permissionAllowed).
  // Камера, чтение буфера обмена, уведомления, геолокация и прочее — нет никому, и своим локальным окнам тоже.
  // getDisplayMedia Electron 44 сначала спрашивает здесь как "media" с пустым mediaTypes и при отказе отвечает странице
  // NotAllowedError «Permission denied», до setDisplayMediaRequestHandler дело не доходит (WINNA-30). Такой запрос
  // проходит, только пока захват «взведён» выбором ведущего (captureArmed) — тот же замок, что ниже.
  session.defaultSession.setPermissionRequestHandler((contents, permission, callback, details) => {
    const armed = captureArmed();
    const allowed = guard.permissionAllowed(permission, details?.requestingUrl || contents?.getURL?.() || "", details, armed);
    if (!allowed && guard.isCaptureRequest(permission, details)) appendOverlayLog(`capture denied reason=${armed ? "origin" : "not-armed"} stage=permission`);
    callback(allowed);
  });
  session.defaultSession.setPermissionCheckHandler((contents, permission, origin, details) =>
    guard.permissionAllowed(permission, details?.requestingUrl || origin || "", details));

  // getDisplayMedia на странице получает то, что ведущий выбрал кликом (choose) не больше ARM_MS назад,
  // или монитор, на который в эфире переключил зритель (switchTo). Иначе — отказ.
  session.defaultSession.setDisplayMediaRequestHandler((request, callback) => {
    if (!captureArmed() || !guard.isRelay(request?.securityOrigin || request?.frame?.url || "")) {
      appendOverlayLog(`capture denied reason=${captureArmed() ? "origin" : "not-armed"} stage=display`);
      return callback(null);
    }
    // Сеанс RDP отключён (окно RDP закрыто): транслировать нечего — Windows не рисует экран без клиента.
    if (station?.rules.broadcastBlocked) { appendOverlayLog("capture denied reason=rdp-disconnected stage=display"); broadcastBlockedNotice(); return callback(null); }
    broadcasting = true;
    ui?.broadcastStarted();
    winter?.setBroadcasting(true, !!chosen?.audio); // эфир со звуком — звук зимы молчит
    // Зритель переключил монитор: тот же эфир, другой экран; окно меток (prepareOverlay) — на него.
    if (nextSource) { previousSource = chosen.source; chosen.source = nextSource; nextSource = null; }
    // Звук без выбранных программ идёт через помощник (mu-audio.exe), а не через общий loopback.
    // Звук отдаём, только если страница его просила, — иначе Chromium отменяет захват.
    // С помощником звук всегда идёт через него — так список «не передавать» можно менять прямо в эфире.
    const audio = chosen.audio && !hasHelper() && request.audioRequested;
    callback(audio ? { video: chosen.source, audio: "loopback" } : { video: chosen.source });
    prepareOverlay();
    shareBar?.begin();
  });

  // Мониторы подключили, отключили или поменяли масштаб — метки снова на нужном экране.
  // Всё в физических пикселях: у окна рамка от помощника та же, у экрана — заново его физическая рамка.
  for (const event of ["display-added", "display-removed", "display-metrics-changed"]) {
    screen.on(event, () => {
      // Странице — список мониторов для зрителей заново.
      if (window && !window.isDestroyed()) window.webContents.send("displays-changed");
      shareBar?.dropDrawing(); // холст стоял по старым границам монитора
      if (!overlay || overlay.isDestroyed()) return;
      // Масштаб монитора сменился — Windows меняет и размер окна меток (WM_DPICHANGED): ставим его заново.
      placedOn = null; placing = null;
      if (sharedDisplay()) setTarget(physOf(sharedDisplay()), event);
      else if (trackedRect) setTarget(trackedRect, event);
    });
  }

  shareBar = createShareBar(require("electron"), {
    t: i18n.t, log: (line) => linkLog(line), theme: () => stationPrefs?.data.theme, file: path.join(app.getPath("userData"), "share-bar.json"),
    icon: path.join(__dirname, "assets", "tray-live.png"),
    command: (command) => { if (window && !window.isDestroyed()) window.webContents.send("bar-command", command); },
    display: sharedDisplay,
    windowMonitor: () => {
      const all = screen.getAllDisplays(), at = monitor && all.find((d) => place.same(physOf(d), monitor));
      return monitorsList.numberOf(at || screen.getPrimaryDisplay(), all);
    },
    monitors: hostMonitors, allowMonitor: (n, windowId = null) => { barMonitor = { n, windowId, until: Date.now() + USER_ACTION_MS }; },
    windows: async () => withoutOwnWindows(await desktopCapturer.getSources({ types: ["window"], thumbnailSize: { width: 0, height: 0 } }))
      .filter((s) => /^window:/.test(s.id || "")).map((s) => ({ id: s.id, name: s.name, on: s.id === chosen?.source?.id })),
    audioApps: () => audioApps(), openWindow: openMainWindow, shield, copyText: (text) => copyText(text),
    notify: (what) => ui?.notify({ key: `station.ev.${what}` }, { kind: "broadcast", group: "station.nav.broadcast" }),
  });
  i18n.onChange(() => shareBar.refresh());

  // sendSync: ответ нужен всегда (иначе страница зависнет), версия — только своим страницам.
  ipcMain.on("version", (event) => { event.returnValue = guard.fromRelay(event) || guard.fromLocal(event, __dirname) ? app.getVersion() : ""; });
  // Кто-то просится смотреть — привлекаем внимание (мигание на панели задач).
  ipcMain.on("attention", relayOnly(() => {
    if (!window || window.isDestroyed()) return;
    if (window.isMinimized()) window.restore();
    window.flashFrame(true);
    window.show();
  }));
  // Метка ждёт, пока окно меток загрузится и станет известна область (не больше 50, иначе старые отбрасываются).
  // Метка пересобирается из проверенных полей (marks.clean: форма, цвет, до 2000 точек), не больше 30 меток в секунду.
  ipcMain.on("mark", relayOnly((_event, raw) => {
    if (!chosen) return;
    const mark = marks.clean(raw);
    if (!mark || !markRate()) return;
    if (!overlay || overlay.isDestroyed()) prepareOverlay();
    pendingMarks.push(mark);
    if (pendingMarks.length > 50) pendingMarks.splice(0, pendingMarks.length - 50);
    flushMarks();
  }));
  // Просмотр или эфир кончился: тост, если окна не видно; ведущий закончил сам — окно просмотра закрывается.
  ipcMain.on("share-event", relayOnly((event, raw) => {
    if (!window || window.isDestroyed() || event.sender !== window.webContents) return;
    const seen = window.isVisible() && !window.isMinimized() && window.isFocused();
    const result = shareEvent.decide(raw, { broadcasting, seen, canClose: stayInTray() || !!ui?.isOpen() });
    if (!result) return;
    if (result.toast) ui?.shareToast(result.toast);
    if (result.close) window.close();
  }));
  ipcMain.on("bar-state", relayOnly((event, state) => { if (window && event.sender === window.webContents) shareBar?.update(state); }));
  ipcMain.on("page-log", relayOnly((event, line) => { if (window && event.sender === window.webContents) logPage(line); }));
  ipcMain.on("stopped", relayOnly(() => {
    nextSource = null; previousSource = null; hideOverlay(); stopAudio();
    forgetChoice();
    endBroadcast();
  }));
  ipcMain.on("overlay-report", (event, report) => {
    if (!overlay || overlay.isDestroyed() || event.sender !== overlay.webContents || !guard.fromLocal(event, __dirname)) return;
    checkClient(report);
    logMark(report);
  });

  // Программы, у которых сейчас есть звук, — для списка «Не передавать звук программ».
  const audioApps = () => new Promise((resolve) => {
    if (!hasHelper()) return resolve(null);
    execFile(HELPER, ["list"], { windowsHide: true, timeout: 5000 }, (error, stdout) => {
      try { resolve(error ? null : JSON.parse(stdout).map((a) => a.name).filter(Boolean)); } catch (_) { resolve(null); }
    });
  });
  ipcMain.handle("audioApps", relayOnly(() => audioApps(), null));

  // Звук всех программ, кроме выбранных: PCM 24 кГц моно — странице, она отправляет зрителям.
  ipcMain.on("startAudio", relayOnly((event) => startAudio(event.sender)));

  // Поменяли список в эфире — перезапускаем захват звука с новым списком.
  ipcMain.on("setMuted", relayOnly((event, muted) => {
    if (!chosen) return;
    chosen.muted = cleanNames(muted);
    if (audioHelper) startAudio(event.sender);
  }));

  ipcMain.on("audio-ack", relayOnly((_event, bytes) => { audioPending = Math.max(0, audioPending - (Number.isFinite(bytes) ? bytes : 0)); }));

  function startAudio(sender) {
    stopAudio();
    audioPending = 0;
    if (!chosen?.audio || !hasHelper()) return;
    const helper = spawn(HELPER, ["capture", ...mutedProcesses(chosen)], { windowsHide: true });
    audioHelper = helper;
    let odd = null;
    audioHelper.stdout.on("data", (chunk) => {
      let data = odd ? Buffer.concat([odd, chunk]) : chunk;
      odd = data.length % 2 ? data.subarray(data.length - 1) : null;
      if (odd) data = data.subarray(0, data.length - 1);
      // Страница не забирает звук (интерфейс завис) — пропускаем, иначе он копится в памяти и приходит пачкой.
      if (data.length && !sender.isDestroyed() && audioPending <= AUDIO_PENDING_MAX) { audioPending += data.length; sender.send("audio", data); }
    });
    helper.on("exit", () => { if (audioHelper === helper) audioHelper = null; });
  }

  // Список для выбора — после клика ведущего («Транслировать»), без снимков экрана и окон: у экрана схема мониторов,
  // у окна значок (picker.js). Снимки не нужны и не запрашиваются (thumbnailSize 0).
  ipcMain.handle("sources", relayOnly(async () => {
    if (Date.now() - lastInput > USER_ACTION_MS) { appendOverlayLog("sources denied reason=no-input"); return []; }
    if (station?.rules.broadcastBlocked) { appendOverlayLog("sources denied reason=rdp-disconnected"); broadcastBlockedNotice(); return []; }
    const sources = withoutOwnWindows(await desktopCapturer.getSources({ types: ["screen", "window"], thumbnailSize: { width: 0, height: 0 } }));
    listed = { ids: new Set(sources.map((s) => s.id)), inputs };
    return picker.entries(sources, screen.getAllDisplays(), screen.getPrimaryDisplay());
  }, []));

  // Выбор — только из показанного списка и только по клику (клавише) ведущего после его показа: страница не может
  // молча выбрать экран. Ведущий и так кликает по плитке в окне приложения — лишнего подтверждения нет.
  // Четвёртый аргумент (прежнее «Не передавать звонки» страницы relay) не читается: исключается только отмеченное.
  ipcMain.handle("choose", relayOnly(async (_event, id, audio, muted) => {
    const now = Date.now();
    const reason = !listed || !listed.ids.has(id) ? "not-listed" : inputs === listed.inputs || now - lastInput > USER_ACTION_MS ? "no-input" : null;
    if (reason) { appendOverlayLog(`choose denied reason=${reason}`); forgetChoice(); return false; }
    const sources = withoutOwnWindows(await desktopCapturer.getSources({ types: ["screen", "window"], thumbnailSize: { width: 0, height: 0 } }));
    const source = sources.find((s) => s.id === id);
    chosen = source ? { source, audio: !!audio, muted: cleanNames(muted) } : null;
    listed = null; armedUntil = source ? now + ARM_MS : 0;
    nextSource = null; previousSource = null;
    return !!source;
  }, false));

  // Мониторы для зрителей (SHARE-PROTOCOL §4.1): номер, основной, физические пиксели, масштаб, место в DIP — без имён
  // и ID устройств. current — номер транслируемого монитора, 0 — транслируется окно (переключать нельзя).
  function hostMonitors() {
    const all = screen.getAllDisplays();
    const list = monitorsList.list(all, screen.getPrimaryDisplay(), physOf);
    const current = /^screen:/.test(chosen?.source?.id || "") ? monitorsList.numberOf(sharedDisplay(), all) : 0;
    return { list, current };
  }
  ipcMain.handle("displays", relayOnly(hostMonitors, { list: [], current: 0 }));

  // Зритель выбрал монитор n: источник запоминается, страница берёт его новым getDisplayMedia. 0 — переключение не
  // состоялось: выбор забывается, а если обработчик getDisplayMedia уже отдал новый экран (и переставил окно меток), а
  // поток страница так и не получила, — источник и окно меток возвращаются на прежний экран.
  // Только в эфире (broadcasting): после эфира переключение не начнёт захват заново.
  ipcMain.handle("switchTo", relayOnly(async (event, n) => {
    nextSource = null;
    if (n === 0) {
      if (previousSource && chosen) {
        chosen.source = previousSource;
        previousSource = null;
        prepareOverlay();
        shareBar?.begin();
      }
      return false;
    }
    previousSource = null;
    // С окна на экран и на другое окно — только по кнопке ведущего на плашке; зритель переключает лишь мониторы.
    const byHost = barMonitor?.n === n && Date.now() <= barMonitor.until, windowId = byHost ? barMonitor.windowId : null;
    barMonitor = null;
    if (!broadcasting || !Number.isInteger(n) || n < 1 || !(byHost || /^screen:/.test(chosen?.source?.id || ""))) return false;
    const sources = await desktopCapturer.getSources({ types: [windowId ? "window" : "screen"], thumbnailSize: { width: 0, height: 0 } });
    const source = windowId ? withoutOwnWindows(sources).find((s) => s.id === windowId) : monitorsList.sourceFor(n, sources, screen.getAllDisplays());
    if (!source || !chosen) return false;
    nextSource = source;
    // Chromium пускает getDisplayMedia только по действию пользователя, а переключение приходит от зрителя по сети:
    // пустой скрипт «с жестом» даёт странице активацию на несколько секунд — её новый getDisplayMedia проходит.
    // Это единственное место, где странице выдаётся активация без действия пользователя; из других обработчиков — нет.
    try { await event?.sender?.executeJavaScript("void 0", true); } catch (_) {}
    return true;
  }, false));

  // Уведомление ведущему о переключении — в окне меток нового монитора (оно исключено из захвата), 4 с.
  ipcMain.on("notice", relayOnly((_event, data) => {
    const notice = monitorsList.notice(data);
    if (!notice || !chosen) return;
    if (!overlay || overlay.isDestroyed()) prepareOverlay();
    // Подписи — на языке интерфейса (окно меток без словаря: текст приходит готовым, имя — только как текст).
    pendingNotice = { ...notice, text: i18n.t("station.notice.switch", { name: notice.name, n: notice.n }), sub: i18n.t("station.notice.viewers") };
    flushMarks();
  }));

  // При запуске открывается окно MU Station («Обзор»); окно трансляции — из раздела «Трансляция» или трея.
  // Запуск автозапуском Windows (--autostart) — без окна: на сервере его некому закрыть, MU Station живёт в трее.
  const userData = app.getPath("userData");
  screenPrefs = new shareScreen.ScreenPrefs(path.join(userData, "share-screen.json"));
  // Обновились с «Mac Utils Share» (настройки уже были) — «Пока вас не было» скажет про новое имя.
  const upgraded = ["mu-link.json", "share-screen.json", "server.json", "remote-connections.json"].some((f) => fs.existsSync(path.join(userData, f)))
    // Очень старая версия без настроек оставила только журналы; в этом запуске в них ещё ничего не писали.
    || ["mu-link.log", "winter.log", "overlay.log"].some((f) => fs.existsSync(path.join(app.getPath("logs"), f)));
  stationPrefs = new StationPrefs(path.join(userData, "station.json"));
  // Новая установка — вопрос «Как вы пользуетесь этим ПК?»; уже стояла — всё как было. До MU Link: он читает выключатели.
  stationPrefs.initSetup(upgraded);
  // Язык интерфейса (i18n/): выбор установщика (install-lang.txt — пишет только ручная установка, тихое обновление нет) →
  // сохранённый → язык Windows (обновились с Mac Utils Share без выбора — иначе русский, как было; новая установка — English).
  // Файл установщика — разовый: прочитали и удалили, дальше язык живёт в station.json.
  i18n.serve(ipcMain);
  let langNote = "";
  {
    const file = path.join(userData, "install-lang.txt");
    let installed = null;
    try { installed = fs.readFileSync(file, "utf8").slice(0, 16); fs.unlinkSync(file); } catch (_) {}
    let locales = [];
    try { locales = app.getPreferredSystemLanguages?.() || []; } catch (_) {}
    if (!locales.length) { try { locales = [app.getLocale()]; } catch (_) {} }
    const { lang, source } = i18n.resolveLang({ saved: stationPrefs.data.lang, installed, upgraded, locales });
    i18n.setLang(lang);
    if (stationPrefs.data.lang !== lang) stationPrefs.set({ lang });
    langNote = source === "saved" ? "" : `ui: язык ${lang} (${source})`;
  }
  // Окно трансляции не перезагружается (эфир): при смене языка — только заголовок; подписи страницы переводит её preload.
  i18n.onChange(() => { try { if (window && !window.isDestroyed()) window.setTitle(`MU Station · ${i18n.t("station.window.broadcast")}`); } catch (_) {} });
  // После тихой установки (server/: ночью или в простое) — тоже без окна: утром человек не найдёт окно, которое не открывал.
  const atLogin = serverMod.launchedAtLogin() || serverMod.consumeQuietStart(userData);
  // «Удалённые подключения» — отдельный модуль (remote/): окно, палитра Ctrl+Alt+A, меню в трее. Его сбой не мешает трансляции.
  // copyText — только для ID TeamViewer, когда подключение не подтвердилось; пароли через буфер не идут. Запись в буфер в Electron 44
  // асинхронная: Promise<boolean>, ошибка — false.
  const copyText = (text) => Promise.resolve().then(() => clipboard.writeText(String(text))).then(() => true, () => false);
  // MU Link: «Связать с Mac…» в трее. Без связанного Mac порт закрыт и ключ не создаётся — Share работает как раньше.
  // Журнал — только шаги и числа: %APPDATA%\Mac Utils Share\logs\mu-link.log.
  // Ротация: больше 1 МБ — в mu-link.old.log (link/logfile.js).
  const linkLogFile = path.join(app.getPath("logs"), "mu-link.log");
  linkLog = (line) => require("./link/logfile").appendLine(linkLogFile, line);
  if (langNote) linkLog(langNote);
  try {
    // helper — mu-audio.exe: он же следит за буфером Windows для общего буфера (clipwatch).
    muLink = require("./link").init(require("electron"), { icon: path.join(__dirname, "assets", "icon.png"), version: app.getVersion(), log: linkLog, helper: HELPER,
      dropHelper: DROP_HELPER,
      appName: "MU Station", onTrayChange: refreshTray, extraStatus: () => station?.extraStatus() ?? null,
      // Каталог «Функции»: общий буфер, файлы, ДБЖ (выключены — Mac получает `off` / `disabled` / «ДБЖ не найден»).
      featureOn: (id) => (ui ? ui.featureOn(id) : stationPrefs.data.features[id] !== false),
      // Новая установка: нашёлся ДБЖ — «ДБЖ для Mac» включается сам, пока человек не решил иначе.
      upsSearch: { wanted: () => stationPrefs.upsWanted, found: () => ui?.upsFound() },
      onFileReceived: (file) => ui?.fileReceived(file),
      // §7.2, §7.3: тосты «Получено с Mac: N файлов → папка», отправка на Mac (раздел «Файлы»), > 2 ГБ — спросить на ПК.
      onFileBatch: (b) => ui?.batchReceived(b), onSendEvent: (e) => ui?.sendEvent(e), onSendRejected: (r) => ui?.sendRejected(r),
      confirmLarge: confirmLargeSend });
    // Mac пришёл или ушёл — правила RDP пересчитываются («RDP с этого Mac»).
    muLink.server?.on?.("state", () => station?.refresh());
  } catch (e) { linkLog(`link: не запустился: ${e && e.message}`); }
  // «Зима»: свой журнал winter.log, свой сбой трансляцию не трогает. Выключена — ни окон, ни помощника, ни таймеров.
  try {
    const winterLogFile = path.join(app.getPath("logs"), "winter.log");
    winter = require("./winter").init(require("electron"), { icon: path.join(__dirname, "assets", "icon.png"), helper: HELPER, winterHelper: WINTER_HELPER,
      log: (line) => require("./link/logfile").appendLine(winterLogFile, line), onTrayChange: refreshTray });
    if (broadcasting) winter.setBroadcasting(true, !!chosen?.audio);
  } catch (e) { linkLog(`winter: не запустилась: ${e && e.message}`); winter = null; }
  shareScreen.logErrors(linkLog);
  shareScreen.watchProcesses(app, linkLog);
  // Окно MU Station, каталог, журнал и тосты (ui/). Модули — по ссылкам: «Сервер» и «Удалённые подключения» ещё впереди.
  try {
    ui = require("./ui").init(require("electron"), { log: linkLog, userData, prefs: stationPrefs, upgraded, appName: "MU Station", version: app.getVersion(),
      icon: path.join(__dirname, "assets", "icon.png"),
      trayIcons: { light: path.join(__dirname, "assets", "tray-light.png"), dark: path.join(__dirname, "assets", "tray-dark.png") },
      execFile, shield, link: () => muLink, server: () => station, winter: () => winter, remote: () => remoteConnections,
      screen: { enabled: () => !!screenPrefs?.enabled, set: setScreen, open: openMainWindow, close: closeBroadcast,
        watch: (id) => sharePeople?.watch(id), mute: (id) => sharePeople?.setMuted(id, true),
        isOpen: () => !!window && !window.isDestroyed(), live: () => broadcasting },
      filesFolder: () => path.join(app.getPath("desktop"), "С Mac"), logsFolder: () => app.getPath("logs"),
      quit: (reason) => (station ? station.requestQuit(reason) : quitWith(reason)), onSessionEnd: sessionEnd });
  } catch (e) { linkLog(`ui: не запустился: ${e && e.message}`); ui = null; }
  // Трей — ядро: группы сверху вниз, сбой группы меню не ломает, «Выйти» есть всегда (tray.js). Создаётся до «Сервера» и
  // «Удалённых подключений»: их подсказки при запуске уже идут в значок (ревью #273); группы читаются лениво.
  try {
    const menu = ui?.menu;
    tray = trayCore.createTray(require("electron"), { icon: ui ? ui.trayIcon() : path.join(__dirname, "assets", "icon.png"), tooltip: "MU Station", log: linkLog,
      onClick: () => (ui ? ui.open("overview") : openMainWindow()),
      sections: menu ? menu.sections : [() => muLink?.trayItems() || [], () => winter?.trayItems() || []],
      core: menu ? menu.core : () => [{ label: i18n.t("station.tray.quit"), click: () => quitWith("«Выйти» в трее") }],
      fallbackQuit: () => quitWith("«Выйти» в трее"),
      notify: ui ? (title, content) => ui.notify(title, content) : undefined });
    ui?.attachTray(tray);
  } catch (e) { linkLog(`tray: не создан: ${e && e.message}`); tray = null; }
  // «Сервер»: сеанс Windows (mu-audio.exe session), правила RDP, тихие обновления, автозапуск. Журнал — mu-link.log.
  try {
    station = serverMod.init(require("electron"), { icon: path.join(__dirname, "assets", "icon.png"), log: linkLog, helper: HELPER,
      peers: () => muLink?.server?.peers?.() || [], broadcasting: () => broadcasting, linked: () => !!muLink?.store?.hasPairs,
      onRules: (r) => { winter?.setSession(r.winter); muLink?.setClipboardViaRdp?.(r.clipboardViaRdp); },
      onSession: (s, before) => ui?.sessionChanged(s, before),
      onStatusChange: () => muLink?.server?.pushStatus?.(), onTrayChange: refreshTray,
      install: (version) => { quitReason ||= `тихое обновление до ${version}`; autoUpdater.quitAndInstall(true, true); },
      quitNow: (reason) => quitWith(reason) });
  } catch (e) { linkLog(`server: не запустился: ${e && e.message}`); station = null; }
  try { ui?.serverReady(); } catch (e) { linkLog(`ui: обновления до ответа: ${e && e.message}`); }
  try {
    remoteConnections = require("./remote").init(require("electron"), { icon: path.join(__dirname, "assets", "icon.png"), copyText,
      externalTray: true, onTrayChange: refreshTray, active: ui ? ui.featureOn("remote") : true,
      notify: (title, content) => (ui ? ui.notify(title, content, { kind: "remote", group: "station.nav.remote" }) : tray?.notify(title, content)) });
  } catch (e) { linkLog(`remote: не запустился: ${e && e.message}`); }
  // Кто начал трансляцию: скрытая страница — не раньше, чем MU Station запустилась.
  sharePeople = createSharePeople({
    file: path.join(app.getPath("userData"), "share-people.json"), log: linkLog,
    // Без значка в трее скрытая страница не дала бы приложению выйти: окон не видно, а процесс живёт.
    enabled: () => !!screenPrefs?.enabled && !quitting && stayInTray(), hasWindow: () => !!window && !window.isDestroyed(),
    announce: (person) => ui?.personLive(person), openWindow: openMainWindow,
    send: (message) => { if (window && !window.isDestroyed()) window.webContents.send("share-people", message); },
    createBackground: createPeoplePage,
  });
  const fromWindow = (event) => !!window && !window.isDestroyed() && event.sender === window.webContents;
  ipcMain.on("share-people", relayOnly((event, list) => sharePeople.update(list, fromWindow(event))));
  ipcMain.on("share-people-live", relayOnly((_event, message) => sharePeople.live(message)));
  ipcMain.on("share-unmute", relayOnly((event, id) => { if (fromWindow(event)) sharePeople.setMuted(id, false); }));
  setTimeout(() => sharePeople.sync(), 10_000).unref?.();
  // Окно MU Station — при обычном запуске; трея нет — и при автозапуске (иначе приложение не достать).
  if (sendEarly) { muLink?.gather(sendEarly); sendEarly = null; }
  if (sendAtStart) { /* запуск из Проводника — без окна */ } else if (ui && (!atLogin || !tray)) ui.open("overview");
  // Нет окна MU Station (ui не поднялся) и трея — окно трансляции, чтобы приложение было видно.
  if (!ui && (!tray || (!atLogin && screenPrefs.enabled))) createWindow();
  linkLog(`share: запуск MU Station ${app.getVersion()}${atLogin ? " (автозапуск)" : ""}, трансляция ${screenPrefs.enabled ? "вкл" : "выкл"}${ui?.isOpen() || window ? "" : " — окно не открыто, MU Station в трее"}`);
  checkForUpdates();
  setInterval(checkForUpdates, 6 * 60 * 60 * 1000);
});

// Повторный запуск (ярлык, «Пуск») — окно MU Station; из Проводника с --send-to-mac — пути в пакет на Mac.
app.on("second-instance", (_e, argv) => {
  const paths = pathsFromArgv(argv);
  if (paths) { if (muLink) muLink.gather(paths); else (sendEarly ||= []).push(...paths); return; }
  if (ui) return ui.open("overview");
  openMainWindow();
});

/** Пакет больше 2 ГБ (§7.3) — подтверждение на ПК. true — отправлять. */
async function confirmLargeSend({ count, total }) {
  const t = i18n.translator(i18n.getLang());
  const size = require("./ui").fmtSize(total, t);
  const r = await dialog.showMessageBox({ type: "question", title: "MU Station", message: t("link.sendToMac.largeTitle", { size }),
    detail: t("link.sendToMac.largeBody", { n: count, size }), buttons: [t("link.sendToMac.largeSend"), t("link.sendToMac.largeCancel")],
    defaultId: 0, cancelId: 1, noLink: true });
  return r.response === 0;
}

// Скрытая страница ретранслятора для уведомлений о начале (share-people.js): без показа и захвата, мост — только люди.
function createPeoplePage(onFail) {
  const page = new BrowserWindow({ width: 400, height: 300, show: false, skipTaskbar: true, title: "MU Station · Люди",
    webPreferences: { preload: path.join(__dirname, "share-people-preload.js"), contextIsolation: true, sandbox: true, nodeIntegration: false,
      // Таймеры скрытого окна не растягиваются: опоздавший опрос дал бы повторное уведомление (GAP_MS в share-people.js).
      backgroundThrottling: false } });
  const stay = (event, url) => { if (!guard.navigationAllowed(event?.url ?? url)) event.preventDefault(); };
  for (const name of ["will-navigate", "will-frame-navigate", "will-redirect"]) page.webContents.on(name, stay);
  let closed = false;
  const fail = () => { if (!closed) onFail(); };
  page.webContents.on("did-fail-load", fail);
  page.webContents.on("render-process-gone", fail);
  Promise.resolve(page.loadURL(`${RELAY}?background`)).catch(fail);
  return { close() { closed = true; if (!page.isDestroyed()) page.close(); } };
}

// Окно трансляции: из раздела «Трансляция», трея («Экран трансляции») или без окна MU Station. Выключена в «Функциях» — нет.
function openMainWindow() {
  if (screenPrefs && !screenPrefs.enabled) return ui?.open("features");
  if (!window || window.isDestroyed()) return app.isReady() && createWindow();
  if (window.isMinimized()) window.restore();
  window.show();
  window.focus();
}
// Windows завершает сеанс (событие — у окон трансляции и MU Station): причина выхода — в журнал, один раз.
function sessionEnd(e) {
  if (quitReason) return;
  quitReason = `Windows завершает сеанс${e?.reasons?.length ? " (" + e.reasons.join(", ") + ")" : ""}`;
  linkLog(`share: ${quitReason}`);
}
function closeBroadcast() { if (window && !window.isDestroyed()) window.close(); }
function refreshTray() { if (ui) ui.refresh(); else tray?.refresh(); }

// Трансляция в отключённом сеансе RDP не начинается: подсказка в трее, не чаще раза в минуту.
let blockedNoticeAt = 0;
function broadcastBlockedNotice() {
  if (Date.now() - blockedNoticeAt < 60_000) return;
  blockedNoticeAt = Date.now();
  if (ui) ui.notify({ key: "station.ev.broadcastBlocked" }, { kind: "broadcast", group: "station.nav.broadcast" });
  else tray?.notify(i18n.t("station.ev.broadcastBlocked.title"), i18n.t("station.ev.broadcastBlocked.body"));
}

app.on("window-all-closed", () => { if (!stayInTray()) quitWith("закрыты все окна"); });

// Остаться в трее, когда главное окно закрыли: см. share-screen.js.
function stayInTray() { return shareScreen.stayInTray({ hasTray: !!tray }); }
function quitWith(reason) { quitReason ||= reason; app.quit(); }
app.on("before-quit", () => {
  if (!quitting) linkLog(`share: выход начат (${quitReason || "Windows, обновление или другое"})`);
  quitting = true;
});

// «Трансляция экрана» в каталоге «Функции»: выкл — окно трансляции закрывается (эфир, если шёл, кончается) и не
// открывается ни из трея, ни из окна MU Station; вкл — снова доступна (окно — по кнопке). Выбор сохраняется.
function setScreen(on) {
  if (!screenPrefs) return;
  screenPrefs.set(on);
  linkLog(`share: трансляция ${on ? "вкл" : "выкл"}`);
  if (!on) closeBroadcast();
  sharePeople?.sync();
  refreshTray();
}
// Выход: секреты «Удалённых подключений» стираются из буфера до конца процесса. Чтение буфера в Electron 44 асинхронное — выход
// откладывается (preventDefault), пока очистка не закончится (не дольше QUIT_WAIT_MS), затем app.quit() ещё раз.
const QUIT_WAIT_MS = 3000;
let disposed = false;
app.on("will-quit", (event) => {
  stopAudio(); hideOverlay();
  if (ui) { try { ui.dispose(); } catch (_) {} ui = null; }
  if (winter) { try { winter.dispose(); } catch (_) {} winter = null; }
  if (station) { try { station.dispose(); } catch (_) {} station = null; }
  if (muLink && !muLink.disposed) {
    muLink.disposed = true;
    linkLog(`share: выход (${quitReason || "Windows, обновление или другое"})`);
    try { muLink.dispose(quitReason || "выход"); } catch (_) {}
  }
  if (disposed || !remoteConnections) { if (!disposed) { tray?.destroy(); tray = null; } return; }
  disposed = true;
  event.preventDefault();
  let cleared;
  try { cleared = Promise.resolve(remoteConnections.dispose()); } catch (_) { cleared = Promise.resolve(); }
  Promise.race([cleared.catch(() => {}), new Promise((resolve) => setTimeout(resolve, QUIT_WAIT_MS))]).then(() => { tray?.destroy(); tray = null; app.quit(); });
});

// Автообновление: новые версии публикуются в релизе «windows-latest» репозитория.
function checkForUpdates() {
  if (!app.isPackaged) return;
  autoUpdater.checkForUpdates().catch(() => {});
}

// Эфир кончился (страница сказала `stopped`) или страница пропала (перезагрузка, ошибка загрузки, падение отрисовки).
function endBroadcast() {
  broadcasting = false;
  barMonitor = null;
  shareBar?.end();
  winter?.setBroadcasting(false);
}

// Обновление без окон (этап «Сервер»): скачанное ставится само, когда никто не работает (server/updates.js) — ночью,
// в простое или по «Обновить сейчас» в трее. Окна «Перезапустить?» больше нет: на ПК без монитора его некому нажать,
// а посреди эфира оно попало бы в трансляцию. Выйти из Share — тоже поставит скачанное (autoInstallOnAppQuit).
autoUpdater.on("update-downloaded", (info) => {
  if (station) station.setUpdate(info);
  else linkLog(`share: скачано обновление ${info?.version} — поставится при выходе`);
});
