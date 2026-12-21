// mu-drop.exe — помощник MU Station для файлов Mac ↔ ПК (MU Link §7.2, §7.3). Без окон и без звука, только чтение
// состояния Windows; ничего не меняет, кроме записи в канал MU Station.
//
//   mu-drop.exe watch
//     Постоянный помощник «папки под курсором». Готов — строка {"ready":1,"known":{…}} (папки пользователя и системы по
//     SHGetKnownFolderPath: перенаправленные в OneDrive — как есть; "sid" — SID пользователя для имени канала).
//     Дальше на каждую строку stdin — одна строка JSON:
//       q <id>          → {"id":…,"cls":…,"path":…,"name":…,"drive":…}  окно под курсором и его папка (Проводник)
//       a <id> <путь>   → {"id":…,"attrs":N,"drive":…}                  атрибуты папки (−1 — нет) и тип диска
//       s <id>          → {"id":…,"sun":0|1,"peers":[…]}                 идёт ли сеанс Sunshine (как в mu-winter.exe) и
//                         с каких адресов к Sunshine подключались (TCP 47984, 48010) около начала сеанса: MU Station
//                         сверяет их с адресом Mac (ревью pc-files №2, Р2-2). Фоновый поток смотрит таблицу TCP раз в
//                         200 мс, пока sunshine.exe запущен: HTTPS /launch и RTSP идут только в начале сеанса.
//     Конец stdin — выход.
//
//   mu-drop.exe send --app "<MU Station.exe>" <пути…>
//     «Отправить на Mac» из Проводника: пути — в канал \\.\pipe\mu-station-send-<SID> (или -<пользователь>, если MU Station
//     не узнала SID) уже запущенной MU Station (одна строка на путь). Канал чужого пользователя — не пишем, а запускаем
//     MU Station с путями (второй экземпляр отдаст их первому). MU Station не запущена — запускает её с этими
//     путями (--send-to-mac) и держит именованный мьютекс, пока канал не появится: остальные запуски ждут и пишут в канал,
//     а не поднимают каждый свою MU Station.
//
// Сборка (CI): cl /nologo /O2 /EHsc /std:c++17 /W3 /DUNICODE /D_UNICODE native\mu-drop.cpp /Fe:bin\mu-drop.exe

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <tlhelp32.h>
#include <shlobj.h>
#include <shlguid.h>
#include <shlwapi.h>
#include <exdisp.h>
#include <shobjidl.h>
#include <sddl.h>
#include <fcntl.h>
#include <io.h>
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <iostream>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "oleaut32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "shlwapi.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "iphlpapi.lib")
#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "uuid.lib")

// ---------- строки ----------

static std::string utf8(const std::wstring& w) {
  if (w.empty()) return std::string();
  int n = WideCharToMultiByte(CP_UTF8, 0, w.c_str(), (int)w.size(), nullptr, 0, nullptr, nullptr);
  std::string s(n, '\0');
  WideCharToMultiByte(CP_UTF8, 0, w.c_str(), (int)w.size(), &s[0], n, nullptr, nullptr);
  return s;
}

static std::wstring wide(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), (int)s.size(), nullptr, 0);
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), (int)s.size(), &w[0], n);
  return w;
}

static std::string jsonStr(const std::wstring& w) {
  std::string s = utf8(w), out = "\"";
  for (unsigned char c : s) {
    if (c == '"') out += "\\\"";
    else if (c == '\\') out += "\\\\";
    else if (c < 0x20) { char b[8]; snprintf(b, sizeof(b), "\\u%04x", c); out += b; }
    else out += (char)c;
  }
  return out + "\"";
}

static bool emit(const std::string& line) {
  if (fputs(line.c_str(), stdout) < 0 || fputc('\n', stdout) < 0) return false;
  return fflush(stdout) == 0;
}

// ---------- тип диска ----------

static std::wstring driveType(const std::wstring& path) {
  if (path.size() >= 2 && path[0] == L'\\' && path[1] == L'\\') return L"Network";
  if (path.size() < 3 || path[1] != L':') return L"";
  wchar_t root[4] = { path[0], L':', L'\\', 0 };
  switch (GetDriveTypeW(root)) {
    case DRIVE_FIXED: return L"Fixed";
    case DRIVE_REMOTE: return L"Network";
    case DRIVE_REMOVABLE: return L"Removable";
    case DRIVE_CDROM: return L"CDRom";
    case DRIVE_RAMDISK: return L"Ram";
    default: return L"";
  }
}

// ---------- папки пользователя ----------

static std::wstring known(REFKNOWNFOLDERID id) {
  PWSTR p = nullptr;
  std::wstring out;
  if (SUCCEEDED(SHGetKnownFolderPath(id, KF_FLAG_DONT_VERIFY, nullptr, &p)) && p) out = p;
  if (p) CoTaskMemFree(p);
  return out;
}

static std::string knownJson() {
  struct K { const char* name; const KNOWNFOLDERID* id; };
  const K list[] = {
    { "desktop", &FOLDERID_Desktop }, { "documents", &FOLDERID_Documents }, { "downloads", &FOLDERID_Downloads },
    { "pictures", &FOLDERID_Pictures }, { "music", &FOLDERID_Music }, { "videos", &FOLDERID_Videos },
    { "profile", &FOLDERID_Profile }, { "appData", &FOLDERID_RoamingAppData }, { "localAppData", &FOLDERID_LocalAppData },
    { "startup", &FOLDERID_Startup }, { "commonStartup", &FOLDERID_CommonStartup }, { "programData", &FOLDERID_ProgramData },
    { "windows", &FOLDERID_Windows }, { "programFiles", &FOLDERID_ProgramFiles }, { "programFilesX86", &FOLDERID_ProgramFilesX86 },
    { "oneDrive", &FOLDERID_SkyDrive },
  };
  std::string out = "{";
  bool first = true;
  for (const K& k : list) {
    if (!first) out += ",";
    first = false;
    out += "\""; out += k.name; out += "\":" + jsonStr(known(*k.id));
  }
  return out + "}";
}

// ---------- окно и папка под курсором ----------

static std::wstring windowClass(HWND h) {
  wchar_t cls[256] = {};
  GetClassNameW(h, cls, 256);
  return cls;
}

// Папка окна Проводника root: вкладки Windows 11 — одно окно на все, активна та, чьё окно вкладки видно.
static bool explorerFolder(HWND root, std::wstring& path, std::wstring& name) {
  wchar_t titleBuf[512] = {};
  GetWindowTextW(root, titleBuf, 512);
  std::wstring title = titleBuf;
  IShellWindows* windows = nullptr;
  if (FAILED(CoCreateInstance(CLSID_ShellWindows, nullptr, CLSCTX_ALL, IID_PPV_ARGS(&windows))) || !windows) return false;
  long count = 0;
  windows->get_Count(&count);
  bool found = false;
  std::wstring fallbackPath, fallbackName, titlePath, titleName;
  bool byTitle = false, any = false;
  for (long i = 0; i < count && !found; i++) {
    VARIANT v; VariantInit(&v); v.vt = VT_I4; v.lVal = i;
    IDispatch* d = nullptr;
    if (FAILED(windows->Item(v, &d)) || !d) continue;
    IWebBrowserApp* app = nullptr;
    if (SUCCEEDED(d->QueryInterface(IID_PPV_ARGS(&app))) && app) {
      SHANDLE_PTR h = 0;
      if (SUCCEEDED(app->get_HWND(&h)) && (HWND)h == root) {
        IServiceProvider* sp = nullptr;
        if (SUCCEEDED(app->QueryInterface(IID_PPV_ARGS(&sp))) && sp) {
          IShellBrowser* sb = nullptr;
          if (SUCCEEDED(sp->QueryService(SID_STopLevelBrowser, IID_PPV_ARGS(&sb))) && sb) {
            // Вкладка: своё окно (ShellTabWindowClass) видно только у активной; заголовок окна начинается с её имени.
            HWND tab = nullptr;
            sb->GetWindow(&tab);
            bool active = tab && tab != root && IsWindowVisible(tab) && windowClass(tab) == L"ShellTabWindowClass";
            BSTR loc = nullptr;
            bool titled = false;
            if (SUCCEEDED(app->get_LocationName(&loc)) && loc) {
              std::wstring l = loc;
              titled = !l.empty() && title.rfind(l, 0) == 0;
              SysFreeString(loc);
            }
            IShellView* sv = nullptr;
            if (SUCCEEDED(sb->QueryActiveShellView(&sv)) && sv) {
              IFolderView* fv = nullptr;
              if (SUCCEEDED(sv->QueryInterface(IID_PPV_ARGS(&fv))) && fv) {
                IPersistFolder2* pf = nullptr;
                if (SUCCEEDED(fv->GetFolder(IID_PPV_ARGS(&pf))) && pf) {
                  PIDLIST_ABSOLUTE pidl = nullptr;
                  if (SUCCEEDED(pf->GetCurFolder(&pidl)) && pidl) {
                    std::vector<wchar_t> buf(32768);
                    std::wstring p, n;
                    if (SHGetPathFromIDListEx(pidl, buf.data(), (DWORD)buf.size(), GPFIDL_DEFAULT)) p = buf.data();
                    PWSTR disp = nullptr;
                    if (SUCCEEDED(SHGetNameFromIDList(pidl, SIGDN_NORMALDISPLAY, &disp)) && disp) { n = disp; CoTaskMemFree(disp); }
                    CoTaskMemFree(pidl);
                    if (active) { path = p; name = n; found = true; }
                    else if (titled && !byTitle) { titlePath = p; titleName = n; byTitle = true; }
                    else if (!any) { fallbackPath = p; fallbackName = n; any = true; }
                  }
                  pf->Release();
                }
                fv->Release();
              }
              sv->Release();
            }
            sb->Release();
          }
          sp->Release();
        }
      }
      app->Release();
    }
    d->Release();
  }
  windows->Release();
  if (!found && byTitle) { path = titlePath; name = titleName; found = true; }
  if (!found && any) { path = fallbackPath; name = fallbackName; found = true; }
  return found;
}

static std::string cursorJson(const std::string& id) {
  std::wstring cls, path, name;
  POINT p;
  if (GetCursorPos(&p)) {
    HWND root = GetAncestor(WindowFromPoint(p), GA_ROOT);
    if (root) {
      cls = windowClass(root);
      if (cls == L"CabinetWClass") explorerFolder(root, path, name);
    }
  }
  std::wstring target = !path.empty() ? path : (cls == L"Progman" || cls == L"WorkerW") ? known(FOLDERID_Desktop) : L"";
  return "{\"id\":" + id + ",\"cls\":" + jsonStr(cls) + ",\"path\":" + jsonStr(path) + ",\"name\":" + jsonStr(name) +
    ",\"drive\":" + jsonStr(target.empty() ? L"" : driveType(target)) + "}";
}

static std::string attrsJson(const std::string& id, const std::wstring& path) {
  DWORD a = path.empty() ? INVALID_FILE_ATTRIBUTES : GetFileAttributesW(path.c_str());
  long long v = a == INVALID_FILE_ATTRIBUTES ? -1 : (long long)a;
  return "{\"id\":" + id + ",\"attrs\":" + std::to_string(v) + ",\"drive\":" + jsonStr(driveType(path)) + "}";
}

// ---------- сеанс Sunshine (как в mu-winter.cpp: процессы, UDP-порты и счётчики ввода-вывода; только чтение) ----------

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

// ---------- кто подключался к Sunshine (ревью pc-files №2, Р2-2) ----------

static std::set<DWORD> sunshinePids() {
  std::set<DWORD> pids;
  HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap == INVALID_HANDLE_VALUE) return pids;
  PROCESSENTRY32W pe = {};
  pe.dwSize = sizeof(pe);
  for (BOOL ok = Process32FirstW(snap, &pe); ok; ok = Process32NextW(snap, &pe))
    if (!_wcsicmp(pe.szExeFile, L"sunshine.exe")) pids.insert(pe.th32ProcessID);
  CloseHandle(snap);
  return pids;
}

// HTTPS (запуск сеанса, нужен сертификат связанного клиента) и RTSP (настройка сеанса). HTTP 47989 без проверки — не в счёт.
static bool sunshineTcpPort(int p) { return p == 47984 || p == 48010; }

static std::string ipText(int family, const void* addr) {
  char buf[64] = {};
  if (!inet_ntop(family, addr, buf, sizeof(buf))) return std::string();
  return buf;
}

// Удалённые адреса TCP-соединений к портам Sunshine: свои — по PID, TIME_WAIT (PID 0) — по порту.
static void tcpPeers(ULONG family, const std::set<DWORD>& pids, std::set<std::string>& out) {
  ULONG size = 0;
  if (GetExtendedTcpTable(nullptr, &size, FALSE, family, TCP_TABLE_OWNER_PID_ALL, 0) != ERROR_INSUFFICIENT_BUFFER || !size) return;
  std::vector<unsigned char> buf(size + 4096);
  size = (ULONG)buf.size();
  if (GetExtendedTcpTable(buf.data(), &size, FALSE, family, TCP_TABLE_OWNER_PID_ALL, 0) != NO_ERROR) return;
  auto port = [](DWORD p) { return (int)(((p & 0xff) << 8) | ((p >> 8) & 0xff)); };
  if (family == AF_INET) {
    auto* t = (MIB_TCPTABLE_OWNER_PID*)buf.data();
    for (DWORD i = 0; i < t->dwNumEntries; i++) {
      const auto& r = t->table[i];
      if (!sunshineTcpPort(port(r.dwLocalPort)) || r.dwState == MIB_TCP_STATE_LISTEN || !r.dwRemoteAddr) continue;
      if (!pids.count(r.dwOwningPid) && r.dwState != MIB_TCP_STATE_TIME_WAIT) continue;
      IN_ADDR a = {};
      a.S_un.S_addr = r.dwRemoteAddr;
      std::string s = ipText(AF_INET, &a);
      if (!s.empty()) out.insert(s);
    }
  } else {
    auto* t = (MIB_TCP6TABLE_OWNER_PID*)buf.data();
    for (DWORD i = 0; i < t->dwNumEntries; i++) {
      const auto& r = t->table[i];
      if (!sunshineTcpPort(port(r.dwLocalPort)) || r.dwState == MIB_TCP_STATE_LISTEN) continue;
      if (!pids.count(r.dwOwningPid) && r.dwState != MIB_TCP_STATE_TIME_WAIT) continue;
      bool zero = true;
      for (int b = 0; b < 16; b++) if (r.ucRemoteAddr[b]) zero = false;
      if (zero) continue;
      IN6_ADDR a = {};
      memcpy(a.u.Byte, r.ucRemoteAddr, 16);
      std::string s = ipText(AF_INET6, &a);
      if (!s.empty()) out.insert(s);
    }
  }
}

static bool streamPortsOf(const std::set<DWORD>& pids);

static std::mutex g_peerMu;
static std::map<std::string, ULONGLONG> g_recent;  // адрес → когда видели последний раз
static std::set<std::string> g_session;            // адреса около начала текущего сеанса
static bool g_sessionOn = false;
static ULONGLONG g_sessionAt = 0;

// Сеанс начался (три UDP-порта) — его адреса: видевшиеся за 60 с до начала и в первые 30 с. Позже не добавляем: опрос
// портов Sunshine посреди чужого сеанса не делает адрес «своим».
static void samplePeers() {
  std::set<DWORD> pids;
  ULONGLONG pidsAt = 0, portsAt = 0;
  bool ports = false;
  for (;;) {
    ULONGLONG now = GetTickCount64();
    if (!pidsAt || now - pidsAt > 2000) { pids = sunshinePids(); pidsAt = now; }
    if (pids.empty()) {
      std::lock_guard<std::mutex> lock(g_peerMu);
      g_recent.clear(); g_session.clear(); g_sessionOn = false;
    } else {
      std::set<std::string> seen;
      tcpPeers(AF_INET, pids, seen);
      tcpPeers(AF_INET6, pids, seen);
      if (!portsAt || now - portsAt > 1000) { ports = streamPortsOf(pids); portsAt = now; }
      std::lock_guard<std::mutex> lock(g_peerMu);
      for (const auto& a : seen) g_recent[a] = now;
      for (auto it = g_recent.begin(); it != g_recent.end();) it = now - it->second > 120000 ? g_recent.erase(it) : std::next(it);
      while (g_recent.size() > 64) g_recent.erase(g_recent.begin());
      if (ports && !g_sessionOn) {
        g_sessionOn = true; g_sessionAt = now; g_session.clear();
        for (const auto& kv : g_recent) if (now - kv.second <= 60000) g_session.insert(kv.first);
      } else if (ports && now - g_sessionAt <= 30000) {
        for (const auto& a : seen) if (g_session.size() < 16) g_session.insert(a);
      } else if (!ports && g_sessionOn) {
        g_sessionOn = false; g_session.clear();
      }
    }
    Sleep(pids.empty() ? 1000 : 200);
  }
}

static std::string peersJson() {
  std::lock_guard<std::mutex> lock(g_peerMu);
  std::string out = "[";
  bool first = true;
  if (g_sessionOn) for (const auto& a : g_session) { if (!first) out += ","; first = false; out += jsonStr(wide(a)); }
  return out + "]";
}

static ULONGLONG g_sunIo = 0;
static ULONGLONG g_sunAt = 0;
static bool g_sunOn = false;

// Сеанс — у sunshine.exe три подряд UDP-порта и через процесс идёт поток (≥ 128 КБ/с с прошлого вопроса). Вопросы
// приходят не по таймеру: прошлый замер старше 3 с — замер на 250 мс прямо сейчас.
// У sunshine.exe три подряд UDP-порта — идёт сеанс (видео, звук, управление).
static bool streamPortsOf(const std::set<DWORD>& pids) {
  std::set<int> ports;
  udpPorts(AF_INET, pids, ports);
  udpPorts(AF_INET6, pids, ports);
  for (int p : ports) if (ports.count(p + 1) && ports.count(p + 2)) return true;
  return false;
}

static bool sunshineSession() {
  std::set<DWORD> pids = sunshinePids();
  if (pids.empty()) { g_sunIo = 0; g_sunOn = false; return false; }
  if (!streamPortsOf(pids)) { g_sunIo = 0; g_sunOn = false; return false; }
  auto ioOf = [&pids](bool& known) {
    ULONGLONG io = 0;
    known = false;
    for (DWORD pid : pids) {
      HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
      if (!h) continue;
      IO_COUNTERS c = {};
      if (GetProcessIoCounters(h, &c)) { io += c.ReadTransferCount + c.WriteTransferCount + c.OtherTransferCount; known = true; }
      CloseHandle(h);
    }
    return io;
  };
  bool ioKnown = false;
  ULONGLONG io = ioOf(ioKnown);
  ULONGLONG now = GetTickCount64();
  if (!ioKnown) return g_sunOn = true;  // счётчики не прочитать (служба) — по портам
  // Прошлого замера нет или он старый (поток мог начаться только что) — замер на 250 мс.
  if (!g_sunIo || now - g_sunAt > 3000) {
    Sleep(250);
    bool again = false;
    ULONGLONG io2 = ioOf(again);
    ULONGLONG now2 = GetTickCount64();
    ULONGLONG ms = now2 > now ? now2 - now : 1;
    g_sunOn = again && (io2 >= io ? io2 - io : 0) * 1000 / ms >= 128 * 1024;
    g_sunIo = io2; g_sunAt = now2;
    return g_sunOn;
  }
  ULONGLONG ms = now > g_sunAt ? now - g_sunAt : 1;
  ULONGLONG delta = io >= g_sunIo ? io - g_sunIo : 0;
  // Чаще раза в 500 мс — прежний ответ (не мерить по пустякам).
  if (ms < 500) return g_sunOn;
  g_sunOn = delta * 1000 / ms >= 128 * 1024;
  g_sunIo = io; g_sunAt = now;
  return g_sunOn;
}

// ---------- watch ----------

static std::wstring processSid(HANDLE process);

static int watch() {
  CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  _setmode(_fileno(stdin), _O_BINARY);
  std::thread(samplePeers).detach();
  if (!emit("{\"ready\":1,\"known\":" + knownJson() + ",\"sid\":" + jsonStr(processSid(GetCurrentProcess())) + "}")) return 0;
  std::string line;
  while (std::getline(std::cin, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.size() < 2) continue;
    char cmd = line[0];
    size_t sp = line.find(' ', 2);
    std::string id = line.substr(2, sp == std::string::npos ? std::string::npos : sp - 2);
    bool numeric = !id.empty() && id.size() < 12;
    for (char c : id) if (c < '0' || c > '9') numeric = false;
    if (!numeric) continue;
    std::string out;
    if (cmd == 'q') out = cursorJson(id);
    else if (cmd == 'a') out = attrsJson(id, sp == std::string::npos ? std::wstring() : wide(line.substr(sp + 1)));
    else if (cmd == 's') out = "{\"id\":" + id + ",\"sun\":" + (sunshineSession() ? "1" : "0") + ",\"peers\":" + peersJson() + "}";
    else continue;
    if (!emit(out)) break;
  }
  CoUninitialize();
  return 0;
}

// ---------- send ----------

// Канал по имени пользователя — запасной: MU Station без SID от помощника берёт os.userInfo() (тоже GetUserNameW).
static std::wstring userPipeName() {
  wchar_t user[257] = {};
  DWORD n = 257;
  if (!GetUserNameW(user, &n)) user[0] = 0;
  return std::wstring(L"\\\\.\\pipe\\mu-station-send-") + user;
}

// SID пользователя процесса (строкой).
static std::wstring processSid(HANDLE process) {
  HANDLE token = nullptr;
  std::wstring out;
  if (!OpenProcessToken(process, TOKEN_QUERY, &token)) return out;
  DWORD size = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &size);
  std::vector<unsigned char> buf(size ? size : 1);
  if (size && GetTokenInformation(token, TokenUser, buf.data(), size, &size)) {
    LPWSTR s = nullptr;
    if (ConvertSidToStringSidW(((TOKEN_USER*)buf.data())->User.Sid, &s) && s) { out = s; LocalFree(s); }
  }
  CloseHandle(token);
  return out;
}

// Канал открыт и его сервер — процесс этого же пользователя (не чужой, занявший имя раньше MU Station).
static bool ownPipe(HANDLE pipe) {
  ULONG pid = 0;
  if (!GetNamedPipeServerProcessId(pipe, &pid) || !pid) return false;
  HANDLE p = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!p) return false;
  std::wstring theirs = processSid(p);
  CloseHandle(p);
  std::wstring mine = processSid(GetCurrentProcess());
  return !mine.empty() && mine == theirs;
}

// 1 — записали; 0 — канала нет; −1 — канал чужой.
static int writePipe(const std::wstring& name, const std::string& payload) {
  for (int attempt = 0; attempt < 40; attempt++) {
    HANDLE h = CreateFileW(name.c_str(), GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
    if (h == INVALID_HANDLE_VALUE) {
      DWORD e = GetLastError();
      if (e == ERROR_PIPE_BUSY) { WaitNamedPipeW(name.c_str(), 500); continue; }
      return 0;
    }
    if (!ownPipe(h)) { CloseHandle(h); return -1; }
    DWORD done = 0;
    size_t at = 0;
    bool ok = true;
    while (at < payload.size()) {
      DWORD chunk = (DWORD)std::min((size_t)65536, payload.size() - at);
      if (!WriteFile(h, payload.data() + at, chunk, &done, nullptr) || !done) { ok = false; break; }
      at += done;
    }
    FlushFileBuffers(h);
    CloseHandle(h);
    return ok ? 1 : 0;
  }
  return 0;
}

static bool pipeExists(const std::wstring& name) {
  if (WaitNamedPipeW(name.c_str(), 0)) return true;
  DWORD e = GetLastError();
  return e == ERROR_SEM_TIMEOUT || e == ERROR_PIPE_BUSY;
}

// Аргумент командной строки по правилам CommandLineToArgvW (обратные косые перед кавычкой — удвоить).
static std::wstring quoteArg(const std::wstring& a) {
  std::wstring out = L"\"";
  size_t slashes = 0;
  for (wchar_t c : a) {
    if (c == L'\\') { slashes++; continue; }
    if (c == L'"') { out.append(slashes * 2 + 1, L'\\'); out += L'"'; slashes = 0; continue; }
    out.append(slashes, L'\\'); slashes = 0;
    out += c;
  }
  out.append(slashes * 2, L'\\');
  return out + L"\"";
}

static bool launchApp(const std::wstring& app, const std::vector<std::wstring>& paths) {
  if (app.empty()) return false;
  std::wstring cmd = quoteArg(app) + L" --send-to-mac";
  for (const auto& p : paths) cmd += L" " + quoteArg(p);
  std::vector<wchar_t> buf(cmd.begin(), cmd.end());
  buf.push_back(0);
  STARTUPINFOW si = {};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi = {};
  if (!CreateProcessW(app.c_str(), buf.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) return false;
  CloseHandle(pi.hThread);
  CloseHandle(pi.hProcess);
  return true;
}

static int sendPaths(int argc, wchar_t** argv) {
  std::wstring app;
  std::vector<std::wstring> paths;
  for (int i = 2; i < argc; i++) {
    std::wstring a = argv[i];
    if (a == L"--app" && i + 1 < argc) { app = argv[++i]; continue; }
    if (a.empty() || a.rfind(L"--", 0) == 0) continue;
    // «C:\» из Проводника приходит как «C:"» (кавычка после обратной косой) — хвостовую кавычку убрать.
    while (!a.empty() && a.back() == L'"') a.pop_back();
    if (!a.empty()) paths.push_back(a);
  }
  if (paths.empty()) return 0;
  std::string payload;
  for (const auto& p : paths) payload += utf8(p) + "\n";
  // Канал по SID (основной), потом по имени пользователя (MU Station без SID от помощника). Чужой (−1) — не пишем, а
  // запускаем MU Station с путями: второй экземпляр отдаст их первому (second-instance), без тихого «ничего не случилось».
  std::wstring sid = processSid(GetCurrentProcess());
  std::vector<std::wstring> names;
  if (!sid.empty()) names.push_back(std::wstring(L"\\\\.\\pipe\\mu-station-send-") + sid);
  names.push_back(userPipeName());
  auto write = [&]() {
    int out = 0;
    for (const auto& n : names) { out = writePipe(n, payload); if (out != 0) break; }
    return out;
  };
  auto exists = [&]() { for (const auto& n : names) if (pipeExists(n)) return true; return false; };
  int r = write();
  if (r > 0) return 0;
  if (r < 0) return launchApp(app, paths) ? 0 : 3;
  // MU Station не запущена: один запуск поднимает её, остальные ждут канала.
  // Ждал мьютекса другой запуск и канала всё равно нет (канал не открылся) — не ждать 30 с каждому: сразу запуск MU Station
  // (второй экземпляр отдаст пути первому через second-instance).
  HANDLE m = CreateMutexW(nullptr, FALSE, L"Local\\MUStationSendToMac");
  bool contended = false;
  if (m && WaitForSingleObject(m, 0) == WAIT_TIMEOUT) { contended = true; WaitForSingleObject(m, 60000); }
  r = write();
  if (r <= 0) {
    if (launchApp(app, paths) && !contended && r == 0) {
      for (int i = 0; i < 150 && !exists(); i++) Sleep(200);
    }
    r = 1;
  }
  if (m) { ReleaseMutex(m); CloseHandle(m); }
  return r > 0 ? 0 : 3;
}

int wmain(int argc, wchar_t** argv) {
  if (argc >= 2 && !wcscmp(argv[1], L"watch")) return watch();
  if (argc >= 2 && !wcscmp(argv[1], L"send")) return sendPaths(argc, argv);
  fputs("usage: mu-drop.exe watch | send --app <exe> <paths...>\n", stderr);
  return 2;
}
