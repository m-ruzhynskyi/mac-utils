//! Усе, що торкається WinAPI. `unsafe` — лише тут (ТЗ R2): кожен виклик — функція Windows із перевіреними
//! аргументами (буфери нашого розміру, дескриптори з самого WinAPI), пояснення — біля кожного блоку.

use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::io::IsTerminal;
use std::mem::size_of;
use std::path::PathBuf;

use windows::core::{BOOL, PWSTR};
use windows::Win32::Foundation::{CloseHandle, HWND, LPARAM, POINT, RECT};
use windows::Win32::Graphics::Dwm::{DwmGetWindowAttribute, DWMWA_CLOAKED, DWMWA_EXTENDED_FRAME_BOUNDS};
use windows::Win32::Graphics::Gdi::{EnumDisplayMonitors, GetMonitorInfoW, MonitorFromWindow, HDC, HMONITOR, MONITORINFO, MONITOR_DEFAULTTONEAREST};
use windows::Win32::System::Console::{GetConsoleProcessList, SetConsoleOutputCP};
use windows::Win32::System::Diagnostics::ToolHelp::{CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS};
use windows::Win32::System::Threading::{OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION};
use windows::Win32::UI::Accessibility::{SetWinEventHook, UnhookWinEvent, HWINEVENTHOOK};
use windows::Win32::UI::HiDpi::{GetDpiForMonitor, SetProcessDpiAwarenessContext, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, MDT_EFFECTIVE_DPI};
use windows::Win32::UI::WindowsAndMessaging::{
    DispatchMessageW, EnumChildWindows, EnumWindows, GetForegroundWindow, GetMessageW, GetWindow, GetWindowLongPtrW, GetWindowPlacement,
    GetWindowRect, GetWindowTextW, GetWindowThreadProcessId, IsHungAppWindow, IsIconic, IsWindowVisible, IsZoomed, PostQuitMessage,
    SetWindowPlacement, SetWindowPos, ShowWindow, TranslateMessage, GWL_EXSTYLE, GWL_STYLE, GW_OWNER, MSG, SWP_NOACTIVATE, SWP_NOOWNERZORDER,
    SWP_NOZORDER, SW_RESTORE, SW_SHOWMINIMIZED, SW_SHOWMINNOACTIVE, SW_SHOWNORMAL, WINDOWPLACEMENT, WINDOWPLACEMENT_FLAGS, WINEVENT_OUTOFCONTEXT,
    WINEVENT_SKIPOWNPROCESS, WS_CAPTION, WS_EX_APPWINDOW, WS_EX_MDICHILD, WS_EX_TOOLWINDOW, WS_MAXIMIZEBOX,
};

use crate::area::{Args, Rect, Report, DEFAULTS};
use crate::family::{main_windows, pick, Window};
use crate::fit::{self, outcome, sticking_out, target, with_shadow, Outcome, Saved, Zoom};
use crate::pick::{ask, file_name, find, find_default, is_own_console, key, not_found, parse_saved, remembered, Program, Query};

/// Події, після яких область могла змінитися: інше активне вікно, меню, переміщення й розмір, згортання (системні) і
/// показ, приховування, знищення, порядок, зміна місця вікон (об'єктні). Без таймера (ТЗ W5).
const EVENT_SYSTEM_FOREGROUND: u32 = 0x0003;
const EVENT_SYSTEM_MINIMIZEEND: u32 = 0x0017;
const EVENT_OBJECT_DESTROY: u32 = 0x8001;
const EVENT_OBJECT_LOCATIONCHANGE: u32 = 0x800B;
const OBJID_WINDOW: i32 = 0;
const CHILDID_SELF: i32 = 0;
const CP_UTF8: u32 = 65001;

/// Файл пам'яті поруч з exe: лише шлях до вибраної програми.
const MEMORY: &str = "win-window-area.txt";
/// Файл поруч: якими були вікна до зміни розміру (номери й числа, без заголовків). Зникає, коли все повернуто.
const PLACES: &str = "win-window-area-back.txt";

pub fn run(args: &Args) -> i32 {
    // SAFETY: прості виклики без вказівників. Помилка (уже задано маніфестом, стара Windows) не заважає: тоді
    // координати можуть бути логічними — про це попереджаємо.
    unsafe {
        let _ = SetConsoleOutputCP(CP_UTF8);
        if SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2).is_err() {
            eprintln!("увага: не вдалося ввімкнути Per-Monitor DPI v2 — координати можуть бути не у фізичних пікселях");
        }
    }
    let own_console = own_console();
    let (mut query, mut choose, mut all, mut zoom) = (args.query.clone(), args.choose, args.all, args.zoom);
    if args.back {
        let code = back();
        if !own_console {
            return code;
        }
    }
    loop {
        let code = match select(query.as_ref(), choose) {
            Some(picked) => {
                query = remembered(&picked).or(query);
                show(args, &picked, all, zoom)
            }
            None => 1,
        };
        if !own_console {
            return code;
        }
        // Подвійне клацання чи перетягнутий exe: консоль зникне разом з утилітою — тримаємо, доки людина не закриє.
        (choose, zoom) = (false, None);
        eprint!("{MENU}");
        match read_line().as_deref() {
            Some("1") => all = false,
            Some("2") => all = true,
            Some("3") => (all, zoom) = (false, Some(Zoom::Small)),
            Some("4") => (all, zoom) = (false, Some(Zoom::Medium)),
            Some("5") => (all, zoom) = (false, Some(Zoom::Large)),
            Some("6") => {
                back();
            }
            Some("0") => choose = true,
            _ => return code,
        }
        eprintln!();
    }
}

const MENU: &str = "
1 — активне вікно програми ще раз
2 — усі її вікна однією рамкою
Розмір вікна програми під екран Mac (масштаб Windows не змінюється):
  3 — на весь екран ПК (на Mac дрібніше), 4 — середньо, 5 — менше вікно (на Mac крупніше), 6 — повернути, як було
0 — вибрати іншу програму
Enter — закрити: ";

/// Програма: задана (аргумент, минулий вибір у цьому запуску), інакше запам'ятована, інакше типова (`DEFAULTS`); не знайшлася чи підходить
/// кілька — список. Запам'ятовується лише свідомий вибір: зі списку чи за шляхом.
fn select(query: Option<&Query>, choose: bool) -> Option<Program> {
    let interactive = choose || std::io::stdin().is_terminal();
    if !choose {
        let saved = if query.is_none() { load() } else { None };
        let given = query.cloned().or(saved.clone());
        let list = programs();
        let (wanted, found) = match &given {
            Some(wanted) => (wanted.clone(), find(&list, wanted)),
            None => find_default(&list),
        };
        let by_path = matches!(wanted, Query::Path(_));
        match found.first() {
            // Одна програма — вона; кілька різних за частиною назви — хай вирішить людина.
            Some(best) if by_path || !interactive || found.iter().all(|c| c.exe == best.exe) => {
                if saved.is_some() {
                    eprintln!("Програма з минулого разу: {}", wanted.text());
                } else if by_path && given.is_some() {
                    save(best);
                }
                return Some((*best).clone());
            }
            Some(_) => eprintln!("«{}» підходить кільком програмам.", wanted.text()),
            None if given.is_none() => eprintln!("Не знайдено ні {}.", DEFAULTS.join(", ні ")),
            None => eprintln!("{}", not_found(&wanted)),
        }
        if !interactive {
            return None;
        }
    }
    match ask(programs, &mut std::io::stdin().lock(), &mut std::io::stderr()) {
        Ok(Some(picked)) => {
            save(&picked);
            Some(picked)
        }
        Ok(None) => None,
        Err(e) => {
            eprintln!("не вдалося прочитати відповідь: {e}");
            None
        }
    }
}

fn show(args: &Args, picked: &Program, all: bool, zoom: Option<Zoom>) -> i32 {
    let id = key(picked.path.as_deref(), &picked.exe);
    if let Some(zoom) = zoom {
        if let Err(problem) = resize(&id, zoom, args.mac) {
            eprintln!("{problem}");
            return 1;
        }
    }
    let report = match look(&id, all, &mut HashMap::new()) {
        Look::Seen(report) => report,
        Look::Hidden => {
            eprintln!(
                "Програму «{}» знайдено, але її вікна згорнуто. Розгорніть потрібне на ПК і повторіть.",
                picked.exe
            );
            return 1;
        }
        Look::Closed => {
            eprintln!("Вікна «{}» уже закрито.", picked.exe);
            return 1;
        }
    };
    print_report(&report, args.json_only);
    if picked.titles.len() > 1 {
        let what = if all {
            "узято всі видимі однією рамкою"
        } else {
            "узято активне (останнє, з яким працювали)"
        };
        eprintln!("Вікон у програми: {}, {what}.", picked.titles.len());
    }
    if picked.path.is_none() {
        eprintln!("Windows не показує шлях цієї програми: її, мабуть, запущено від адміністратора. Область правильна, але --watch може");
        eprintln!("не бачити змін, а клавіші й миша зі стриму до неї можуть не доходити.");
    }
    let monitors = monitors().len();
    if monitors > 1 {
        eprintln!(
            "Вікно на моніторі {} з {monitors}: MU Stream має показувати саме цей монітор.",
            report.monitor
        );
    }
    if args.watch {
        watch(args, id, &picked.exe, all, report)
    } else {
        0
    }
}

/// Вікно програми під пропорції Mac. Чіпає лише його: ні масштабу, ні роздільності, ні порядку вікон.
fn resize(id: &str, zoom: Zoom, mac: Option<(i32, i32)>) -> Result<(), String> {
    let windows = windows_of(id, &mut HashMap::new());
    // SAFETY: без аргументів; вікна може не бути — тоді нуль, якого немає серед вікон.
    let foreground = unsafe { GetForegroundWindow() }.0 as isize;
    // Усе згорнуто — беремо верхнє самостійне вікно: воно розгорнеться.
    let window = pick(&windows, foreground, false)
        .map(|(main, _)| main)
        .or_else(|| main_windows(&windows).first().copied())
        .ok_or("Вікна програми вже закрито.")?;
    let hwnd = HWND(window.id as *mut c_void);
    // SAFETY: лише запит; вікно зникло — false.
    if unsafe { IsHungAppWindow(hwnd) }.as_bool() {
        return Err("Програма зараз не відповідає — розмір не змінюю. Спробуйте трохи згодом.".to_string());
    }
    let before = placement(hwnd, window.pid, id).ok_or("Windows не дає прочитати місце вікна.")?;
    let mut saved = load_places();
    if fit::remember(&mut saved, before) {
        save_places(&saved)
            .map_err(|e| format!("Не вдалося записати {PLACES} поруч з утилітою ({e}), тож розмір не змінюю: не було б як повернути."))?;
    }
    // Згорнуте може повернутися одразу розгорнутим на весь екран, тому двічі.
    for _ in 0..2 {
        // SAFETY: дескриптор вікна; зникло — виклики нічого не роблять.
        unsafe {
            if IsIconic(hwnd).as_bool() || IsZoomed(hwnd).as_bool() {
                let _ = ShowWindow(hwnd, SW_RESTORE);
                settle();
            }
        }
    }
    let (start, shadowed) = frame_of(hwnd).zip(window_rect(hwnd)).ok_or("Вікно вже закрито.")?;
    let monitor = monitor_of(hwnd).ok_or("Монітор вікна не знайдено.")?;
    let work = work_area(hwnd).unwrap_or(monitor.0);
    let wanted = target(work, mac.unwrap_or((monitor.0.width(), monitor.0.height())), zoom);
    move_to(hwnd, with_shadow(wanted, shadowed, start)).map_err(|e| {
        format!("Windows не дала змінити розмір вікна ({e}). Якщо програму запущено від адміністратора, запустіть так само й утиліту.")
    })?;
    settle();
    let after = frame_of(hwnd).ok_or("Вікно вже закрито.")?;
    match outcome(start, wanted, after) {
        Outcome::Exact => eprintln!("Розмір вікна: {}×{}.", after.width(), after.height()),
        Outcome::Limited => eprintln!(
            "Програма не дає вікна {}×{}: справжній розмір — {}×{}, область — за ним.",
            wanted.width(),
            wanted.height(),
            after.width(),
            after.height()
        ),
        Outcome::Fixed => eprintln!(
            "Програма не дає змінити розмір цього вікна: лишилося {}×{}.",
            after.width(),
            after.height()
        ),
    }
    let stuck = sticking_out(after, &inner_frames(hwnd));
    if stuck > 0 {
        eprintln!("Вікон усередині програми, що не перебудувалися й виходять за край: {stuck}. Розгорніть їх у самій програмі.");
    }
    eprintln!("Повернути, як було: 6 у меню або --back.");
    Ok(())
}

/// Повернути всім зміненим вікнам місце, розмір і стан.
fn back() -> i32 {
    let saved = load_places();
    if saved.is_empty() {
        eprintln!("Повертати нічого: розмір вікон утиліта не змінювала.");
        return 0;
    }
    let mut left = Vec::new();
    for old in saved {
        let hwnd = HWND(old.window as *mut c_void);
        if pid_of(hwnd) != old.pid || program_id(old.pid) != old.program {
            eprintln!("Вікно «{}» уже закрито — повертати нічого.", file_name(&old.program));
            continue;
        }
        match restore(hwnd, &old) {
            Ok(()) => eprintln!("Вікно «{}» повернуто, як було.", file_name(&old.program)),
            Err(e) => {
                eprintln!("Не вдалося повернути вікно «{}»: {e}", file_name(&old.program));
                left.push(old);
            }
        }
    }
    settle();
    let failed = !left.is_empty();
    if let Err(e) = save_places(&left) {
        eprintln!("не вдалося оновити {PLACES}: {e}");
    }
    i32::from(failed)
}

/// Дати програмі перебудувати вміст, перш ніж міряти.
fn settle() {
    std::thread::sleep(std::time::Duration::from_millis(400));
}

fn placement(hwnd: HWND, pid: u32, program: &str) -> Option<Saved> {
    let mut place = WINDOWPLACEMENT {
        length: size_of::<WINDOWPLACEMENT>() as u32,
        ..Default::default()
    };
    // SAFETY: структура наша, `length` заповнено.
    unsafe { GetWindowPlacement(hwnd, &mut place) }.ok()?;
    let n = place.rcNormalPosition;
    Some(Saved {
        window: hwnd.0 as isize,
        pid,
        show: place.showCmd,
        flags: place.flags.0,
        normal: Rect::new(n.left, n.top, n.right, n.bottom),
        rect: window_rect(hwnd)?,
        program: program.to_string(),
    })
}

fn restore(hwnd: HWND, old: &Saved) -> windows::core::Result<()> {
    let minimized = old.show == SW_SHOWMINIMIZED.0 as u32;
    let place = WINDOWPLACEMENT {
        length: size_of::<WINDOWPLACEMENT>() as u32,
        flags: WINDOWPLACEMENT_FLAGS(old.flags),
        showCmd: if minimized { SW_SHOWMINNOACTIVE.0 as u32 } else { old.show },
        ptMinPosition: POINT { x: -1, y: -1 },
        ptMaxPosition: POINT { x: -1, y: -1 },
        rcNormalPosition: RECT {
            left: old.normal.left,
            top: old.normal.top,
            right: old.normal.right,
            bottom: old.normal.bottom,
        },
    };
    // SAFETY: структура наша, `length` заповнено; чиє вікно, перевірено перед викликом.
    unsafe { SetWindowPlacement(hwnd, &place) }?;
    if old.show == SW_SHOWNORMAL.0 as u32 {
        move_to(hwnd, old.rect)?;
    }
    Ok(())
}

fn move_to(hwnd: HWND, r: Rect) -> windows::core::Result<()> {
    // SAFETY: дескриптор вікна й числа; порядок вікон і фокус не чіпаємо.
    unsafe {
        SetWindowPos(
            hwnd,
            None,
            r.left,
            r.top,
            r.width(),
            r.height(),
            SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_NOACTIVATE,
        )
    }
}

/// Повний прямокутник вікна, з невидимими краями.
fn window_rect(hwnd: HWND) -> Option<Rect> {
    let mut r = RECT::default();
    // SAFETY: структура наша.
    unsafe { GetWindowRect(hwnd, &mut r) }.ok()?;
    Some(Rect::new(r.left, r.top, r.right, r.bottom))
}

/// Видима рамка вікна у фізичних пікселях.
fn frame_of(hwnd: HWND) -> Option<Rect> {
    let mut r = RECT::default();
    // SAFETY: буфер — наша структура, розмір передано.
    unsafe {
        DwmGetWindowAttribute(
            hwnd,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            &mut r as *mut RECT as *mut c_void,
            size_of::<RECT>() as u32,
        )
    }
    .ok()?;
    Some(Rect::new(r.left, r.top, r.right, r.bottom))
}

/// Рамки видимих вікон усередині програми (MDI).
fn inner_frames(parent: HWND) -> Vec<Rect> {
    children(parent)
        .into_iter()
        .filter(|w| is_framed(*w))
        // SAFETY: лише запит; вікно зникло — false.
        .filter(|w| unsafe { IsWindowVisible(*w) }.as_bool())
        .filter_map(window_rect)
        .collect()
}

fn beside(name: &str) -> Option<PathBuf> {
    std::env::current_exe().ok()?.parent().map(|dir| dir.join(name))
}

fn load_places() -> Vec<Saved> {
    let text = beside(PLACES).and_then(|f| std::fs::read_to_string(f).ok());
    fit::parse_saved(&text.unwrap_or_default())
}

fn save_places(list: &[Saved]) -> std::io::Result<()> {
    let file = beside(PLACES).ok_or(std::io::ErrorKind::NotFound)?;
    if list.is_empty() {
        std::fs::remove_file(file)
    } else {
        std::fs::write(file, fit::write_saved(list))
    }
}

fn load() -> Option<Query> {
    parse_saved(&std::fs::read_to_string(beside(MEMORY)?).ok()?)
}

fn save(picked: &Program) {
    let Some((query, file)) = remembered(picked).zip(beside(MEMORY)) else {
        return;
    };
    if load().as_ref() == Some(&query) {
        return;
    }
    match std::fs::write(&file, format!("{}\r\n", query.text())) {
        Ok(()) => eprintln!("Запам'ятовано у {}", file.display()),
        Err(e) => eprintln!("не вдалося запам'ятати вибір ({}): {e}", file.display()),
    }
}

/// Рядок від людини без пробілів; `None` — введення скінчилося.
fn read_line() -> Option<String> {
    let mut line = String::new();
    match std::io::stdin().read_line(&mut line) {
        Ok(n) if n > 0 => Some(line.trim().to_string()),
        _ => None,
    }
}

/// У консолі лише ми: вона зникне разом з утилітою.
fn own_console() -> bool {
    let mut pids = [0u32; 2];
    // SAFETY: буфер наш, довжину передає сам зріз; функція лише читає список процесів консолі.
    unsafe { GetConsoleProcessList(&mut pids) == 1 }
}

pub fn pause_if_own_console() {
    if own_console() {
        eprintln!("Enter — закрити це вікно");
        let _ = read_line();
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
    /// Програма (`pick::key`): у неї може бути кілька процесів.
    id: String,
    all: bool,
    /// Чия програма процес — щоб не питати Windows на кожну подію.
    owners: HashMap<u32, String>,
    json_only: bool,
    last: Option<Report>,
}

thread_local! {
    static WATCH: RefCell<Option<Watching>> = const { RefCell::new(None) };
}

fn watch(args: &Args, id: String, exe: &str, all: bool, first: Report) -> i32 {
    WATCH.with(|w| {
        *w.borrow_mut() = Some(Watching {
            id,
            all,
            owners: HashMap::new(),
            json_only: args.json_only,
            last: Some(first),
        });
    });
    // SAFETY: обробник — `extern "system"` нашого модуля, живе весь час програми; без DLL (`WINEVENT_OUTOFCONTEXT`),
    // події всіх процесів: активним може стати вікно, якого ще немає; чужі відсіює обробник. Гачки знімаються перед виходом.
    let hooks = unsafe {
        let flags = WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS;
        [
            SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_MINIMIZEEND, None, Some(on_event), 0, 0, flags),
            SetWinEventHook(EVENT_OBJECT_DESTROY, EVENT_OBJECT_LOCATIONCHANGE, None, Some(on_event), 0, 0, flags),
        ]
    };
    if hooks.iter().any(|h| h.is_invalid()) {
        eprintln!("не вдалося стежити за вікном (SetWinEventHook)");
        unhook(&hooks);
        return 1;
    }
    eprintln!("стежу за «{exe}» — Ctrl+C, щоб вийти");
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

/// Подія вікна: якщо воно нашої програми — перерахувати область; змінилася — надрукувати. Усі вікна закрили — вийти.
unsafe extern "system" fn on_event(_: HWINEVENTHOOK, event: u32, hwnd: HWND, object: i32, child: i32, _: u32, _: u32) {
    if object != OBJID_WINDOW || child != CHILDID_SELF {
        return; // рух курсора, каретки, елементів усередині вікна — область вікна не змінюють
    }
    WATCH.with(|w| {
        let Ok(mut slot) = w.try_borrow_mut() else { return };
        let Some(state) = slot.as_mut() else { return };
        // Зміна активного вікна — завжди перевірка: так видно й програму, що зникла без власних подій.
        if event != EVENT_SYSTEM_FOREGROUND {
            let pid = pid_of(hwnd);
            // Знищене вікно вже не скаже, чиє воно, — тоді перевіряємо; решта подій зниклих вікон не важить.
            let ours = match pid {
                0 => event == EVENT_OBJECT_DESTROY,
                _ => *state.owners.entry(pid).or_insert_with(|| program_id(pid)) == state.id,
            };
            if !ours {
                return;
            }
        } else {
            state.owners.clear(); // Windows повторно використовує номери процесів
        }
        match look(&state.id, state.all, &mut state.owners) {
            Look::Seen(report) => {
                if state.last.as_ref() != Some(&report) {
                    print_report(&report, state.json_only);
                    state.last = Some(report);
                }
            }
            Look::Closed => {
                eprintln!("вікна програми закрито");
                // SAFETY: завершує цикл повідомлень цього потоку.
                unsafe { PostQuitMessage(0) };
            }
            Look::Hidden => {
                if state.last.take().is_some() {
                    eprintln!("вікна згорнуто — чекаю");
                }
            }
        }
    });
}

/// Що зараз видно від програми.
enum Look {
    Seen(Report),
    /// Вікна є, але згорнуті чи поза екранами.
    Hidden,
    Closed,
}

/// Область програми `id`: активне вікно з його меню й діалогами (чи всі вікна) на моніторі активного вікна.
fn look(id: &str, all: bool, owners: &mut HashMap<u32, String>) -> Look {
    let windows = windows_of(id, owners);
    if main_windows(&windows).is_empty() {
        return Look::Closed;
    }
    // SAFETY: без аргументів; вікна може не бути — тоді нуль, якого немає серед вікон.
    let foreground = unsafe { GetForegroundWindow() }.0 as isize;
    let report = pick(&windows, foreground, all).and_then(|(main, parts)| {
        let (screen, number) = monitor_of(HWND(main.id as *mut c_void))?;
        let exe = exe_of(main.pid).1;
        let report = Report::new(&parts, screen, number, &exe, &main.title)?;
        Some(Report {
            scale: scale_of(HWND(main.id as *mut c_void)),
            ..report
        })
    });
    report.map_or(Look::Hidden, Look::Seen)
}

fn windows_of(id: &str, owners: &mut HashMap<u32, String>) -> Vec<Window> {
    top_windows()
        .into_iter()
        .filter(|w| owners.entry(w.pid).or_insert_with(|| program_id(w.pid)) == id)
        .collect()
}

/// Шлях (якщо Windows його дає) та ім'я exe процесу.
fn exe_of(pid: u32) -> (Option<String>, String) {
    match process_path(pid) {
        Some(path) => {
            let exe = file_name(&path).to_string();
            (Some(path), exe)
        }
        None => (None, exe_names().remove(&pid).unwrap_or_default()),
    }
}

fn program_id(pid: u32) -> String {
    let (path, exe) = exe_of(pid);
    key(path.as_deref(), &exe)
}

/// Відкриті програми — по одній на exe, верхня перша. Без нас самих і без робочого стола з панеллю задач.
fn programs() -> Vec<Program> {
    let mut groups: Vec<(String, Program, Vec<Window>)> = Vec::new();
    let mut known: HashMap<u32, (Option<String>, String)> = HashMap::new();
    for (window, place) in all_top_windows() {
        let (path, exe) = known.entry(window.pid).or_insert_with(|| exe_of(window.pid)).clone();
        // Провідник: той самий процес тримає робочий стіл і панель задач — область була б на весь екран.
        if window.pid == std::process::id() || is_own_console(&window.title) || exe.eq_ignore_ascii_case("explorer.exe") {
            continue;
        }
        let id = key(path.as_deref(), &exe);
        let at = groups.iter().position(|(k, ..)| *k == id).unwrap_or_else(|| {
            groups.push((
                id,
                Program {
                    exe,
                    path,
                    ..Default::default()
                },
                Vec::new(),
            ));
            groups.len() - 1
        });
        let Some((_, program, windows)) = groups.get_mut(at) else { continue };
        let titled = !window.title.trim().is_empty();
        match place {
            Place::Screen => {
                let (tabs, rest) = inner_titles(&window);
                program.tabs.extend(tabs);
                program.inner.extend(rest);
                windows.push(window);
            }
            Place::Outside if titled && window.button => program.tabs.push(window.title),
            _ if titled => program.inner.push(window.title),
            _ => {}
        }
    }
    groups
        .into_iter()
        .filter_map(|(_, mut program, windows)| {
            let mains = main_windows(&windows);
            program.titles = mains.iter().map(|w| w.title.clone()).collect();
            program.minimized = mains.iter().all(|w| w.minimized);
            // Та сама вкладка буває і дочірнім вікном, і мініатюрою.
            let mut seen: HashSet<String> = program.titles.iter().cloned().collect();
            program.tabs.retain(|t| seen.insert(t.clone()));
            (!mains.is_empty()).then_some(program)
        })
        .collect()
}

fn pid_of(hwnd: HWND) -> u32 {
    let mut pid: u32 = 0;
    // SAFETY: вікно могло зникнути — тоді pid лишається нулем.
    unsafe { GetWindowThreadProcessId(hwnd, Some(&mut pid)) };
    pid
}

/// Верхні вікна згори вниз: ті, що на екрані або згорнуті.
fn top_windows() -> Vec<Window> {
    all_top_windows()
        .into_iter()
        .filter_map(|w| (w.1 == Place::Screen).then_some(w.0))
        .collect()
}

/// Де верхнє вікно.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Place {
    /// На моніторі або згорнуте.
    Screen,
    /// Видиме, але поза всіма моніторами: так програми тримають мініатюри вкладок для панелі задач.
    Outside,
    /// Невидиме, порожнє, приховане DWM.
    Hidden,
}

fn all_top_windows() -> Vec<(Window, Place)> {
    let mut list: Vec<HWND> = Vec::new();
    // SAFETY: `lparam` — вказівник на наш `Vec`, живий до кінця синхронного виклику EnumWindows.
    unsafe {
        let _ = EnumWindows(Some(collect_window), LPARAM(&mut list as *mut Vec<HWND> as isize));
    }
    let screens: Vec<Rect> = monitors().into_iter().filter_map(monitor_rect).collect();
    list.into_iter().map(|w| describe(w, &screens)).collect()
}

/// Назви всередині вікна: MDI-вікна та інші дочірні із заголовком — і решта дочірніх (кнопки, панелі) лише для пошуку.
fn inner_titles(window: &Window) -> (Vec<String>, Vec<String>) {
    let (mut tabs, mut rest) = (Vec::new(), Vec::new());
    for hwnd in children(HWND(window.id as *mut c_void)) {
        let title = title_of(hwnd);
        if !title.trim().is_empty() {
            if is_framed(hwnd) { &mut tabs } else { &mut rest }.push(title);
        }
    }
    (tabs, rest)
}

fn children(parent: HWND) -> Vec<HWND> {
    let mut list: Vec<HWND> = Vec::new();
    // SAFETY: `lparam` — наш `Vec`, живий до кінця синхронного виклику; вікно зникло — список лишиться порожнім.
    unsafe {
        let _ = EnumChildWindows(Some(parent), Some(collect_window), LPARAM(&mut list as *mut Vec<HWND> as isize));
    }
    list
}

/// Дочірнє вікно зі своїм заголовком, а не кнопка чи панель.
fn is_framed(hwnd: HWND) -> bool {
    // SAFETY: лише читання стилів; вікно зникло — нуль.
    let (style, extended) = unsafe { (GetWindowLongPtrW(hwnd, GWL_STYLE) as u32, GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32) };
    extended & WS_EX_MDICHILD.0 != 0 || style & WS_CAPTION.0 == WS_CAPTION.0
}

/// Заголовок вікна. Для чужих процесів Windows бере його з власної пам'яті, не питаючи програму, — не зависає.
fn title_of(hwnd: HWND) -> String {
    let mut buf = [0u16; 512];
    // SAFETY: буфер наш, довжину передає сам зріз.
    let len = usize::try_from(unsafe { GetWindowTextW(hwnd, &mut buf) }).unwrap_or(0).min(buf.len());
    String::from_utf16_lossy(&buf[..len])
}

unsafe extern "system" fn collect_window(hwnd: HWND, lparam: LPARAM) -> BOOL {
    // SAFETY: `lparam` — наш `&mut Vec<HWND>` з `all_top_windows` чи `children`, інших викликів немає.
    let list = unsafe { &mut *(lparam.0 as *mut Vec<HWND>) };
    list.push(hwnd);
    BOOL(1)
}

fn describe(hwnd: HWND, screens: &[Rect]) -> (Window, Place) {
    // SAFETY: `hwnd` — щойно від EnumWindows (могло зникнути — тоді виклики повертають помилку, не падають);
    // буфери й структури — наші, розмір передано.
    unsafe {
        let mut cloaked: u32 = 0;
        // Приховане DWM: інший віртуальний стіл, вікна UWP «за лаштунками».
        let cloaked =
            DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &mut cloaked as *mut u32 as *mut c_void, size_of::<u32>() as u32).is_ok() && cloaked != 0;
        let visible = IsWindowVisible(hwnd).as_bool() && !cloaked;
        let mut rect = RECT::default();
        let _ = DwmGetWindowAttribute(
            hwnd,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            &mut rect as *mut RECT as *mut c_void,
            size_of::<RECT>() as u32,
        );
        let rect = Rect::new(rect.left, rect.top, rect.right, rect.bottom);
        let minimized = IsIconic(hwnd).as_bool();
        let place = if visible && (minimized || screens.iter().any(|s| !s.intersection(&rect).is_empty())) {
            Place::Screen
        } else if visible && !rect.is_empty() {
            Place::Outside
        } else {
            Place::Hidden
        };
        let owner = GetWindow(hwnd, GW_OWNER).unwrap_or_default(); // без власника — помилка
        let mut frame = RECT::default();
        let ghost = !owner.is_invalid()
            && (!IsWindowVisible(owner).as_bool()
                || GetWindowRect(owner, &mut frame).is_err()
                || frame.left >= frame.right
                || frame.top >= frame.bottom);
        let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
        let extended = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
        // Правило панелі задач: кнопка — у вікон без власника (крім «інструментальних») і в тих, хто просить її сам. Є
        // програми, де всі вікна належать невидимому: там самостійне те, що розгортається на весь екран, решта — діалоги.
        let button = extended & WS_EX_APPWINDOW.0 != 0
            || (extended & WS_EX_TOOLWINDOW.0 == 0 && (owner.is_invalid() || ghost && style & WS_MAXIMIZEBOX.0 != 0));
        let window = Window {
            id: hwnd.0 as isize,
            pid: pid_of(hwnd),
            title: title_of(hwnd),
            rect,
            owner: owner.0 as isize,
            button,
            minimized,
        };
        (window, place)
    }
}

/// Повний шлях exe процесу; Windows не дає (зазвичай програма від адміністратора) — `None`.
fn process_path(pid: u32) -> Option<String> {
    // SAFETY: дескриптор процесу лише для читання імені, закривається тут же; буфер наш, довжину передано.
    unsafe {
        let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let mut buf = vec![0u16; 32768]; // найдовший шлях Windows
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(handle, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len).is_ok();
        let _ = CloseHandle(handle);
        ok.then(|| String::from_utf16_lossy(&buf[..(len as usize).min(buf.len())]))
            .filter(|p| !p.is_empty())
    }
}

/// Імена exe всіх процесів. Прав на самі процеси не треба, тож видно й запущені від адміністратора.
fn exe_names() -> HashMap<u32, String> {
    let mut names = HashMap::new();
    // SAFETY: знімок закривається тут же; структура наша, `dwSize` заповнено.
    unsafe {
        let Ok(snapshot) = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) else {
            return names;
        };
        let mut entry = PROCESSENTRY32W {
            dwSize: size_of::<PROCESSENTRY32W>() as u32,
            ..Default::default()
        };
        let mut more = Process32FirstW(snapshot, &mut entry).is_ok();
        while more {
            let len = entry.szExeFile.iter().position(|c| *c == 0).unwrap_or(entry.szExeFile.len());
            names.insert(entry.th32ProcessID, String::from_utf16_lossy(&entry.szExeFile[..len]));
            more = Process32NextW(snapshot, &mut entry).is_ok();
        }
        let _ = CloseHandle(snapshot);
    }
    names
}

/// Монітор вікна: межі у фізичних пікселях і номер з 1 у порядку Windows.
fn monitor_of(hwnd: HWND) -> Option<(Rect, usize)> {
    // SAFETY: лише запит; вікно зникло — найближчий монітор.
    let monitor = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
    let rect = monitor_rect(monitor)?;
    let number = monitors().iter().position(|m| *m == monitor).map_or(1, |i| i + 1);
    Some((rect, number))
}

fn monitor_info(monitor: HMONITOR) -> Option<MONITORINFO> {
    let mut info = MONITORINFO {
        cbSize: size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    // SAFETY: структура наша, `cbSize` заповнено; дескриптор монітора — від Windows.
    unsafe { GetMonitorInfoW(monitor, &mut info) }.as_bool().then_some(info)
}

fn monitor_rect(monitor: HMONITOR) -> Option<Rect> {
    let r = monitor_info(monitor)?.rcMonitor;
    Some(Rect::new(r.left, r.top, r.right, r.bottom))
}

/// Масштаб Windows на моніторі вікна, %; не вдалося — 100.
fn scale_of(hwnd: HWND) -> u32 {
    let (mut x, mut y) = (0u32, 0u32);
    // SAFETY: лише запит; обидва вказівники — на наші змінні.
    let read = unsafe { GetDpiForMonitor(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), MDT_EFFECTIVE_DPI, &mut x, &mut y) };
    if read.is_ok() && x > 0 {
        x * 100 / 96
    } else {
        100
    }
}

/// Монітор вікна без панелі задач.
fn work_area(hwnd: HWND) -> Option<Rect> {
    // SAFETY: лише запит; вікно зникло — найближчий монітор.
    let r = monitor_info(unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) })?.rcWork;
    Some(Rect::new(r.left, r.top, r.right, r.bottom))
}

fn monitors() -> Vec<HMONITOR> {
    let mut all: Vec<HMONITOR> = Vec::new();
    // SAFETY: `lparam` — наш `Vec`, живий до кінця синхронного виклику.
    unsafe {
        let _ = EnumDisplayMonitors(None, None, Some(collect_monitor), LPARAM(&mut all as *mut Vec<HMONITOR> as isize));
    }
    all
}

unsafe extern "system" fn collect_monitor(monitor: HMONITOR, _: HDC, _: *mut RECT, lparam: LPARAM) -> BOOL {
    // SAFETY: `lparam` — наш `&mut Vec<HMONITOR>` з `monitors`.
    let list = unsafe { &mut *(lparam.0 as *mut Vec<HMONITOR>) };
    list.push(monitor);
    BOOL(1)
}
