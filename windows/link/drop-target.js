"use strict";
// MU Link §7.2 «Папка под курсором»: файлы, брошенные в окно MU Stream, ложатся в папку ПК, на которую указывает курсор.
// MU Stream ведёт курсор ПК за мышью обычным вводом Moonlight, поэтому ПК смотрит на свой курсор:
// GetCursorPos → WindowFromPoint → корневое окно. Проводник (CabinetWClass) — его папка, рабочий стол (Progman, WorkerW) —
// «Рабочий стол»; иначе и в запретных местах — «default» («С Mac»). Полный путь на Mac не уходит, только имя папки.
// Логика (classify, forbidden, resolve) — чистые функции с тестами; Windows спрашивает постоянный помощник PowerShell
// (без окна, без звука): запускается при первой пробе, живёт минуту без вопросов, отвечает строкой JSON.

const path = require("path");
const fsp = require("fs").promises;
const { spawn } = require("child_process");
const { systemTool } = require("./power-control");

const ANSWER_MS = 1000; // §7.2: не определить за 1 с — «default»
const IDLE_MS = 60_000; // помощник без вопросов минуту — выходит
const KINDS = ["folder", "desktop", "default"];
const DEFAULT = Object.freeze({ kind: "default", dir: null, folder: "" });

// Помощник: на каждую строку stdin — одна строка JSON { cls, path, name, drive, desktop[, error] }.
// Проводник с вкладками (Windows 11): у вкладок одно окно (HWND); активная — та, чьё имя начинает заголовок окна.
const SCRIPT = String.raw`
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -Namespace MU -Name W -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
[DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
[DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
[DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint flags);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
'@
$shell = New-Object -ComObject Shell.Application
while ($null -ne ($line = [Console]::In.ReadLine())) {
  $o = [ordered]@{ cls = ''; path = ''; name = ''; drive = ''; desktop = [Environment]::GetFolderPath('Desktop') }
  try {
    $p = New-Object MU.W+POINT
    if ([MU.W]::GetCursorPos([ref]$p)) {
      $r = [MU.W]::GetAncestor([MU.W]::WindowFromPoint($p), 2)
      $sb = New-Object System.Text.StringBuilder 256
      [void][MU.W]::GetClassName($r, $sb, 256)
      $o.cls = $sb.ToString()
      if ($o.cls -eq 'CabinetWClass') {
        $tb = New-Object System.Text.StringBuilder 512
        [void][MU.W]::GetWindowText($r, $tb, 512)
        $title = $tb.ToString()
        $all = @($shell.Windows() | Where-Object { [int64]$_.HWND -eq $r.ToInt64() })
        $w = $all | Where-Object { $_.LocationName -and $title.StartsWith([string]$_.LocationName) } | Select-Object -First 1
        if (-not $w) { $w = $all | Select-Object -First 1 }
        if ($w) { $f = $w.Document.Folder.Self; $o.path = [string]$f.Path; $o.name = [string]$f.Name }
      }
      $t = if ($o.path) { $o.path } elseif ($o.cls -eq 'Progman' -or $o.cls -eq 'WorkerW') { $o.desktop } else { '' }
      if ($t -match '^[A-Za-z]:\\') { try { $o.drive = [string]([System.IO.DriveInfo]::new($t.Substring(0, 3)).DriveType) } catch { } }
      elseif ($t.StartsWith('\\')) { $o.drive = 'Network' }
    }
  } catch { $o.error = [string]$_.Exception.Message }
  [Console]::Out.WriteLine(($o | ConvertTo-Json -Compress))
  [Console]::Out.Flush()
}
`;

/** Путь файловой системы (буква диска или UNC), а не «Этот компьютер» (`::{GUID}`) и не пусто. */
function isFsPath(p) { return typeof p === "string" && (/^[A-Za-z]:\\/.test(p) || /^\\\\[^\\]+\\[^\\]+/.test(p)); }

const norm = (p) => path.win32.resolve(String(p)).replace(/\\+$/, "").toLowerCase();
const under = (dir, base) => { if (!base) return false; const d = norm(dir), b = norm(base); return d === b || d.startsWith(b + "\\"); };

/**
 * Запретное место? env: { windir, programFiles: [..], programData }; drive — тип диска от помощника ("Fixed", "Network",
 * "Removable", "CDRom", "Ram", "" — не знаем). Папка Windows, Program Files (оба), ProgramData, корень диска, не локальный
 * несъёмный диск → да.
 */
function forbidden(dir, drive, env = {}) {
  if (!isFsPath(dir)) return true;
  if (drive !== "Fixed") return true;
  const parsed = path.win32.parse(path.win32.resolve(dir));
  if (norm(parsed.root) === norm(dir)) return true;
  const sys = [env.windir, ...(env.programFiles || []), env.programData].filter(Boolean);
  return sys.some((b) => under(dir, b));
}

/** Окружение из переменных Windows (для forbidden). */
function envOf(e = process.env) {
  return { windir: e.SystemRoot || e.windir || "C:\\Windows", programFiles: [e.ProgramFiles, e["ProgramFiles(x86)"], e.ProgramW6432].filter(Boolean),
    programData: e.ProgramData || "C:\\ProgramData" };
}

/** Ответ помощника → { kind, dir, folder } без проверок записи (их делает resolve). */
function classify(info) {
  if (!info || info.error) return DEFAULT;
  if (info.cls === "CabinetWClass" && isFsPath(info.path)) {
    return { kind: "folder", dir: info.path, folder: String(info.name || path.win32.basename(info.path) || "").slice(0, 120), drive: info.drive || "" };
  }
  if ((info.cls === "Progman" || info.cls === "WorkerW") && isFsPath(info.desktop)) return { kind: "desktop", dir: info.desktop, folder: "", drive: info.drive || "" };
  return DEFAULT;
}

/** Можно ли писать в папку (без пробной записи: Проводник показал бы мелькнувший файл). */
async function writable(dir) {
  try {
    const st = await fsp.stat(dir);
    if (!st.isDirectory()) return false;
    await fsp.access(dir, require("fs").constants.W_OK);
    return true;
  } catch (_) { return false; }
}

/** Куда лягут файлы сейчас: { kind, dir, folder }. query() — ответ помощника или null; ошибки и запреты — «default». */
async function resolve({ query, env = envOf(), canWrite = writable } = {}) {
  let info = null;
  try { info = await query(); } catch (_) { info = null; }
  const c = classify(info);
  if (c.kind === "default") return DEFAULT;
  if (forbidden(c.dir, c.drive, env)) return DEFAULT;
  if (!(await canWrite(c.dir))) return DEFAULT;
  return { kind: c.kind, dir: c.dir, folder: c.kind === "folder" ? c.folder : "" };
}

/**
 * Постоянный помощник: run — child_process.spawn (в тестах — двойник). Один вопрос в полёте: следующий ждёт.
 * Не ответил за ANSWER_MS — null (и помощник перезапускается при следующем вопросе). Минуту без вопросов — выходит.
 */
class CursorHelper {
  constructor({ run = spawn, platform = process.platform, env = process.env, log = () => {}, answerMs = ANSWER_MS, idleMs = IDLE_MS } = {}) {
    Object.assign(this, { run, platform, env, log, answerMs, idleMs });
    this.child = null; this.buf = ""; this.waiting = null; this.chain = Promise.resolve(); this.idle = null;
  }

  query() {
    const next = this.chain.then(() => this.ask());
    this.chain = next.catch(() => null);
    return next;
  }

  start() {
    if (this.platform !== "win32") return null;
    const script = Buffer.from(SCRIPT, "utf16le").toString("base64");
    let child;
    try {
      child = this.run(systemTool("powershell.exe", this.env), ["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-EncodedCommand", script],
        { windowsHide: true, stdio: ["pipe", "pipe", "ignore"] });
    } catch (e) { this.log(`files: помощник курсора не запустился: ${e && e.message}`); return null; }
    this.buf = "";
    child.stdout.setEncoding?.("utf8");
    child.stdout.on("data", (d) => this.data(String(d)));
    child.on("error", () => this.gone(child));
    child.on("exit", () => this.gone(child));
    return child;
  }

  gone(child) {
    if (this.child !== child) return;
    this.child = null;
    if (this.waiting) { const w = this.waiting; this.waiting = null; w(null); }
  }

  data(text) {
    this.buf += text;
    let i;
    while ((i = this.buf.indexOf("\n")) >= 0) {
      const line = this.buf.slice(0, i).trim();
      this.buf = this.buf.slice(i + 1);
      if (!line || !this.waiting) continue;
      let v = null;
      try { v = JSON.parse(line.replace(/^\uFEFF/, "")); } catch (_) { v = null; }
      const w = this.waiting; this.waiting = null; w(v);
    }
  }

  ask() {
    if (!this.child) this.child = this.start();
    const child = this.child;
    if (!child) return Promise.resolve(null);
    clearTimeout(this.idle);
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        if (this.waiting !== done) return;
        this.waiting = null;
        // Не ответил вовремя — следующий вопрос начнёт с нового помощника (поздний ответ старого не перепутается).
        this.stop();
        resolve(null);
      }, this.answerMs);
      const done = (v) => { clearTimeout(timer); this.armIdle(); resolve(v); };
      this.waiting = done;
      try { child.stdin.write("q\n"); } catch (_) { this.waiting = null; clearTimeout(timer); resolve(null); }
    });
  }

  armIdle() {
    clearTimeout(this.idle);
    this.idle = setTimeout(() => this.stop(), this.idleMs);
    this.idle.unref?.();
  }

  stop() {
    clearTimeout(this.idle);
    const c = this.child;
    this.child = null;
    if (c) { try { c.stdin.end(); } catch (_) {} try { c.kill(); } catch (_) {} }
  }
}

module.exports = { SCRIPT, ANSWER_MS, KINDS, DEFAULT, isFsPath, forbidden, envOf, classify, writable, resolve, CursorHelper };
