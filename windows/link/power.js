"use strict";
// ДБЖ на ПК (MOON-7, docs/mu-link-protocol.md §6.3): Share только ЧИТАЕТ состояние и отдаёт его связанному Mac. При пропаже света
// ПК не выключает (решение 29.11; ручные команды человека с Mac — power-control.js, §6.8): выключением управляет приложение ДБЖ (ViewPower) по своим
// настройкам. Источник — один: ViewPower (если запущен — по факту процесса или его службы на 15178), иначе NUT (upsd на
// 127.0.0.1:3493), иначе ДБЖ как батарея Windows. ViewPower и NUT вместе не работают — оба держат USB ДБЖ.
// Состояние ViewPower — из его же данных монитора: GET http://127.0.0.1:15178/ViewPower/workstatus/reqMonitorData (JSON, без
// входа; так страница монитора ViewPower обновляет себя). Только чтение: настройки, управление и тест батареи не трогаем.
const http = require("http");
const net = require("net");
const i18n = require("../i18n");
const { systemTool } = require("./system-tool");

const VIEWPOWER_PORT = 15178;
const NUT_PORT = 3493;
const VIEWPOWER_HOLD = 3;
/** Опросов подряд, когда монитор ViewPower посреди пропажи вдруг «не знает» (сбой, тайм-аут): держим «на батарее». */
const VIEWPOWER_UNKNOWN_HOLD = 2;
const VIEWPOWER_PATH = "/ViewPower/workstatus/reqMonitorData";
/** Данные ViewPower старше — ДБЖ, видимо, отключили от USB, а служба отдаёт последнее: состояние неизвестно. */
const VIEWPOWER_STALE_MS = 60000;
/** Ответ монитора ~11 КБ; больше — не он. */
const VIEWPOWER_MAX_BYTES = 1 << 20;

// MARK: чтение источников (чистые функции разбора — в тестах)

/** NUT `LIST VAR <ups>` → { source, low, percent, minutesLeft }. ups.status: OL — сеть, OB — батарея, LB — низкий заряд. */
function parseNut(text) {
  const vars = {};
  for (const line of String(text || "").split(/\r?\n/)) {
    const m = /^VAR \S+ (\S+) "(.*)"$/.exec(line.trim());
    if (m) vars[m[1]] = m[2];
  }
  if (!vars["ups.status"]) return null;
  const flags = vars["ups.status"].split(/\s+/);
  const source = flags.includes("OB") ? "battery" : flags.includes("OL") ? "ac" : "unknown";
  const charge = Number.parseInt(vars["battery.charge"], 10);
  const runtime = Number.parseInt(vars["battery.runtime"], 10);
  return { source, low: flags.includes("LB"), percent: Number.isFinite(charge) && charge >= 0 && charge <= 100 ? charge : null,
    minutesLeft: Number.isFinite(runtime) && runtime > 0 ? Math.round(runtime / 60) : null };
}

/** Первый ДБЖ из `LIST UPS`. */
function firstNutUps(text) {
  const m = /^UPS (\S+) /m.exec(String(text || ""));
  return m ? m[1] : null;
}

/**
 * Данные монитора ViewPower (`reqMonitorData`, JSON) → { source, low, percent, minutesLeft } или null (не JSON, "nologin" —
 * на ViewPower поставили пароль, нет `workInfo`). `workInfo.workMode` — английская строка при любом языке интерфейса:
 * «Line mode» — от сети, «Battery mode» — от батареи; «Battery test» (тест батареи), Standby, Fault, Shutdown, «No connection»
 * и незнакомое — неизвестно (ни ложной пропажи, ни ложного возвращения). now — для свежести (`workInfo.currentTime.time`).
 */
function parseViewPower(text, now = Date.now()) {
  let d;
  try { d = typeof text === "string" ? JSON.parse(text) : text; } catch (_) { return null; }
  const w = d && typeof d === "object" ? d.workInfo : null;
  if (!w || typeof w !== "object") return null;
  const unknown = { source: "unknown", low: false, percent: null, minutesLeft: null };
  const at = Number(w.currentTime?.time);
  if (Number.isFinite(at) && Math.abs(now - at) > VIEWPOWER_STALE_MS) return unknown;
  const mode = String(w.workMode || "").toLowerCase();
  // «Battery test» — свет есть, ДБЖ проверяет батарею: не пропажа и не возвращение.
  const testing = /\btest/.test(mode);
  const source = testing ? "unknown" : /\bbattery\b/.test(mode) ? "battery" : /\b(line|eco|bypass)\b/.test(mode) ? "ac" : "unknown";
  if (source === "unknown") return unknown;
  // null и "" — не 0 %: Number(null) === 0.
  const num = (v) => (v == null || String(v).trim() === "" ? NaN : Number(v));
  const charge = num(w.batteryCapacity);
  const percent = Number.isFinite(charge) && charge >= 0 && charge <= 100 ? Math.round(charge) : null;
  const remain = num(w.batteryRemainTime);
  const warnings = (Array.isArray(w.warnings) ? w.warnings : [w.warnings]).map((x) => String(x ?? ""));
  const lowWarning = warnings.some((x) => /bat\w*\W*low|low\W*bat/i.test(x));
  return {
    source,
    low: source === "battery" && (lowWarning || (percent != null && percent <= 20)),
    percent,
    // На сети ViewPower шлёт 0 — это не «осталось 0 мин».
    minutesLeft: source === "battery" && Number.isFinite(remain) && remain > 0 && remain < 10000 ? Math.round(remain) : null,
  };
}

/** ViewPower запущен: процесс с ViewPower в имени (`tasklist /FO CSV /NH`). Настройки ViewPower не читаются. */
function viewPowerInTasklist(csv) {
  return String(csv || "").split(/\r?\n/).some((line) => /^"[^"]*viewpower[^"]*"/i.test(line.trim()));
}

/**
 * ДБЖ как батарея Windows (PowerShell, JSON): { line: PowerLineStatus "Online"|"Offline", batteries: [{ status, charge, runtime }],
 * portable: bool }. Ноутбук — его батарея не ДБЖ (null).
 */
function parseWindowsBattery(json) {
  let d;
  try { d = typeof json === "string" ? JSON.parse(json) : json; } catch (_) { return null; }
  if (!d || d.portable) return null;
  const list = Array.isArray(d.batteries) ? d.batteries : d.batteries ? [d.batteries] : [];
  if (!list.length) return null;
  const b = list[0];
  const source = d.line === "Offline" ? "battery" : d.line === "Online" ? "ac" : "unknown";
  const charge = Number(b.charge);
  const runtime = Number(b.runtime);
  // Win32_Battery.BatteryStatus: 4 — низкий, 5 — критический.
  return { source, low: b.status === 4 || b.status === 5, percent: Number.isFinite(charge) && charge >= 0 && charge <= 100 ? charge : null,
    // EstimatedRunTime 71582788 — «неизвестно» (на сети).
    minutesLeft: Number.isFinite(runtime) && runtime > 0 && runtime < 100000 ? runtime : null };
}

/**
 * Один источник: ViewPower → NUT → Windows. ViewPower держит USB: состояние — из его монитора (vp), без него — из Windows,
 * если ДБЖ там виден; монитор ответил «неизвестно» — так и есть (Windows ДБЖ не видит).
 */
function pickSource({ viewpower, vp, nut, windows }) {
  if (viewpower || vp) {
    const unknown = { source: "unknown", low: false, percent: null, minutesLeft: null };
    return { via: "viewpower", ...(vp && vp.source !== "unknown" ? vp : windows || vp || unknown) };
  }
  if (nut) return { via: "nut", ...nut };
  if (windows) return { via: "windows", ...windows };
  return { via: null, source: "unknown", low: false, percent: null, minutesLeft: null };
}

// MARK: состояние (чистое — время снаружи)

class PowerState {
  constructor() {
    this.sample = pickSource({});
    this.viewpower = false;
    this.batterySince = null;
    /** Опросов подряд без признаков ViewPower: признак держится 3 опроса, чтобы сбой tasklist не сбивал источник. */
    this.viewpowerMisses = 0;
    /** Опросов подряд, когда ViewPower на батарее вдруг ответил «неизвестно» (ревью #262): время на батарее не обнуляем. */
    this.unknownHolds = 0;
  }

  /** Новое показание (poll — из опроса, а не повтор). */
  observe(sample, now, { poll = false } = {}) {
    // Один-два сбоя монитора посреди пропажи — держим последнее «на батарее»: иначе onBatterySec начался бы заново.
    if (poll && sample.via === "viewpower" && sample.source === "unknown" && this.sample.via === "viewpower"
        && this.sample.source === "battery" && this.unknownHolds < VIEWPOWER_UNKNOWN_HOLD) {
      this.unknownHolds++;
      this.viewpowerMisses = 0;
      return;
    }
    this.unknownHolds = 0;
    if (sample.via === "viewpower") { this.viewpower = true; this.viewpowerMisses = 0; }
    else if (poll && this.viewpower && ++this.viewpowerMisses >= VIEWPOWER_HOLD) this.viewpower = false;
    this.sample = this.viewpower && sample.via !== "viewpower" ? { ...sample, via: "viewpower" } : sample;
    if (sample.source === "battery") { if (this.batterySince == null) this.batterySince = now; }
    else this.batterySince = null;
  }

  /** Источник больше не опрашивается — состояние неизвестно. */
  reset() { this.sample = pickSource({}); this.viewpower = false; this.viewpowerMisses = 0; this.unknownHolds = 0; this.batterySince = null; }

  secondsOnBattery(now) { return this.batterySince == null ? null : Math.max(0, Math.round((now - this.batterySince) / 1000)); }

  /** `power` для `status` (§6.3). ДБЖ не найден — как в первой версии, три поля. */
  power(now) {
    const s = this.sample;
    if (!s.via && s.source === "unknown") return { source: "unknown", percent: null, minutesLeft: null };
    const p = { source: s.source, percent: s.percent ?? null, minutesLeft: s.minutesLeft ?? null, via: s.via };
    const on = this.secondsOnBattery(now);
    if (s.source === "battery" && on != null) p.onBatterySec = on;
    if (s.low) p.low = true;
    return p;
  }

  /** Ключ «важных» полей: их смена — `status` сразу (§6.3). */
  key() { return [this.sample.source, !!this.sample.low, this.sample.via || ""].join("|"); }
}

// MARK: опрос Windows (только на win32; в тестах источники подменяются)

/** NUT: LIST UPS → LIST VAR первого ДБЖ. Нет upsd — null, без ошибок. */
function queryNut({ host = "127.0.0.1", port = NUT_PORT, timeout = 1500, connect = net.connect } = {}) {
  return new Promise((resolve) => {
    let buf = "";
    let stage = "ups";
    let done = false;
    const sock = connect({ host, port });
    const finish = (v) => { if (done) return; done = true; clearTimeout(timer); try { sock.destroy(); } catch (_) {} resolve(v); };
    const timer = setTimeout(() => finish(null), timeout);
    sock.on("error", () => finish(null));
    sock.on("connect", () => sock.write("LIST UPS\n"));
    sock.on("data", (d) => {
      buf += d.toString("utf8");
      if (stage === "ups" && /END LIST UPS/.test(buf)) {
        const ups = firstNutUps(buf);
        if (!ups) return finish(null);
        stage = "var"; buf = "";
        sock.write(`LIST VAR ${ups}\n`);
      } else if (stage === "var" && /END LIST VAR/.test(buf)) {
        finish(parseNut(buf));
      } else if (/^ERR /m.test(buf)) finish(null);
    });
  });
}

/** Порт 15178 на петле отвечает — служба ViewPower запущена (страницы не читаем, только соединение). */
function portOpen(port, { host = "127.0.0.1", timeout = 800, connect = net.connect } = {}) {
  return new Promise((resolve) => {
    const sock = connect({ host, port });
    const finish = (v) => { clearTimeout(timer); try { sock.destroy(); } catch (_) {} resolve(v); };
    const timer = setTimeout(() => finish(false), timeout);
    sock.on("connect", () => finish(true));
    sock.on("error", () => finish(false));
  });
}

/**
 * Данные монитора ViewPower на петле. Только 200 с JSON: 302/401 (вход), ошибка, таймаут, чужой ответ — null, без исключений.
 */
function queryViewPower({ host = "127.0.0.1", port = VIEWPOWER_PORT, timeout = 3000, get = http.get, now = () => Date.now() } = {}) {
  return new Promise((resolve) => {
    let done = false;
    let req;
    const finish = (v) => { if (done) return; done = true; clearTimeout(timer); try { req && req.destroy(); } catch (_) {} resolve(v); };
    const timer = setTimeout(() => finish(null), timeout);
    try {
      req = get({ host, port, path: `${VIEWPOWER_PATH}?${now()}`, headers: { Accept: "application/json" }, agent: false }, (res) => {
        if (res.statusCode !== 200) { res.resume(); return finish(null); }
        const chunks = [];
        let size = 0;
        res.on("data", (c) => { size += c.length; if (size > VIEWPOWER_MAX_BYTES) return finish(null); chunks.push(c); });
        res.on("end", () => finish(parseViewPower(Buffer.concat(chunks).toString("utf8"), now())));
        res.on("error", () => finish(null));
      });
      req.on("error", () => finish(null));
    } catch (_) { finish(null); }
  });
}

const PS_BATTERY = [
  "$ErrorActionPreference='SilentlyContinue';",
  "Add-Type -AssemblyName System.Windows.Forms;",
  "$line=[string][System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus;",
  "$b=@(Get-CimInstance Win32_Battery | ForEach-Object { @{status=[int]$_.BatteryStatus; charge=[int]$_.EstimatedChargeRemaining; runtime=[int]$_.EstimatedRunTime} });",
  "$ch=@((Get-CimInstance Win32_SystemEnclosure).ChassisTypes);",
  "$portable=[bool]($ch | Where-Object { @(8,9,10,11,12,14,18,21,30,31,32) -contains $_ });",
  "@{line=$line; batteries=$b; portable=$portable} | ConvertTo-Json -Compress -Depth 3",
].join(" ");

function run(execFile, file, args, timeout = 8000) {
  return new Promise((resolve) => {
    try {
      execFile(file, args, { windowsHide: true, timeout }, (err, stdout) => resolve(err ? null : String(stdout || "")));
    } catch (_) { resolve(null); }
  });
}

/** Одно показание: ViewPower (монитор, процесс или служба) → NUT → батарея Windows. */
async function readSample({ execFile = require("child_process").execFile, platform = process.platform, readViewPower = queryViewPower } = {}) {
  if (platform !== "win32") return pickSource({});
  const [tasks, vpPort, vp, nut, ps] = await Promise.all([
    run(execFile, systemTool("tasklist.exe"), ["/FO", "CSV", "/NH"]),
    portOpen(VIEWPOWER_PORT),
    readViewPower(),
    queryNut(),
    run(execFile, systemTool("powershell.exe"), ["-NoProfile", "-NonInteractive", "-Command", PS_BATTERY]),
  ]);
  const viewpower = viewPowerInTasklist(tasks) || vpPort || !!vp;
  return pickSource({ viewpower, vp, nut: viewpower ? null : nut, windows: ps ? parseWindowsBattery(ps.trim()) : null });
}

/** Строка трея: «ДБЖ: от сети · ViewPower», «ДБЖ: на батарее 1:15 · 64 %». */
function describePower(p) {
  if (p.source === "unknown" && !p.via) return i18n.t("link.ups.notFound");
  const via = { viewpower: "ViewPower", nut: "NUT", windows: "Windows" }[p.via] || "";
  const clock = (s) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
  if (p.source === "ac") return `${i18n.t("link.ups.ac")}${via ? " · " + via : ""}`;
  if (p.source === "battery") {
    const parts = [`${i18n.t("link.ups.battery")}${p.onBatterySec != null ? " " + clock(p.onBatterySec) : ""}`];
    if (p.percent != null) parts.push(`${p.percent} %`);
    if (p.low) parts.push(i18n.t("link.ups.low"));
    return parts.join(" · ");
  }
  return `${i18n.t("link.ups.noData")}${via ? " · " + via : ""}`;
}

module.exports = { PowerState, parseNut, firstNutUps, viewPowerInTasklist, parseViewPower, queryViewPower, parseWindowsBattery, pickSource,
  queryNut, portOpen, readSample, describePower, VIEWPOWER_PORT, VIEWPOWER_PATH, VIEWPOWER_STALE_MS, NUT_PORT };
