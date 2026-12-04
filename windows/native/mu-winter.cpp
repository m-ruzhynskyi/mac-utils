// mu-winter.exe — помощник «Зимы» в Mac Utils Share (Windows 10 2004+). Только прямоугольники и номера: заголовков
// и содержимого окон не читает (ТЗ «Зимы» 4.2).
//   watch   → в stdout строки JSON — снимок окон, когда что-то изменилось (события SetWinEventHook + опрос 4 раза в секунду):
//             {"w":[[hwnd,pid,x,y,w,h,flags],…],      окна спереди назад, физические пиксели, рамка DWMWA_EXTENDED_FRAME_BOUNDS;
//                                                     flags: 1 — поверх всех, 2 — развёрнуто, 4 — скрыто от захвата,
//                                                     8 — вспомогательное (tool window)
//              "m":[[x,y,w,h,dpi],…],                 мониторы (физические пиксели)
//              "bars":[[x,y,w,h],…],"autohide":0|1,"centered":0|1,  панели задач (основная и на других мониторах)
//              "qu":N,                                SHQueryUserNotificationState: 2 — полный экран, 3 — игра (D3D), 4 — презентация
//              "fg":pid,                              процесс окна впереди
//              "names":{"pid":"имя.exe",…}}           имена exe — только для исключений в настройках (без путей)
//             Из stdin: «ignore <hwnd> …» — свои окна оверлея (их нет ни среди кромок, ни среди заслонок); «alt 1» / «alt 0» —
//             сообщать ли, зажат ли Alt (Alt-клик по сугробу лепит снеговика): тогда отдельные строки {"alt":1} / {"alt":0}
//             при смене (опрос GetAsyncKeyState раз в 16 мс, без перехвата клавиатуры); «mic 1» / «mic 0» — сообщать ли, занят ли
//             микрофон (звук зимы молчит на созвоне): строки {"mic":1} / {"mic":0} при смене, опрос раз в секунду того же
//             реестра, что читает «Параметры › Конфиденциальность › Микрофон» (LastUsedTimeStop = 0 — пишет сейчас); сам
//             микрофон не открывается. «idle 1» / «idle 0» — зима на паузе: опрос раз в 500 мс вместо 16 мс (события окон
//             по-прежнему копятся и уходят на следующем тике). Строки {"sun":0|1} — идёт ли сеанс Sunshine (см. sunshineSession),
//             раз в 2 с и сразу при старте. Пустая строка или закрытый stdin — выход.
//   wallpaper get              → {"m":[["id","путь",x,y,w,h],…]} — обои каждого монитора (IDesktopWallpaper), чтобы вернуть прежние
//   wallpaper set <id|*> <путь> → поставить обои на монитор (или на все: *) с заполнением; ответ {"ok":1} или {"ok":0,"hr":N}.
//             Вызывается только по явному действию пользователя («Поставить на все экраны», «Вернуть прежние»).
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shellscalingapi.h>
#include <shobjidl.h>
#include <winsock2.h>
#include <ws2tcpip.h>  // ws2ipdef.h: без него iphlpapi.h не объявляет таблицы IPv6 (MIB_UDP6TABLE_OWNER_PID)
#include <iphlpapi.h>
#include <tlhelp32.h>
#include <cstdio>
#include <cwchar>
#include <string>
#include <vector>
#include <map>
#include <set>
#include <mutex>

#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "shcore.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "iphlpapi.lib")

#ifndef EVENT_OBJECT_CLOAKED
#define EVENT_OBJECT_CLOAKED 0x8017
#define EVENT_OBJECT_UNCLOAKED 0x8018
#endif

static DWORD g_ownPid = 0;
static volatile LONG g_altWanted = 0;
static volatile LONG g_curWanted = 0;  // «cur 1»: присылать позицию курсора (вместо глобального хука мыши в Share)
static volatile LONG g_micWanted = 0;
static volatile LONG g_idle = 0;

// Пишет ли кто-то с микрофона сейчас: у программы в ConsentStore\microphone (и в NonPackaged) LastUsedTimeStop = 0
// при ненулевом LastUsedTimeStart. Только чтение HKCU, без открытия устройства.
static bool micKeyBusy(HKEY parent, const wchar_t* sub, bool recurseNonPackaged) {
  HKEY k;
  if (RegOpenKeyExW(parent, sub, 0, KEY_READ, &k) != ERROR_SUCCESS) return false;
  bool busy = false;
  wchar_t name[512];
  for (DWORD i = 0; !busy; i++) {
    DWORD len = 512;
    if (RegEnumKeyExW(k, i, name, &len, nullptr, nullptr, nullptr, nullptr) != ERROR_SUCCESS) break;
    if (recurseNonPackaged && wcscmp(name, L"NonPackaged") == 0) { busy = micKeyBusy(k, name, false); continue; }
    ULONGLONG start = 0, stop = 1;
    DWORD sz = sizeof(start);
    if (RegGetValueW(k, name, L"LastUsedTimeStart", RRF_RT_REG_QWORD, nullptr, &start, &sz) != ERROR_SUCCESS) continue;
    sz = sizeof(stop);
    if (RegGetValueW(k, name, L"LastUsedTimeStop", RRF_RT_REG_QWORD, nullptr, &stop, &sz) != ERROR_SUCCESS) continue;
    busy = start != 0 && stop == 0;
  }
  RegCloseKey(k);
  return busy;
}

static bool micBusy() {
  return micKeyBusy(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\microphone", true);
}
static DWORD g_mainThread = 0;
static std::mutex g_ignoreLock;
static std::set<HWND> g_ignore;
static volatile LONG g_dirty = 1;
// Имя exe по pid; pid может достаться новому процессу — запись сверяется по времени создания (не чаще раза в 2 с).
struct ExeEntry { std::string name; ULONGLONG created = 0; DWORD checked = 0; };
static std::map<DWORD, ExeEntry> g_names;

static std::string jsonEscape(const std::string& s) {
  std::string out;
  for (char c : s) {
    if (c == '"' || c == '\\') { out += '\\'; out += c; }
    else if ((unsigned char)c < 0x20) out += ' ';
    else out += c;
  }
  return out;
}

// Имя exe процесса без пути (для «Не класть снег на окна программ» и «Пауза, когда впереди»). Не получилось — пусто.
static ULONGLONG processCreated(HANDLE h) {
  FILETIME c, e, k, u;
  if (!GetProcessTimes(h, &c, &e, &k, &u)) return 0;
  return ((ULONGLONG)c.dwHighDateTime << 32) | c.dwLowDateTime;
}

static const std::string& exeName(DWORD pid) {
  DWORD now = GetTickCount();
  auto it = g_names.find(pid);
  if (it != g_names.end()) {
    if (now - it->second.checked < 2000) return it->second.name;
    HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    ULONGLONG created = h ? processCreated(h) : 0;
    if (h) CloseHandle(h);
    if (created && created == it->second.created) { it->second.checked = now; return it->second.name; }
    g_names.erase(it);  // процесс сменился (или ушёл) — имя читаем заново
  }
  std::string name;
  ULONGLONG created = 0;
  HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (h) {
    created = processCreated(h);
    wchar_t buf[MAX_PATH * 2];
    DWORD len = (DWORD)(sizeof(buf) / sizeof(buf[0]));
    if (QueryFullProcessImageNameW(h, 0, buf, &len)) {
      const wchar_t* base = wcsrchr(buf, L'\\');
      base = base ? base + 1 : buf;
      int n = WideCharToMultiByte(CP_UTF8, 0, base, -1, nullptr, 0, nullptr, nullptr);
      if (n > 1) { name.resize(n - 1); WideCharToMultiByte(CP_UTF8, 0, base, -1, &name[0], n, nullptr, nullptr); }
    }
    CloseHandle(h);
  }
  ExeEntry& e = g_names[pid];
  e.name = name; e.created = created; e.checked = now;
  return e.name;
}

// Идёт ли сеанс Sunshine (стрим на Moonlight). Только чтение: список процессов, таблица UDP-сокетов (кто какой порт
// держит) и счётчики ввода-вывода процесса. Сеанс = у sunshine.exe три подряд UDP-порта (видео, управление, звук:
// база+9…+11, по умолчанию 47998–48000) И через процесс реально идёт поток (≥ 256 КБ за 2 с; сеть входит в счётчики
// ввода-вывода; первый замер — по портам). Счётчики не прочитать (нет прав на процесс службы) — по портам. Конец — 3 тихих замера подряд или
// порты закрылись. К Sunshine не подключаемся, его конфиг и ключи не читаем.
static void udpPorts(ULONG family, const std::set<DWORD>& pids, std::set<int>& ports) {
  ULONG size = 0;
  if (GetExtendedUdpTable(nullptr, &size, FALSE, family, UDP_TABLE_OWNER_PID, 0) != ERROR_INSUFFICIENT_BUFFER || !size) return;
  std::vector<unsigned char> buf(size + 1024);
  size = (ULONG)buf.size();
  if (GetExtendedUdpTable(buf.data(), &size, FALSE, family, UDP_TABLE_OWNER_PID, 0) != NO_ERROR) return;
  auto port = [](DWORD p) { return (int)(((p & 0xff) << 8) | ((p >> 8) & 0xff)); };
  if (family == AF_INET) {
    auto* t = (MIB_UDPTABLE_OWNER_PID*)buf.data();
    for (DWORD i = 0; i < t->dwNumEntries; i++) if (pids.count(t->table[i].dwOwningPid)) ports.insert(port(t->table[i].dwLocalPort));
  } else {
    auto* t = (MIB_UDP6TABLE_OWNER_PID*)buf.data();
    for (DWORD i = 0; i < t->dwNumEntries; i++) if (pids.count(t->table[i].dwOwningPid)) ports.insert(port(t->table[i].dwLocalPort));
  }
}

static ULONGLONG g_sunIo = 0;
static int g_sunQuiet = 0;
static bool g_sunOn = false;

static bool sunshineSession() {
  std::set<DWORD> pids;
  HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap == INVALID_HANDLE_VALUE) return false;
  PROCESSENTRY32W pe = {};
  pe.dwSize = sizeof(pe);
  for (BOOL ok = Process32FirstW(snap, &pe); ok; ok = Process32NextW(snap, &pe))
    if (!_wcsicmp(pe.szExeFile, L"sunshine.exe")) pids.insert(pe.th32ProcessID);
  CloseHandle(snap);
  if (pids.empty()) { g_sunIo = 0; g_sunOn = false; return false; }
  std::set<int> ports;
  udpPorts(AF_INET, pids, ports);
  udpPorts(AF_INET6, pids, ports);
  bool streamPorts = false;
  for (int p : ports) if (ports.count(p + 1) && ports.count(p + 2)) { streamPorts = true; break; }
  // Сколько байт прошло через процессы sunshine.exe (чтение + запись + прочее, сюда входит и сеть).
  ULONGLONG io = 0;
  bool ioKnown = false;
  for (DWORD pid : pids) {
    HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!h) continue;
    IO_COUNTERS c = {};
    if (GetProcessIoCounters(h, &c)) { io += c.ReadTransferCount + c.WriteTransferCount + c.OtherTransferCount; ioKnown = true; }
    CloseHandle(h);
  }
  ULONGLONG delta = ioKnown && g_sunIo && io >= g_sunIo ? io - g_sunIo : 0;
  bool first = ioKnown && !g_sunIo;
  g_sunIo = ioKnown ? io : 0;
  if (!streamPorts) { g_sunOn = false; g_sunQuiet = 0; return false; }
  if (!ioKnown) return g_sunOn = true;
  if (first) return g_sunOn = true;  // первый замер: порты стрима есть — сеанс; без потока погаснет через 3 замера
  if (delta >= 256 * 1024) { g_sunOn = true; g_sunQuiet = 0; }
  else if (g_sunOn && ++g_sunQuiet >= 3) { g_sunOn = false; g_sunQuiet = 0; }
  return g_sunOn;
}

static bool isCloaked(HWND w) {
  DWORD cloaked = 0;
  return SUCCEEDED(DwmGetWindowAttribute(w, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) && cloaked != 0;
}

struct Win { HWND h; DWORD pid; RECT r; int flags; };

static BOOL CALLBACK collect(HWND w, LPARAM param) {
  auto* out = reinterpret_cast<std::vector<Win>*>(param);
  if (!IsWindowVisible(w) || IsIconic(w) || isCloaked(w)) return TRUE;
  {
    std::lock_guard<std::mutex> lock(g_ignoreLock);
    if (g_ignore.count(w)) return TRUE;
  }
  wchar_t cls[64] = {};
  GetClassNameW(w, cls, 64);
  // Рабочий стол и панели задач — не окна для снега (панели отдаются отдельно).
  if (!wcscmp(cls, L"Progman") || !wcscmp(cls, L"WorkerW") || !wcscmp(cls, L"Shell_TrayWnd") || !wcscmp(cls, L"Shell_SecondaryTrayWnd")) return TRUE;
  LONG_PTR ex = GetWindowLongPtrW(w, GWL_EXSTYLE);
  // Сквозные слои (оверлеи других программ) ничего не заслоняют.
  if ((ex & WS_EX_TRANSPARENT) && (ex & WS_EX_LAYERED)) return TRUE;
  if (ex & WS_EX_LAYERED) {
    BYTE alpha = 255; DWORD lflags = 0;
    if (GetLayeredWindowAttributes(w, nullptr, &alpha, &lflags) && (lflags & LWA_ALPHA) && alpha < 3) return TRUE;
  }
  RECT r = {};
  if (FAILED(DwmGetWindowAttribute(w, DWMWA_EXTENDED_FRAME_BOUNDS, &r, sizeof(r)))) GetWindowRect(w, &r);
  if (r.right - r.left < 2 || r.bottom - r.top < 2) return TRUE;
  DWORD pid = 0;
  GetWindowThreadProcessId(w, &pid);
  int flags = 0;
  if (ex & WS_EX_TOPMOST) flags |= 1;
  if (IsZoomed(w)) flags |= 2;
  DWORD affinity = 0;
  if (GetWindowDisplayAffinity(w, &affinity) && affinity != 0) flags |= 4;
  if ((ex & WS_EX_TOOLWINDOW) && !(ex & WS_EX_APPWINDOW)) flags |= 8;
  out->push_back({ w, pid, r, flags });
  return TRUE;
}

static BOOL CALLBACK collectMonitor(HMONITOR m, HDC, LPRECT, LPARAM param) {
  auto* out = reinterpret_cast<std::string*>(param);
  MONITORINFO mi = { sizeof(mi) };
  if (!GetMonitorInfoW(m, &mi)) return TRUE;
  UINT dx = 96, dy = 96;
  GetDpiForMonitor(m, MDT_EFFECTIVE_DPI, &dx, &dy);
  char buf[96];
  const RECT& r = mi.rcMonitor;
  snprintf(buf, sizeof(buf), "%s[%ld,%ld,%ld,%ld,%u]", out->empty() ? "" : ",", r.left, r.top, r.right - r.left, r.bottom - r.top, dx);
  *out += buf;
  return TRUE;
}

static BOOL CALLBACK collectBar(HWND w, LPARAM param) {
  auto* out = reinterpret_cast<std::vector<RECT>*>(param);
  wchar_t cls[64] = {};
  GetClassNameW(w, cls, 64);
  if (wcscmp(cls, L"Shell_TrayWnd") && wcscmp(cls, L"Shell_SecondaryTrayWnd")) return TRUE;
  if (!IsWindowVisible(w)) return TRUE;
  RECT r = {};
  if (GetWindowRect(w, &r)) out->push_back(r);
  return TRUE;
}

// Значки панели задач по центру: Windows 11 (TaskbarAl = 1 или нет значения); Windows 10 — слева.
static int taskbarCentered() {
  DWORD value = 0, size = sizeof(value);
  if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced", L"TaskbarAl",
                   RRF_RT_REG_DWORD, nullptr, &value, &size) == ERROR_SUCCESS) return value ? 1 : 0;
  wchar_t build[16] = {};
  DWORD bsize = sizeof(build);
  if (RegGetValueW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion", L"CurrentBuildNumber",
                   RRF_RT_REG_SZ, nullptr, build, &bsize) == ERROR_SUCCESS) return _wtoi(build) >= 22000 ? 1 : 0;
  return 0;
}

static std::string snapshot() {
  std::vector<Win> wins;
  EnumWindows(collect, reinterpret_cast<LPARAM>(&wins));
  std::string s = "{\"w\":[";
  char buf[160];
  std::set<DWORD> pids;
  for (size_t i = 0; i < wins.size(); i++) {
    const Win& w = wins[i];
    snprintf(buf, sizeof(buf), "%s[%lld,%lu,%ld,%ld,%ld,%ld,%d]", i ? "," : "", (long long)(INT_PTR)w.h, w.pid,
             w.r.left, w.r.top, w.r.right - w.r.left, w.r.bottom - w.r.top, w.flags);
    s += buf;
    pids.insert(w.pid);
  }
  std::string mons;
  EnumDisplayMonitors(nullptr, nullptr, collectMonitor, reinterpret_cast<LPARAM>(&mons));
  s += "],\"m\":[" + mons + "],\"bars\":[";
  std::vector<RECT> bars;
  EnumWindows(collectBar, reinterpret_cast<LPARAM>(&bars));
  for (size_t i = 0; i < bars.size(); i++) {
    snprintf(buf, sizeof(buf), "%s[%ld,%ld,%ld,%ld]", i ? "," : "", bars[i].left, bars[i].top, bars[i].right - bars[i].left, bars[i].bottom - bars[i].top);
    s += buf;
  }
  APPBARDATA abd = { sizeof(abd) };
  UINT_PTR state = SHAppBarMessage(ABM_GETSTATE, &abd);
  QUERY_USER_NOTIFICATION_STATE qu = QUNS_ACCEPTS_NOTIFICATIONS;
  if (FAILED(SHQueryUserNotificationState(&qu))) qu = QUNS_ACCEPTS_NOTIFICATIONS;
  DWORD fg = 0;
  HWND fgw = GetForegroundWindow();
  if (fgw) GetWindowThreadProcessId(fgw, &fg);
  if (fg) pids.insert(fg);
  snprintf(buf, sizeof(buf), "],\"autohide\":%d,\"centered\":%d,\"qu\":%d,\"fg\":%lu,\"names\":{",
           (state & ABS_AUTOHIDE) ? 1 : 0, taskbarCentered(), (int)qu, fg);
  s += buf;
  bool first = true;
  for (DWORD pid : pids) {
    const std::string& n = exeName(pid);
    if (n.empty()) continue;
    snprintf(buf, sizeof(buf), "%s\"%lu\":\"", first ? "" : ",", pid);
    s += buf;
    s += jsonEscape(n);
    s += "\"";
    first = false;
  }
  s += "}}";
  // Кэш имён не растёт бесконечно: процессы приходят и уходят.
  if (g_names.size() > 512) g_names.clear();
  return s;
}

static void CALLBACK onEvent(HWINEVENTHOOK, DWORD event, HWND hwnd, LONG idObject, LONG idChild, DWORD, DWORD) {
  if (event == EVENT_OBJECT_LOCATIONCHANGE) {
    // Каретка и курсор тоже шлют LOCATIONCHANGE — нужны только окна верхнего уровня.
    if (idObject != OBJID_WINDOW || idChild != CHILDID_SELF || !hwnd || GetAncestor(hwnd, GA_ROOT) != hwnd) return;
  } else if (hwnd && idObject != OBJID_WINDOW) {
    return;
  }
  InterlockedExchange(&g_dirty, 1);
}

static DWORD WINAPI readInput(LPVOID) {
  HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
  std::string line;
  char ch;
  DWORD got = 0;
  while (ReadFile(in, &ch, 1, &got, nullptr) && got == 1) {
    if (ch == '\r') continue;
    if (ch != '\n') { if (line.size() < 65536) line += ch; continue; }
    if (line.empty()) break;
    if (line.rfind("ignore", 0) == 0) {
      std::set<HWND> next;
      const char* p = line.c_str() + 6;
      while (*p) {
        char* end = nullptr;
        long long v = _strtoi64(p, &end, 10);
        if (end == p) { p++; continue; }
        if (v) next.insert((HWND)(INT_PTR)v);
        p = end;
      }
      std::lock_guard<std::mutex> lock(g_ignoreLock);
      g_ignore.swap(next);
      InterlockedExchange(&g_dirty, 1);
    } else if (line == "cur 1" || line == "cur 0") {
      InterlockedExchange(&g_curWanted, line == "cur 1" ? 1 : 0);
    } else if (line == "alt 1" || line == "alt 0") {
      InterlockedExchange(&g_altWanted, line == "alt 1" ? 1 : 0);
    } else if (line == "idle 1" || line == "idle 0") {
      InterlockedExchange(&g_idle, line == "idle 1" ? 1 : 0);
    } else if (line == "mic 1" || line == "mic 0") {
      InterlockedExchange(&g_micWanted, line == "mic 1" ? 1 : 0);
    }
    line.clear();
  }
  PostThreadMessageW(g_mainThread, WM_QUIT, 0, 0);
  return 0;
}

static int watch() {
  g_mainThread = GetCurrentThreadId();
  // Две полосы событий: системные (передний план, перемещение, сворачивание) и объекты (показ, скрытие, место, cloak).
  HWINEVENTHOOK h1 = SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_MINIMIZEEND, nullptr, onEvent, 0, 0, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  HWINEVENTHOOK h2 = SetWinEventHook(EVENT_OBJECT_DESTROY, EVENT_OBJECT_HIDE, nullptr, onEvent, 0, 0, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  HWINEVENTHOOK h3 = SetWinEventHook(EVENT_OBJECT_REORDER, EVENT_OBJECT_REORDER, nullptr, onEvent, 0, 0, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  HWINEVENTHOOK h4 = SetWinEventHook(EVENT_OBJECT_LOCATIONCHANGE, EVENT_OBJECT_LOCATIONCHANGE, nullptr, onEvent, 0, 0, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  HWINEVENTHOOK h5 = SetWinEventHook(EVENT_OBJECT_CLOAKED, EVENT_OBJECT_UNCLOAKED, nullptr, onEvent, 0, 0, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS);
  CreateThread(nullptr, 0, readInput, nullptr, 0, nullptr);
  // Частый таймер (16 мс) отдаёт снимок только при событиях; раз в 250 мс снимок снимается и без событий (пропущенные хуком).
  // На паузе (idle 1) таймер реже — 500 мс: Alt не нужен, а окна и полный экран всё равно отслеживаются.
  UINT_PTR timer = SetTimer(nullptr, 0, 16, nullptr);
  bool slow = false;
  int sunSent = -1;
  DWORD lastSun = 0;
  std::string last;
  DWORD lastPoll = 0;
  POINT curSent = { LONG_MIN, LONG_MIN };  // последняя отправленная позиция курсора (LONG_MIN — ничего)
  int altSent = -1;  // что последним ушло: -1 — ничего (или Alt не нужен)
  int micSent = -1;
  DWORD lastMic = 0;
  MSG msg;
  while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
    if (msg.message != WM_TIMER) { DispatchMessageW(&msg); continue; }
    bool wantSlow = InterlockedCompareExchange(&g_idle, 0, 0) != 0;
    if (wantSlow != slow) {
      slow = wantSlow;
      KillTimer(nullptr, timer);
      timer = SetTimer(nullptr, 0, slow ? 500 : 16, nullptr);
    }
    {
      DWORD t = GetTickCount();
      if (sunSent < 0 || t - lastSun >= 2000) {
        lastSun = t;
        int sun = sunshineSession() ? 1 : 0;
        if (sun != sunSent) {
          sunSent = sun;
          if (printf("{\"sun\":%d}\n", sun) < 0 || fflush(stdout) != 0) break;
        }
      }
    }
    // Курсор — опросом GetCursorPos (только чтение, как Alt): оверлеям «Зимы» не нужен forward у setIgnoreMouseEvents,
    // а с ним Electron ставит глобальный хук WH_MOUSE_LL в главном потоке Share — весь ввод системы (и ввод Sunshine)
    // ждал бы этот поток.
    if (InterlockedCompareExchange(&g_curWanted, 0, 0)) {
      POINT p;
      if (GetCursorPos(&p) && (p.x != curSent.x || p.y != curSent.y)) {
        curSent = p;
        if (printf("{\"cur\":[%ld,%ld]}\n", p.x, p.y) < 0 || fflush(stdout) != 0) break;
      }
    } else {
      curSent = { LONG_MIN, LONG_MIN };
    }
    if (InterlockedCompareExchange(&g_altWanted, 0, 0)) {
      int alt = (GetAsyncKeyState(VK_MENU) & 0x8000) ? 1 : 0;
      if (alt != altSent) {
        altSent = alt;
        if (printf("{\"alt\":%d}\n", alt) < 0 || fflush(stdout) != 0) break;
      }
    } else {
      altSent = -1;
    }
    DWORD now = GetTickCount();
    if (InterlockedCompareExchange(&g_micWanted, 0, 0)) {
      if (micSent < 0 || now - lastMic >= 1000) {
        lastMic = now;
        int mic = micBusy() ? 1 : 0;
        if (mic != micSent) {
          micSent = mic;
          if (printf("{\"mic\":%d}\n", mic) < 0 || fflush(stdout) != 0) break;
        }
      }
    } else {
      micSent = -1;
    }
    bool dirty = InterlockedExchange(&g_dirty, 0) != 0;
    if (!dirty && now - lastPoll < 250) continue;
    lastPoll = now;
    std::string s = snapshot();
    if (s == last) continue;
    last = s;
    if (fwrite(s.data(), 1, s.size(), stdout) != s.size() || fputc('\n', stdout) == EOF || fflush(stdout) != 0) break;
  }
  for (HWINEVENTHOOK h : { h1, h2, h3, h4, h5 }) if (h) UnhookWinEvent(h);
  return 0;
}

static std::string utf8(const wchar_t* w) {
  if (!w) return std::string();
  int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
  if (n <= 1) return std::string();
  std::string out((size_t)n - 1, '\0');
  WideCharToMultiByte(CP_UTF8, 0, w, -1, &out[0], n, nullptr, nullptr);
  return out;
}

// Обои рабочего стола через IDesktopWallpaper (Windows 8+): у каждого монитора свои.
static int wallpaper(int argc, wchar_t** argv) {
  if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) { printf("{\"ok\":0,\"hr\":-1}\n"); return 1; }
  IDesktopWallpaper* dw = nullptr;
  HRESULT hr = CoCreateInstance(CLSID_DesktopWallpaper, nullptr, CLSCTX_ALL, IID_PPV_ARGS(&dw));
  int code = 0;
  if (FAILED(hr) || !dw) { printf("{\"ok\":0,\"hr\":%ld}\n", (long)hr); CoUninitialize(); return 1; }
  std::wstring cmd = argc > 2 ? argv[2] : L"";
  if (cmd == L"get") {
    UINT count = 0;
    dw->GetMonitorDevicePathCount(&count);
    std::string out = "{\"m\":[";
    for (UINT i = 0; i < count; i++) {
      LPWSTR id = nullptr, path = nullptr;
      if (FAILED(dw->GetMonitorDevicePathAt(i, &id)) || !id) continue;
      RECT r = {};
      if (FAILED(dw->GetMonitorRECT(id, &r))) { CoTaskMemFree(id); continue; } // монитор отключён
      dw->GetWallpaper(id, &path);
      char nums[96];
      snprintf(nums, sizeof(nums), ",%ld,%ld,%ld,%ld]", r.left, r.top, r.right - r.left, r.bottom - r.top);
      if (out.back() != '[') out += ",";
      out += "[\"" + jsonEscape(utf8(id)) + "\",\"" + jsonEscape(utf8(path)) + "\"" + nums;
      CoTaskMemFree(id);
      if (path) CoTaskMemFree(path);
    }
    out += "]}";
    printf("%s\n", out.c_str());
  } else if (cmd == L"set" && argc > 4) {
    std::wstring id = argv[3];
    const wchar_t* path = argv[4];
    if (GetFileAttributesW(path) == INVALID_FILE_ATTRIBUTES) { printf("{\"ok\":0,\"hr\":-2}\n"); code = 1; }
    else {
      if (id == L"*") dw->SetPosition(DWPOS_FILL);
      hr = dw->SetWallpaper(id == L"*" ? nullptr : id.c_str(), path);
      if (SUCCEEDED(hr)) printf("{\"ok\":1}\n"); else { printf("{\"ok\":0,\"hr\":%ld}\n", (long)hr); code = 1; }
    }
  } else {
    fprintf(stderr, "usage: mu-winter.exe wallpaper get | wallpaper set <id|*> <path>\n");
    code = 2;
  }
  dw->Release();
  CoUninitialize();
  return code;
}

int wmain(int argc, wchar_t** argv) {
  // Физические пиксели на всех мониторах (Per-Monitor V2): пересчёт в DIP — в приложении, по монитору.
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  g_ownPid = GetCurrentProcessId();
  if (argc > 1 && std::wstring(argv[1]) == L"watch") return watch();
  if (argc > 1 && std::wstring(argv[1]) == L"wallpaper") return wallpaper(argc, argv);
  if (argc > 1 && std::wstring(argv[1]) == L"once") {
    std::string s = snapshot();
    printf("%s\n", s.c_str());
    return 0;
  }
  fprintf(stderr, "usage: mu-winter.exe watch | once | wallpaper …\n");
  return 2;
}
