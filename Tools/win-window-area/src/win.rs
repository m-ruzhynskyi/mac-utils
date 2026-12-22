//! Усе, що торкається WinAPI. `unsafe` — лише тут (ТЗ R2): кожен виклик — функція Windows із перевіреними
//! аргументами (буфери нашого розміру, дескриптори з самого WinAPI), пояснення — біля кожного блоку.

use std::cell::RefCell;
use std::ffi::c_void;
use std::mem::size_of;

use windows::core::{BOOL, PWSTR};
use windows::Win32::Foundation::{CloseHandle, HWND, LPARAM, RECT};
use windows::Win32::Graphics::Dwm::{DwmGetWindowAttribute, DWMWA_CLOAKED, DWMWA_EXTENDED_FRAME_BOUNDS};
use windows::Win32::Graphics::Gdi::{EnumDisplayMonitors, GetMonitorInfoW, MonitorFromWindow, HDC, HMONITOR, MONITORINFO, MONITOR_DEFAULTTONEAREST};
use windows::Win32::System::Console::{GetConsoleProcessList, SetConsoleOutputCP};
use windows::Win32::System::Threading::{OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION};
use windows::Win32::UI::Accessibility::{SetWinEventHook, UnhookWinEvent, HWINEVENTHOOK};
use windows::Win32::UI::HiDpi::{SetProcessDpiAwarenessContext, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2};
use windows::Win32::UI::WindowsAndMessaging::{
    DispatchMessageW, EnumWindows, GetMessageW, GetWindowTextW, GetWindowThreadProcessId, IsWindowVisible, PostQuitMessage, TranslateMessage, MSG,
    WINEVENT_OUTOFCONTEXT, WINEVENT_SKIPOWNPROCESS,
};

use crate::area::{is_lookalike, matches, Args, Rect, Report};

/// Події, після яких область могла змінитися: меню, переміщення й розмір, згортання (системні) і показ, приховування,
/// знищення, зміна місця вікон (об'єктні). Без таймера (ТЗ W5).
const EVENT_SYSTEM_MENUPOPUPSTART: u32 = 0x0006;
const EVENT_SYSTEM_MINIMIZEEND: u32 = 0x0017;
const EVENT_OBJECT_DESTROY: u32 = 0x8001;
const EVENT_OBJECT_LOCATIONCHANGE: u32 = 0x800B;
const OBJID_WINDOW: i32 = 0;
const CHILDID_SELF: i32 = 0;
const CP_UTF8: u32 = 65001;

/// Верхнє вікно системи.
struct Window {
    hwnd: HWND,
    pid: u32,
    title: String,
    rect: Rect,
}

/// Знайдене вікно програми: головне (найбільше з тих, що підходять) і процес.
struct Target {
    main: HWND,
    pid: u32,
    title: String,
    process: String,
}

pub fn run(args: &Args) -> i32 {
    // SAFETY: прості виклики без вказівників. Помилка (уже задано маніфестом, стара Windows) не заважає: тоді
    // координати можуть бути логічними — про це попереджаємо.
    unsafe {
        let _ = SetConsoleOutputCP(CP_UTF8);
        if SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2).is_err() {
            eprintln!("увага: не вдалося ввімкнути Per-Monitor DPI v2 — координати можуть бути не у фізичних пікселях");
        }
    }
    let Some(target) = find_target(
        |title, process| matches(&args.needle, title, process) && !is_lookalike(&args.needle, title, process),
        None,
    ) else {
        eprintln!("вікно «{}» не знайдено (частина заголовка чи імені процесу)", args.needle);
        return 1;
    };
    let Some(report) = report(&target) else {
        eprintln!("вікно «{}» не видно на жодному моніторі (згорнуте?)", target.title);
        return 1;
    };
    print_report(&report, args.json_only);
    if !args.watch {
        return 0;
    }
    watch(args, target, report)
}

/// Запущено подвійним клацанням: у консолі лише ми, і вона зникне разом з утилітою — тоді чекаємо Enter, щоб рядок
/// можна було скопіювати.
pub fn pause_if_own_console() {
    let mut pids = [0u32; 2];
    // SAFETY: буфер наш, довжину передає сам зріз; функція лише читає список процесів консолі.
    if unsafe { GetConsoleProcessList(&mut pids) } == 1 {
        eprintln!("Enter — закрити це вікно");
        let _ = std::io::stdin().read_line(&mut String::new());
    }
}

fn print_report(report: &Report, json_only: bool) {
    if !json_only {
        println!("{}", report.line());
    }
    println!("{}", report.json());
}

/// Стан стеження: функція-обробник подій WinAPI не має контексту, тож він — у змінній потоку.
struct Watching {
    pid: u32,
    json_only: bool,
    last: Option<Report>,
}

thread_local! {
    static WATCH: RefCell<Option<Watching>> = const { RefCell::new(None) };
}

fn watch(args: &Args, target: Target, first: Report) -> i32 {
    WATCH.with(|w| {
        *w.borrow_mut() = Some(Watching {
            pid: target.pid,
            json_only: args.json_only,
            last: Some(first),
        });
    });
    // SAFETY: обробник — `extern "system"` нашого модуля, живе весь час програми; без DLL (`WINEVENT_OUTOFCONTEXT`),
    // події лише процесу програми. Гачки знімаються перед виходом.
    let hooks = unsafe {
        let flags = WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS;
        [
            SetWinEventHook(
                EVENT_SYSTEM_MENUPOPUPSTART,
                EVENT_SYSTEM_MINIMIZEEND,
                None,
                Some(on_event),
                target.pid,
                0,
                flags,
            ),
            SetWinEventHook(
                EVENT_OBJECT_DESTROY,
                EVENT_OBJECT_LOCATIONCHANGE,
                None,
                Some(on_event),
                target.pid,
                0,
                flags,
            ),
        ]
    };
    if hooks.iter().any(|h| h.is_invalid()) {
        eprintln!("не вдалося стежити за вікном (SetWinEventHook)");
        unhook(&hooks);
        return 1;
    }
    eprintln!("стежу за «{}» — Ctrl+C, щоб вийти", target.title);
    let mut msg = MSG::default();
    // SAFETY: звичайний цикл повідомлень потоку; `msg` — наша змінна. Події WinEvent приходять сюди ж (out-of-context).
    unsafe {
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    unhook(&hooks);
    0
}

fn unhook(hooks: &[HWINEVENTHOOK]) {
    for hook in hooks.iter().filter(|h| !h.is_invalid()) {
        // SAFETY: дескриптор від SetWinEventHook, знімається один раз.
        unsafe {
            let _ = UnhookWinEvent(*hook);
        }
    }
}

/// Подія вікна програми: перерахувати область; змінилася — надрукувати. Вікно закрили — вийти.
unsafe extern "system" fn on_event(_: HWINEVENTHOOK, _event: u32, _hwnd: HWND, object: i32, child: i32, _: u32, _: u32) {
    if object != OBJID_WINDOW || child != CHILDID_SELF {
        return; // рух курсора, каретки, елементів усередині вікна — область вікна не змінюють
    }
    WATCH.with(|w| {
        let mut slot = w.borrow_mut();
        let Some(state) = slot.as_mut() else { return };
        let target = find_target(|_, _| true, Some(state.pid)); // заголовок міг змінитися — програма та сама
        match target.as_ref().and_then(report) {
            Some(report) => {
                if state.last.as_ref() != Some(&report) {
                    print_report(&report, state.json_only);
                    state.last = Some(report);
                }
            }
            None if target.is_none() => {
                eprintln!("вікно закрито");
                // SAFETY: завершує цикл повідомлень цього потоку.
                unsafe { PostQuitMessage(0) };
            }
            None => {
                if state.last.take().is_some() {
                    eprintln!("вікно не видно (згорнуте) — чекаю");
                }
            }
        }
    });
}

/// Область програми: головне вікно разом із видимими меню й діалогами того ж процесу на його моніторі.
fn report(target: &Target) -> Option<Report> {
    let (monitor_rect, number) = monitor_of(target.main)?;
    let parts: Vec<Rect> = top_windows().into_iter().filter(|w| w.pid == target.pid).map(|w| w.rect).collect();
    Report::new(&parts, monitor_rect, number, &target.process, &target.title)
}

/// Найбільше вікно із заголовком, яке підходить (`fits` — заголовок і процес); `pid` — лише цього процесу.
fn find_target(fits: impl Fn(&str, &str) -> bool, pid: Option<u32>) -> Option<Target> {
    let mut best: Option<(Window, String)> = None;
    for window in top_windows()
        .into_iter()
        .filter(|w| !w.title.is_empty() && pid.is_none_or(|p| p == w.pid))
    {
        let process = process_name(window.pid);
        if !fits(&window.title, &process) {
            continue;
        }
        let area = |w: &Window| i64::from(w.rect.width()) * i64::from(w.rect.height());
        if best.as_ref().is_none_or(|(b, _)| area(&window) > area(b)) {
            best = Some((window, process));
        }
    }
    best.map(|(w, process)| Target {
        main: w.hwnd,
        pid: w.pid,
        title: w.title,
        process,
    })
}

/// Видимі, не приховані DWM верхні вікна з непорожньою рамкою — згори вниз.
fn top_windows() -> Vec<Window> {
    let mut list: Vec<HWND> = Vec::new();
    // SAFETY: `lparam` — вказівник на наш `Vec`, живий до кінця синхронного виклику EnumWindows.
    unsafe {
        let _ = EnumWindows(Some(collect_window), LPARAM(&mut list as *mut Vec<HWND> as isize));
    }
    list.into_iter().filter_map(describe).collect()
}

unsafe extern "system" fn collect_window(hwnd: HWND, lparam: LPARAM) -> BOOL {
    // SAFETY: `lparam` — наш `&mut Vec<HWND>` з `top_windows`, інших викликів немає.
    let list = unsafe { &mut *(lparam.0 as *mut Vec<HWND>) };
    list.push(hwnd);
    BOOL(1)
}

fn describe(hwnd: HWND) -> Option<Window> {
    // SAFETY: `hwnd` — щойно від EnumWindows (могло зникнути — тоді виклики повертають помилку, не падають);
    // буфери й структури — наші, розмір передано.
    unsafe {
        if !IsWindowVisible(hwnd).as_bool() {
            return None;
        }
        let mut cloaked: u32 = 0;
        if DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &mut cloaked as *mut u32 as *mut c_void, size_of::<u32>() as u32).is_ok() && cloaked != 0 {
            return None; // інший віртуальний стіл, вікна UWP «за лаштунками»
        }
        let mut rect = RECT::default();
        DwmGetWindowAttribute(
            hwnd,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            &mut rect as *mut RECT as *mut c_void,
            size_of::<RECT>() as u32,
        )
        .ok()?;
        let rect = Rect::new(rect.left, rect.top, rect.right, rect.bottom);
        if rect.is_empty() {
            return None;
        }
        let mut pid: u32 = 0;
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
        let mut buf = [0u16; 512];
        let len = usize::try_from(GetWindowTextW(hwnd, &mut buf)).unwrap_or(0).min(buf.len());
        Some(Window {
            hwnd,
            pid,
            title: String::from_utf16_lossy(&buf[..len]),
            rect,
        })
    }
}

/// Ім'я файлу процесу («bravo.exe»); немає доступу (програма від адміністратора) — порожньо.
fn process_name(pid: u32) -> String {
    // SAFETY: дескриптор процесу лише для читання імені, закривається тут же; буфер наш, довжину передано.
    unsafe {
        let Ok(handle) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) else {
            return String::new();
        };
        let mut buf = [0u16; 1024];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(handle, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len).is_ok();
        let _ = CloseHandle(handle);
        if !ok {
            return String::new();
        }
        let path = String::from_utf16_lossy(&buf[..(len as usize).min(buf.len())]);
        path.rsplit(['\\', '/']).next().unwrap_or_default().to_string()
    }
}

/// Монітор вікна: межі у фізичних пікселях і номер з 1 у порядку Windows.
fn monitor_of(hwnd: HWND) -> Option<(Rect, usize)> {
    // SAFETY: структура наша, `cbSize` заповнено; дескриптор монітора — від MonitorFromWindow.
    let monitor = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
    let mut info = MONITORINFO {
        cbSize: size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    // SAFETY: див. вище.
    if !unsafe { GetMonitorInfoW(monitor, &mut info) }.as_bool() {
        return None;
    }
    let r = info.rcMonitor;
    let mut all: Vec<HMONITOR> = Vec::new();
    // SAFETY: `lparam` — наш `Vec`, живий до кінця синхронного виклику.
    unsafe {
        let _ = EnumDisplayMonitors(None, None, Some(collect_monitor), LPARAM(&mut all as *mut Vec<HMONITOR> as isize));
    }
    let number = all.iter().position(|m| *m == monitor).map_or(1, |i| i + 1);
    Some((Rect::new(r.left, r.top, r.right, r.bottom), number))
}

unsafe extern "system" fn collect_monitor(monitor: HMONITOR, _: HDC, _: *mut RECT, lparam: LPARAM) -> BOOL {
    // SAFETY: `lparam` — наш `&mut Vec<HMONITOR>` з `monitor_of`.
    let list = unsafe { &mut *(lparam.0 as *mut Vec<HMONITOR>) };
    list.push(monitor);
    BOOL(1)
}
