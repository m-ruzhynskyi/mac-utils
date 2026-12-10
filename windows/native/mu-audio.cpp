// mu-audio.exe — помощник MU Station (до 1.4 — Mac Utils Share) (Windows 10 2004+).
//   list                 → JSON-список программ, у которых есть звук: [{"name":"Discord.exe"}, …]
//   capture [имя.exe …]  → в stdout PCM 16 бит, моно, 24 кГц: звук всех программ, кроме перечисленных
//                          (как «Не передавать звук программ» на Mac; глушатся и их дочерние процессы).
//   track <hwnd>         → строки «x y w h» (физические пиксели), когда окно двигается; «hidden» — свёрнуто.
//   place <hwnd> x y w h → окно меток — на этот физический прямоугольник поверх всех; «x y w h dpi» — где оно оказалось.
//   protect <hwnd>       → исключить окно из захвата; «affinity=0x… err=… exstyle=0x…» — что на нём стоит на самом деле.
//   clipwatch            → общий буфер ПК → Mac (MU Link §6.4): «ready <seq>», затем на каждое изменение буфера Windows
//                          «change <seq> <text> <image> <files> <concealed>» (0|1). Как clipsync: опрос
//                          GetClipboardSequenceNumber каждые 250 мс, форматы — IsClipboardFormatAvailable, буфер не открывается
//                          (кроме короткого чтения DWORD-маркеров «не в журнал/облако», если они есть). Пустая строка или
//                          закрытый stdin — выход.
//   session              → сеанс Windows, где работает Share (RDP или консоль): строка JSON при запуске и при каждой смене
//                          {"sid","proto" (0 консоль, 2 RDP),"state" (WTS_CONNECTSTATE_CLASS: 0 активен, 4 отключён…),
//                          "locked" (-1 неизвестно, 0, 1),"client","addr" (IPv4 клиента RDP или ""),"w","h","rdpclip" (0|1)}.
//                          Опрос WTSQuerySessionInformation раз в 2 с, только чтение. Пустая строка или закрытый stdin — выход.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <audiopolicy.h>
#include <audioclientactivationparams.h>
#include <dwmapi.h>
#include <tlhelp32.h>
#include <wtsapi32.h>
#include <wrl/implements.h>
#include <io.h>
#include <fcntl.h>
#include <cstdio>
#include <cwchar>
#include <string>
#include <vector>
#include <map>
#include <set>
#include <algorithm>

#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "mmdevapi.lib")
#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "wtsapi32.lib")

using Microsoft::WRL::ComPtr;

struct Proc { DWORD parent; std::wstring name; };

static std::map<DWORD, Proc> processes() {
  std::map<DWORD, Proc> result;
  HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap == INVALID_HANDLE_VALUE) return result;
  PROCESSENTRY32W entry = { sizeof(entry) };
  for (BOOL ok = Process32FirstW(snap, &entry); ok; ok = Process32NextW(snap, &entry))
    result[entry.th32ProcessID] = { entry.th32ParentProcessID, entry.szExeFile };
  CloseHandle(snap);
  return result;
}

// Процессы, у которых есть звуковые сессии (на всех устройствах вывода).
static std::set<DWORD> audioPids() {
  std::set<DWORD> pids;
  ComPtr<IMMDeviceEnumerator> enumerator;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) return pids;
  ComPtr<IMMDeviceCollection> devices;
  if (FAILED(enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &devices))) return pids;
  UINT count = 0;
  devices->GetCount(&count);
  for (UINT d = 0; d < count; d++) {
    ComPtr<IMMDevice> device;
    ComPtr<IAudioSessionManager2> manager;
    ComPtr<IAudioSessionEnumerator> sessions;
    if (FAILED(devices->Item(d, &device)) ||
        FAILED(device->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr, (void**)manager.GetAddressOf())) ||
        FAILED(manager->GetSessionEnumerator(&sessions))) continue;
    int total = 0;
    sessions->GetCount(&total);
    for (int i = 0; i < total; i++) {
      ComPtr<IAudioSessionControl> control;
      ComPtr<IAudioSessionControl2> control2;
      DWORD pid = 0;
      if (FAILED(sessions->GetSession(i, &control)) || FAILED(control.As(&control2))) continue;
      if (control2->IsSystemSoundsSession() == S_OK) continue;
      if (SUCCEEDED(control2->GetProcessId(&pid)) && pid) pids.insert(pid);
    }
  }
  return pids;
}

static std::string utf8(const std::wstring& text) {
  int size = WideCharToMultiByte(CP_UTF8, 0, text.c_str(), (int)text.size(), nullptr, 0, nullptr, nullptr);
  std::string out(size, 0);
  WideCharToMultiByte(CP_UTF8, 0, text.c_str(), (int)text.size(), out.data(), size, nullptr, nullptr);
  return out;
}

static int list() {
  auto procs = processes();
  std::set<std::wstring> seen;
  std::string json = "[";
  for (DWORD pid : audioPids()) {
    auto it = procs.find(pid);
    if (it == procs.end()) continue;
    std::wstring lower = it->second.name;
    std::transform(lower.begin(), lower.end(), lower.begin(), ::towlower);
    if (!seen.insert(lower).second) continue;
    std::string name;
    for (char c : utf8(it->second.name)) {
      if (c == '"' || c == '\\') name += '\\';
      name += c;
    }
    if (json.size() > 1) json += ",";
    json += "{\"name\":\"" + name + "\"}";
  }
  json += "]";
  printf("%s\n", json.c_str());
  return 0;
}

// ---- Захват звука одной программы (с дочерними процессами) ----

class Activator : public Microsoft::WRL::RuntimeClass<Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
                                                      Microsoft::WRL::FtmBase, IActivateAudioInterfaceCompletionHandler> {
 public:
  HANDLE done = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  HRESULT result = E_FAIL;
  ComPtr<IAudioClient> client;
  ~Activator() { CloseHandle(done); }
  STDMETHOD(ActivateCompleted)(IActivateAudioInterfaceAsyncOperation* operation) override {
    HRESULT hr = E_FAIL;
    ComPtr<IUnknown> unknown;
    if (SUCCEEDED(operation->GetActivateResult(&hr, &unknown)) && SUCCEEDED(hr)) hr = unknown.As(&client);
    result = hr;
    SetEvent(done);
    return S_OK;
  }
};

const int RATE = 48000;

struct Source {
  ComPtr<IAudioClient> client;
  ComPtr<IAudioCaptureClient> capture;
  HANDLE event = nullptr;
  std::vector<int> buffer;  // моно, 48 кГц
};

static bool open(DWORD pid, Source& source) {
  AUDIOCLIENT_ACTIVATION_PARAMS params = {};
  params.ActivationType = AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK;
  params.ProcessLoopbackParams.ProcessLoopbackMode = PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE;
  params.ProcessLoopbackParams.TargetProcessId = pid;
  PROPVARIANT prop = {};
  prop.vt = VT_BLOB;
  prop.blob.cbSize = sizeof(params);
  prop.blob.pBlobData = (BYTE*)&params;
  auto activator = Microsoft::WRL::Make<Activator>();
  ComPtr<IActivateAudioInterfaceAsyncOperation> operation;
  if (FAILED(ActivateAudioInterfaceAsync(VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK, __uuidof(IAudioClient), &prop,
                                         activator.Get(), &operation))) return false;
  if (WaitForSingleObject(activator->done, 3000) != WAIT_OBJECT_0 || FAILED(activator->result)) return false;
  WAVEFORMATEX format = {};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = 2;
  format.nSamplesPerSec = RATE;
  format.wBitsPerSample = 16;
  format.nBlockAlign = 4;
  format.nAvgBytesPerSec = RATE * 4;
  source.client = activator->client;
  if (FAILED(source.client->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
                                       2000000, 0, &format, nullptr))) return false;
  source.event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (FAILED(source.client->SetEventHandle(source.event)) ||
      FAILED(source.client->GetService(IID_PPV_ARGS(&source.capture))) ||
      FAILED(source.client->Start())) return false;
  return true;
}

static void close(Source& source) {
  if (source.client) source.client->Stop();
  if (source.event) CloseHandle(source.event);
  source = Source();
}

// Забрать всё, что накопилось; false — программа закрылась.
static bool drain(Source& source) {
  UINT32 packet = 0;
  while (true) {
    if (FAILED(source.capture->GetNextPacketSize(&packet))) return false;
    if (!packet) return true;
    BYTE* data = nullptr;
    UINT32 frames = 0;
    DWORD flags = 0;
    if (FAILED(source.capture->GetBuffer(&data, &frames, &flags, nullptr, nullptr))) return false;
    const short* samples = (const short*)data;
    for (UINT32 i = 0; i < frames; i++)
      source.buffer.push_back((flags & AUDCLNT_BUFFERFLAGS_SILENT) ? 0 : (samples[i * 2] + samples[i * 2 + 1]) / 2);
    source.capture->ReleaseBuffer(frames);
    // Не копим больше 0,3 с — иначе звук отстанет от картинки.
    if (source.buffer.size() > RATE * 3 / 10) source.buffer.erase(source.buffer.begin(), source.buffer.end() - RATE / 10);
  }
}

static int capture(const std::vector<std::wstring>& muted) {
  _setmode(_fileno(stdout), _O_BINARY);
  auto isMuted = [&](const std::wstring& name) {
    for (auto& m : muted) if (_wcsicmp(m.c_str(), name.c_str()) == 0) return true;
    return false;
  };
  // Само приложение (MU Station; до 1.4 exe звался «Mac Utils Share.exe») зрителям не звучит.
  const std::wstring selfNames[] = { L"MU Station.exe", L"Mac Utils Share.exe" };
  auto isSelf = [&](const std::wstring& name) {
    for (auto& n : selfNames) if (_wcsicmp(n.c_str(), name.c_str()) == 0) return true;
    return false;
  };
  std::map<DWORD, Source> sources;
  LARGE_INTEGER frequency, start, now;
  QueryPerformanceFrequency(&frequency);
  QueryPerformanceCounter(&start);
  long long produced = 0;           // кадров 48 кГц выдано
  ULONGLONG lastScan = 0;
  std::vector<short> out;
  const int CHUNK = RATE / 50;      // 20 мс
  while (true) {
    ULONGLONG tick = GetTickCount64();
    if (tick - lastScan > 2000) {
      lastScan = tick;
      auto procs = processes();
      std::set<DWORD> candidates;
      for (DWORD pid : audioPids()) {
        auto it = procs.find(pid);
        if (it != procs.end() && !isMuted(it->second.name) && !isSelf(it->second.name))
          candidates.insert(pid);
      }
      // Дочерние процессы уже входят в «дерево» родителя — второй раз не берём, иначе звук удвоится.
      std::set<DWORD> roots;
      for (DWORD pid : candidates) {
        bool covered = false;
        std::set<DWORD> visited{pid};
        for (auto it = procs.find(pid); it != procs.end() && visited.insert(it->second.parent).second;
             it = procs.find(it->second.parent)) {
          if (candidates.count(it->second.parent)) { covered = true; break; }
        }
        if (!covered) roots.insert(pid);
      }
      for (auto it = sources.begin(); it != sources.end();) {
        if (!roots.count(it->first)) { close(it->second); it = sources.erase(it); } else ++it;
      }
      for (DWORD pid : roots) {
        if (sources.count(pid)) continue;
        Source source;
        if (open(pid, source)) sources[pid] = std::move(source); else close(source);
      }
    }
    for (auto it = sources.begin(); it != sources.end();) {
      if (!drain(it->second)) { close(it->second); it = sources.erase(it); } else ++it;
    }
    QueryPerformanceCounter(&now);
    long long due = (now.QuadPart - start.QuadPart) * RATE / frequency.QuadPart;
    if (due - produced > RATE / 2) produced = due - CHUNK;  // отстали (сон, зависание) — не догоняем
    while (due - produced >= CHUNK) {
      for (int i = 0; i < CHUNK; i += 2) {
        int mix[2] = {0, 0};
        for (auto& [pid, source] : sources) {
          for (int k = 0; k < 2; k++) mix[k] += i + k < (int)source.buffer.size() ? source.buffer[i + k] : 0;
        }
        int value = (mix[0] + mix[1]) / 2;  // 48 → 24 кГц
        out.push_back((short)std::clamp(value, -32768, 32767));
      }
      for (auto& [pid, source] : sources)
        source.buffer.erase(source.buffer.begin(), source.buffer.begin() + std::min<size_t>(CHUNK, source.buffer.size()));
      produced += CHUNK;
    }
    if (out.size() >= 2400) {  // по 0,1 с
      if (fwrite(out.data(), 2, out.size(), stdout) != out.size() || fflush(stdout) != 0) return 0;
      out.clear();
    }
    Sleep(10);
  }
}

// ---- Где окно (для меток зрителей поверх транслируемого окна) ----

static int track(HWND window) {
  RECT last = {};
  bool hidden = false;
  while (IsWindow(window)) {
    if (IsIconic(window) || !IsWindowVisible(window)) {
      if (!hidden) { printf("hidden\n"); fflush(stdout); hidden = true; }
    } else {
      RECT rect = {};
      if (FAILED(DwmGetWindowAttribute(window, DWMWA_EXTENDED_FRAME_BOUNDS, &rect, sizeof(rect)))) GetWindowRect(window, &rect);
      if (hidden || memcmp(&rect, &last, sizeof(rect)) != 0) {
        last = rect;
        hidden = false;
        if (printf("%ld %ld %ld %ld\n", rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top) < 0 || fflush(stdout) != 0) return 0;
      }
    }
    Sleep(200);
  }
  printf("gone\n");
  return 0;
}

// ---- Окно меток: физические пиксели и исключение из захвата ----

#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

// Electron ставит окна в DIP, а окно, созданное на мониторе с другим масштабом, живёт с DPI основного монитора: его DIP
// не совпадают с монитором. Здесь — сразу физические пиксели (помощник Per-Monitor V2); что вышло, проверяет приложение.
static int place(HWND window, int x, int y, int w, int h) {
  if (!IsWindow(window)) return 1;
  // SWP_NOSENDCHANGING: окно не успевает «поправить» размер в WM_WINDOWPOSCHANGING (ужатие до рабочей области).
  SetWindowPos(window, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE | SWP_NOSENDCHANGING);
  RECT after = {};
  GetWindowRect(window, &after);
  if (after.right - after.left != w || after.bottom - after.top != h) SetWindowPos(window, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE | SWP_NOSENDCHANGING | SWP_FRAMECHANGED);
  RECT rect = {};
  GetWindowRect(window, &rect);
  printf("%ld %ld %ld %ld %u\n", rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, GetDpiForWindow(window));
  return 0;
}

// SetWindowDisplayAffinity принимает только окна своего процесса (документация Microsoft), поэтому исключение ставит
// само приложение (setContentProtection), а здесь — попытка (err покажет отказ) и проверка: GetWindowDisplayAffinity
// читает окно любого процесса.
static int protect(HWND window) {
  if (!IsWindow(window)) return 1;
  DWORD error = 0;
  if (!SetWindowDisplayAffinity(window, WDA_EXCLUDEFROMCAPTURE)) error = GetLastError();
  DWORD affinity = 0;
  if (!GetWindowDisplayAffinity(window, &affinity)) affinity = 0;
  printf("affinity=0x%lx err=%lu exstyle=0x%lx\n", affinity, error, (unsigned long)GetWindowLongPtrW(window, GWL_EXSTYLE));
  return 0;
}

// ---- Общий буфер: слежение за буфером Windows (замена clip-watch.ps1) ----
// clip-watch.ps1 ждал stdin через [Console]::In.ReadLineAsync(): в PowerShell 5.1 (.NET Framework) он при перенаправленном
// stdin выполняется синхронно — поток стоял на чтении, сообщения окна не разбирались, WM_CLIPBOARDUPDATE не доходил
// (журнал ПК 29.11: «наблюдатель запущен», изменений нет). Здесь окна и очереди сообщений нет вовсе — только счётчик.

// stdin Share: пустая строка (или любые данные) либо разрыв трубы — пора выходить. Не труба (запуск руками) — не проверяем.
static bool stopRequested(HANDLE in) {
  if (GetFileType(in) != FILE_TYPE_PIPE) return false;
  DWORD avail = 0;
  if (!PeekNamedPipe(in, nullptr, 0, nullptr, &avail, nullptr)) return true;
  return avail > 0;
}

// Маркер скрытого содержимого (DWORD): -1 — нет, 0/1 — значение, 2 — есть, но не прочитать (буфер занят).
static int clipMarker(UINT format) {
  if (!format || !IsClipboardFormatAvailable(format)) return -1;
  for (int i = 0; i < 5; i++) {
    if (OpenClipboard(nullptr)) {
      int value = 2;
      HANDLE h = GetClipboardData(format);
      if (h) {
        void* p = GlobalLock(h);
        if (p && GlobalSize(h) >= sizeof(DWORD)) value = *(const DWORD*)p ? 1 : 0;
        if (p) GlobalUnlock(h);
      }
      CloseClipboard();
      return value;
    }
    Sleep(20);
  }
  return 2;
}

static int clipwatch() {
  const UINT exclude = RegisterClipboardFormatW(L"ExcludeClipboardContentFromMonitorProcessing");
  const UINT history = RegisterClipboardFormatW(L"CanIncludeInClipboardHistory");
  const UINT cloud = RegisterClipboardFormatW(L"CanUploadToCloudClipboard");
  const UINT png = RegisterClipboardFormatW(L"PNG");
  HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
  DWORD last = GetClipboardSequenceNumber();
  if (printf("ready %lu\n", last) < 0 || fflush(stdout) != 0) return 0;
  while (!stopRequested(in)) {
    Sleep(250);
    const DWORD seq = GetClipboardSequenceNumber();
    if (seq == last) continue;
    last = seq;
    const bool text = IsClipboardFormatAvailable(CF_UNICODETEXT) || IsClipboardFormatAvailable(CF_TEXT);
    const bool image = IsClipboardFormatAvailable(CF_DIB) || IsClipboardFormatAvailable(CF_DIBV5) || (png && IsClipboardFormatAvailable(png));
    const bool files = IsClipboardFormatAvailable(CF_HDROP);
    // Пароли: «Exclude…» — скрыто всегда; «CanInclude…»/«CanUpload…» — скрыто, когда значение 0 (или его не прочитать).
    const int h = clipMarker(history), c = clipMarker(cloud);
    const bool concealed = (exclude && IsClipboardFormatAvailable(exclude)) || h == 0 || h == 2 || c == 0 || c == 2;
    if (printf("change %lu %d %d %d %d\n", seq, text ? 1 : 0, image ? 1 : 0, files ? 1 : 0, concealed ? 1 : 0) < 0 || fflush(stdout) != 0) return 0;
  }
  return 0;
}

// ---------- session: сеанс Windows (этап «Сервер»: RDP-сеанс, отключение, блокировка) ----------

static std::string jsonString(const std::wstring& text) {
  std::string out = "\"";
  for (unsigned char ch : utf8(text)) {
    if (ch == '"' || ch == '\\') { out += '\\'; out += (char)ch; }
    else if (ch < 0x20) { char buf[8]; snprintf(buf, sizeof(buf), "\\u%04x", ch); out += buf; }
    else out += (char)ch;
  }
  return out + "\"";
}

// Одно поле сеанса: WTSFreeMemory — сразу после копирования.
template <typename T> static bool wtsQuery(DWORD sid, WTS_INFO_CLASS what, T* out) {
  LPWSTR buf = nullptr; DWORD bytes = 0;
  if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, sid, what, &buf, &bytes) || !buf) return false;
  const bool ok = bytes >= sizeof(T);
  if (ok) memcpy(out, buf, sizeof(T));
  WTSFreeMemory(buf);
  return ok;
}

static std::wstring wtsText(DWORD sid, WTS_INFO_CLASS what) {
  LPWSTR buf = nullptr; DWORD bytes = 0;
  if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, sid, what, &buf, &bytes) || !buf) return L"";
  std::wstring text(buf);
  WTSFreeMemory(buf);
  return text.size() > 64 ? text.substr(0, 64) : text;
}

// Буфер RDP переносит rdpclip.exe этого сеанса: нет процесса — перенаправление буфера в клиенте выключено.
static bool rdpclipRunning(DWORD sid) {
  bool found = false;
  HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap == INVALID_HANDLE_VALUE) return false;
  PROCESSENTRY32W entry = { sizeof(entry) };
  for (BOOL ok = Process32FirstW(snap, &entry); ok && !found; ok = Process32NextW(snap, &entry)) {
    DWORD psid = 0;
    if (_wcsicmp(entry.szExeFile, L"rdpclip.exe") == 0 && ProcessIdToSessionId(entry.th32ProcessID, &psid) && psid == sid) found = true;
  }
  CloseHandle(snap);
  return found;
}

static std::string sessionLine(DWORD sid) {
  USHORT proto = 0; INT state = -1; LONG locked = -1;
  wtsQuery(sid, WTSClientProtocolType, &proto);
  wtsQuery(sid, WTSConnectState, &state);
  // WTSSessionInfoEx: SessionFlags — WTS_SESSIONSTATE_LOCK (0) / UNLOCK (1) / UNKNOWN (Windows 10+; на Windows 7 перевёрнуто).
  PWTSINFOEXW ex = nullptr; DWORD bytes = 0;
  if (WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, sid, WTSSessionInfoEx, (LPWSTR*)&ex, &bytes) && ex) {
    if (ex->Level == 1) {
      const LONG flags = ex->Data.WTSInfoExLevel1.SessionFlags;
      locked = flags == WTS_SESSIONSTATE_LOCK ? 1 : flags == WTS_SESSIONSTATE_UNLOCK ? 0 : -1;
    }
    WTSFreeMemory(ex);
  }
  std::wstring client, addr;
  int w = 0, h = 0;
  if (proto == 2) {
    client = wtsText(sid, WTSClientName);
    WTS_CLIENT_ADDRESS a = {};
    if (wtsQuery(sid, WTSClientAddress, &a) && a.AddressFamily == 2 /* AF_INET: winsock не подключаем */) {
      wchar_t buf[32];
      swprintf(buf, 32, L"%u.%u.%u.%u", a.Address[2], a.Address[3], a.Address[4], a.Address[5]);
      addr = buf;
    }
    WTS_CLIENT_DISPLAY d = {};
    if (wtsQuery(sid, WTSClientDisplay, &d)) { w = (int)d.HorizontalResolution; h = (int)d.VerticalResolution; }
  }
  char head[160];
  snprintf(head, sizeof(head), "{\"sid\":%lu,\"proto\":%u,\"state\":%d,\"locked\":%ld,\"w\":%d,\"h\":%d,\"rdpclip\":%d,",
    sid, (unsigned)proto, state, locked, w, h, proto == 2 && rdpclipRunning(sid) ? 1 : 0);
  return std::string(head) + "\"client\":" + jsonString(client) + ",\"addr\":" + jsonString(addr) + "}";
}

static int session() {
  HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
  DWORD sid = 0;
  if (!ProcessIdToSessionId(GetCurrentProcessId(), &sid)) return 1;
  std::string last;
  while (true) {
    const std::string line = sessionLine(sid);
    if (line != last) {
      last = line;
      if (printf("%s\n", line.c_str()) < 0 || fflush(stdout) != 0) return 0;
    }
    for (int i = 0; i < 8; i++) { if (stopRequested(in)) return 0; Sleep(250); }
  }
}

int wmain(int argc, wchar_t** argv) {
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  if (argc < 2) return 2;
  std::wstring command = argv[1];
  if (command == L"track" && argc > 2) return track((HWND)(INT_PTR)_wcstoi64(argv[2], nullptr, 10));
  if (command == L"place" && argc > 6)
    return place((HWND)(INT_PTR)_wcstoi64(argv[2], nullptr, 10), _wtoi(argv[3]), _wtoi(argv[4]), _wtoi(argv[5]), _wtoi(argv[6]));
  if (command == L"protect" && argc > 2) return protect((HWND)(INT_PTR)_wcstoi64(argv[2], nullptr, 10));
  if (command == L"clipwatch") return clipwatch();
  if (command == L"session") return session();
  if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return 1;
  if (command == L"list") return list();
  if (command == L"capture") return capture(std::vector<std::wstring>(argv + 2, argv + argc));
  return 2;
}
