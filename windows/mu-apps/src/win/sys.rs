//! Окна, процессы и время. Обёртки без указателей наружу.
use super::log::{quit, say};
use crate::geo::Area;
use crate::lock;
use crate::wire::{kind_of, Kind};
use std::sync::{Mutex, OnceLock};
use windows::core::BOOL;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Performance::*;
use windows::Win32::System::Threading::*;
use windows::Win32::UI::Input::KeyboardAndMouse::IsWindowEnabled;
use windows::Win32::UI::WindowsAndMessaging::*;

/// Окно как число: его можно хранить и передавать между потоками. Исчезнувшее окно не опасно —
/// Windows на него отвечает ошибкой.
pub type Hwnd = isize;
pub fn hw(h: Hwnd) -> HWND {
    HWND(h as *mut _)
}
pub fn code(e: &windows::core::Error) -> String {
    format!("0x{:08X}", e.code().0 as u32)
}

/// Время в 100 нс — та же шкала, что у кадров захвата.
pub fn now100() -> i64 {
    static FREQ: OnceLock<i64> = OnceLock::new();
    let f = *FREQ.get_or_init(|| {
        let mut f = 0;
        // SAFETY: пишет в свою переменную.
        let _ = unsafe { QueryPerformanceFrequency(&mut f) };
        f.max(1)
    });
    let mut c = 0;
    // SAFETY: пишет в свою переменную.
    let _ = unsafe { QueryPerformanceCounter(&mut c) };
    (i128::from(c) * 10_000_000 / i128::from(f)) as i64
}

/// Событие, которым кадры и кодировщик будят главный цикл.
pub struct Wake(isize);
impl Wake {
    pub fn new() -> windows::core::Result<Self> {
        // SAFETY: безымянное событие без атрибутов.
        unsafe { CreateEventW(None, false, false, None) }.map(|h| Self(h.0 as isize))
    }
    pub fn set(&self) {
        // SAFETY: описатель живёт, пока жив `Wake`.
        let _ = unsafe { SetEvent(HANDLE(self.0 as *mut _)) };
    }
    pub fn wait(&self, ms: u32) {
        // SAFETY: то же.
        unsafe { WaitForSingleObject(HANDLE(self.0 as *mut _), ms) };
    }
}
impl Drop for Wake {
    fn drop(&mut self) {
        // SAFETY: закрываем свой описатель один раз.
        let _ = unsafe { CloseHandle(HANDLE(self.0 as *mut _)) };
    }
}

/// Открытый процесс: пока он у нас, Windows не отдаст его номер другому.
pub struct Process {
    handle: isize,
    pub pid: u32,
}
impl Process {
    pub fn open(pid: u32) -> windows::core::Result<Self> {
        // SAFETY: проверяет сама Windows; описатель закрываем в Drop.
        let h = unsafe { OpenProcess(PROCESS_SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, false, pid) }?;
        Ok(Self { handle: h.0 as isize, pid })
    }
    pub fn alive(&self) -> bool {
        // SAFETY: описатель живёт, пока жив `Process`.
        unsafe { WaitForSingleObject(HANDLE(self.handle as *mut _), 0) == WAIT_TIMEOUT }
    }
}
impl Drop for Process {
    fn drop(&mut self) {
        // SAFETY: закрываем свой описатель один раз.
        let _ = unsafe { CloseHandle(HANDLE(self.handle as *mut _)) };
    }
}

fn class_name(h: Hwnd) -> String {
    let mut b = [0u16; 128];
    // SAFETY: длину буфера Windows получает вместе с ним.
    let n = unsafe { GetClassNameW(hw(h), &mut b) }.max(0) as usize;
    String::from_utf16_lossy(&b[..n.min(b.len())])
}
pub fn title(h: Hwnd) -> String {
    let mut b = [0u16; 256];
    // SAFETY: чужому окну сообщение не шлётся, Windows берёт сохранённый заголовок.
    let n = unsafe { GetWindowTextW(hw(h), &mut b) }.max(0) as usize;
    String::from_utf16_lossy(&b[..n.min(b.len())])
}
pub fn kind(h: Hwnd, main: Hwnd) -> Kind {
    if h == main {
        return Kind::Main;
    }
    // SAFETY: только чтение свойств окна.
    let (style, on) = unsafe { (GetWindowLongPtrW(hw(h), GWL_STYLE) as u32, IsWindowEnabled(hw(main)).as_bool()) };
    kind_of(&class_name(h), style & WS_CAPTION.0 == WS_CAPTION.0, !on)
}
fn pid_of(h: Hwnd) -> u32 {
    let mut p = 0;
    // SAFETY: пишет в свою переменную.
    unsafe { GetWindowThreadProcessId(hw(h), Some(&mut p)) };
    p
}
fn root_owner(h: Hwnd) -> Hwnd {
    // SAFETY: только чтение.
    unsafe { GetAncestor(hw(h), GA_ROOTOWNER) }.0 as isize
}
pub fn visible(h: Hwnd) -> bool {
    // SAFETY: только чтение; для исчезнувшего окна ответ «нет».
    unsafe { IsWindowVisible(hw(h)) }.as_bool()
}
pub fn minimized(h: Hwnd) -> bool {
    // SAFETY: только чтение.
    unsafe { IsIconic(hw(h)) }.as_bool()
}
pub fn hung(h: Hwnd) -> bool {
    // SAFETY: только чтение, окно не ждём.
    unsafe { IsHungAppWindow(hw(h)) }.as_bool()
}

fn area(r: RECT) -> Area {
    Area::new(r.left, r.top, r.right, r.bottom)
}
pub fn outer_rect(h: Hwnd) -> Area {
    let mut r = RECT::default();
    // SAFETY: пишет в свою переменную.
    let _ = unsafe { GetWindowRect(hw(h), &mut r) };
    area(r)
}
fn dwm<T: Default>(h: Hwnd, what: DWMWINDOWATTRIBUTE) -> Option<T> {
    let mut v = T::default();
    // SAFETY: размер передаём вместе с адресом; тип под атрибут выбирает вызывающий в этом файле.
    unsafe { DwmGetWindowAttribute(hw(h), what, &mut v as *mut T as *mut _, size_of::<T>() as u32) }.ok().map(|()| v)
}
/// Видимые границы окна, без прозрачных полей.
pub fn frame_rect(h: Hwnd) -> Area {
    dwm::<RECT>(h, DWMWA_EXTENDED_FRAME_BOUNDS).map(area).filter(|r| !r.empty()).unwrap_or_else(|| outer_rect(h))
}

unsafe extern "system" fn enum_cb(h: HWND, l: LPARAM) -> BOOL {
    // SAFETY: в `l` — адрес вектора из `app_windows`, он жив всё время перебора.
    unsafe { (*(l.0 as *mut Vec<Hwnd>)).push(h.0 as isize) };
    true.into()
}
/// Видимые окна программы сверху вниз. Только её собственного процесса: владельцем своего окна главное окно
/// программы может назвать и чужой процесс (накладка, ввод паролей), поэтому владелец ничего не доказывает.
/// Окна других процессов появятся здесь вместе со списком разрешённых потомков из спецификации.
pub fn app_windows(pid: u32) -> Vec<(Hwnd, Area)> {
    let mut all: Vec<Hwnd> = vec![];
    // SAFETY: перебор идёт здесь же, до выхода из функции.
    let _ = unsafe { EnumWindows(Some(enum_cb), LPARAM(&mut all as *mut _ as isize)) };
    all.into_iter()
        .filter(|&h| visible(h) && !minimized(h))
        .filter(|&h| pid_of(h) == pid)
        .filter(|&h| dwm::<u32>(h, DWMWA_CLOAKED).unwrap_or(0) == 0 && class_name(h) != "SysShadow")
        .map(|h| (h, frame_rect(h)))
        .filter(|(_, r)| r.w() > 2 && r.h() > 2)
        .collect()
}
/// Главное окно: самое большое из видимых без настоящего владельца. У старых программ владелец бывает спрятанный
/// или пустой, он не считается.
pub fn find_main(pid: u32) -> Option<Hwnd> {
    let real = |o: Hwnd| visible(o) && !outer_rect(o).empty();
    app_windows(pid)
        .into_iter()
        .filter(|(h, r)| r.w() > 120 && r.h() > 80 && (root_owner(*h) == *h || !real(root_owner(*h))))
        .max_by_key(|(_, r)| i64::from(r.w()) * i64::from(r.h()))
        .map(|w| w.0)
}
/// (весь экран, рабочая область) там, где стоит окно.
pub fn monitor(h: Hwnd) -> (Area, Area) {
    let mut mi = MONITORINFO { cbSize: size_of::<MONITORINFO>() as u32, ..Default::default() };
    // SAFETY: размер структуры указан.
    let _ = unsafe { GetMonitorInfoW(MonitorFromWindow(hw(h), MONITOR_DEFAULTTONEAREST), &mut mi) };
    (area(mi.rcMonitor), area(mi.rcWork))
}

pub fn restore(h: Hwnd) {
    // SAFETY: асинхронно, зависшая программа нас не остановит.
    let _ = unsafe { ShowWindowAsync(hw(h), SW_RESTORE) };
}
/// Просит окно занять видимый размер `w`×`h`. Что вышло, видно потом по `frame_rect`.
pub fn resize(h: Hwnd, w: i32, ht: i32) {
    // SAFETY: только чтение.
    if unsafe { IsZoomed(hw(h)) }.as_bool() {
        restore(h);
    }
    let p = crate::geo::place_window(frame_rect(h), outer_rect(h), monitor(h).1, w, ht);
    // SAFETY: асинхронно, без активации и смены порядка окон.
    let _ = unsafe { SetWindowPos(hw(h), None, p.l, p.t, p.w(), p.h(), SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS) };
}

/// Настройки процесса и потока съёмки.
pub fn prepare() -> windows::core::Result<()> {
    use windows::Win32::Media::{timeBeginPeriod, MediaFoundation::*};
    use windows::Win32::System::WinRT::{RoInitialize, RO_INIT_MULTITHREADED};
    use windows::Win32::UI::HiDpi::*;
    // SAFETY: вызывается один раз, до создания окон и объектов.
    unsafe {
        let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        let _ = RoInitialize(RO_INIT_MULTITHREADED);
        MFStartup(MF_VERSION, MFSTARTUP_FULL)?;
        let _ = timeBeginPeriod(1);
        let _ = SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_ABOVE_NORMAL);
    }
    Ok(())
}

/// Где сейчас главный цикл и с какого времени.
static STEP: Mutex<(&str, i64)> = Mutex::new(("", 0));
/// Отмечает шаг главного цикла.
pub fn step(name: &'static str) {
    *lock(&STEP) = (name, now100());
}
/// Главный цикл не должен стоять. Встал — называем шаг и выходим: MU Station запустит помощника заново.
pub fn watchdog() {
    step("старт");
    std::thread::spawn(|| {
        let mut told = false;
        loop {
            std::thread::sleep(std::time::Duration::from_millis(500));
            let (name, at) = *lock(&STEP);
            let stuck = now100() - at;
            if stuck > 20_000_000 && !told {
                say(format!("главный цикл стоит: {name}"));
            }
            told = stuck > 20_000_000;
            if stuck > 80_000_000 {
                say(format!("главный цикл не ожил, выхожу: {name}"));
                quit(3);
            }
        }
    });
}
