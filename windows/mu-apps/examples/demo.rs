//! Тестовая программа для `mu-apps`: ведёт себя как неудобная рабочая программа.
//! Медленно и по кускам рисует новый размер, меню сначала чёрное и вылезает за край, вопрос запрещает главное окно.
//! `demo stranger <окно>` — чужой процесс, который кладёт своё окно поверх и назначает владельцем окно программы.
//! `demo owned` — у главного окна есть спрятанный владелец, так бывает у старых программ.
//! Команды — сообщения `WM_APP + n` её главному окну. В установщик не входит.
#![allow(unsafe_op_in_unsafe_fn, clippy::undocumented_unsafe_blocks, clippy::unwrap_used)]

#[cfg(not(windows))]
fn main() {}

#[cfg(windows)]
fn main() {
    let a: Vec<String> = std::env::args().collect();
    match a.get(1).map(String::as_str) {
        Some("stranger") => app::stranger(a[2].parse().unwrap()).unwrap(),
        mode => app::run(mode == Some("owned")).unwrap(),
    }
}

#[cfg(windows)]
mod app {
    use std::sync::atomic::{AtomicI32, AtomicIsize, Ordering::SeqCst};
    use windows::core::{w, Result, PCWSTR};
    use windows::Win32::Foundation::*;
    use windows::Win32::Graphics::Gdi::*;
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::UI::HiDpi::*;
    use windows::Win32::UI::Input::KeyboardAndMouse::EnableWindow;
    use windows::Win32::UI::WindowsAndMessaging::*;

    /// Сколько четвертей окна уже нарисовано.
    static MAIN: AtomicI32 = AtomicI32::new(0);
    static POPUP: AtomicI32 = AtomicI32::new(0);
    static CHILD: AtomicIsize = AtomicIsize::new(0);

    fn rgb(r: u32, g: u32, b: u32) -> COLORREF {
        COLORREF(r | g << 8 | b << 16)
    }
    unsafe fn fill(dc: HDC, r: RECT, c: COLORREF) {
        let b = CreateSolidBrush(c);
        FillRect(dc, &r, b);
        let _ = DeleteObject(b.into());
    }
    /// Закрашивает `part` четвертей сверху, остальное — чёрное, как у программы, которая не успела.
    unsafe fn paint(h: HWND, part: i32, body: COLORREF) {
        let mut ps = PAINTSTRUCT::default();
        let dc = BeginPaint(h, &mut ps);
        let mut r = RECT::default();
        let _ = GetClientRect(h, &mut r);
        let y = r.bottom * part / 4;
        fill(dc, RECT { bottom: y, ..r }, body);
        // Белая полоса у правого края: по ней видно, что картинка нового размера, а не старая.
        fill(dc, RECT { left: r.right - 20, bottom: y, ..r }, rgb(255, 255, 255));
        fill(dc, RECT { top: y, ..r }, rgb(0, 0, 0));
        let _ = EndPaint(h, &ps);
    }

    unsafe extern "system" fn main_proc(h: HWND, m: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
        match m {
            WM_ERASEBKGND => return LRESULT(1),
            WM_SIZE => {
                MAIN.store(0, SeqCst);
                SetTimer(Some(h), 1, 30, None);
                let _ = InvalidateRect(Some(h), None, false);
            }
            WM_TIMER => {
                if MAIN.fetch_add(1, SeqCst) >= 3 {
                    let _ = KillTimer(Some(h), 1);
                }
                let _ = InvalidateRect(Some(h), None, false);
            }
            WM_PAINT => paint(h, MAIN.load(SeqCst).min(4), rgb(40, 180, 60)),
            // Список: выходит за правый и нижний край главного окна.
            x if x == WM_APP + 1 => {
                let mut r = RECT::default();
                let _ = GetWindowRect(h, &mut r);
                POPUP.store(0, SeqCst);
                child(h, w!("MuDemoPopup"), WS_POPUP | WS_VISIBLE, r.right - 80, r.bottom - 60, 200, 160);
            }
            x if x == WM_APP + 2 || x == WM_APP + 4 => {
                let _ = EnableWindow(h, true);
                let _ = DestroyWindow(HWND(CHILD.swap(0, SeqCst) as *mut _));
            }
            // Вопрос: главное окно на это время запрещено.
            x if x == WM_APP + 3 => {
                let mut r = RECT::default();
                let _ = GetWindowRect(h, &mut r);
                POPUP.store(0, SeqCst);
                child(h, w!("MuDemoPopup"), WS_POPUP | WS_CAPTION | WS_VISIBLE, r.left + 60, r.top + 80, 260, 140);
                let _ = EnableWindow(h, false);
            }
            // Зависла: Windows признаёт это через пять секунд.
            x if x == WM_APP + 5 => std::thread::sleep(std::time::Duration::from_secs(8)),
            WM_DESTROY => PostQuitMessage(0),
            _ => return DefWindowProcW(h, m, wp, lp),
        }
        LRESULT(0)
    }
    unsafe extern "system" fn popup_proc(h: HWND, m: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
        match m {
            WM_ERASEBKGND => return LRESULT(1),
            WM_CREATE => {
                SetTimer(Some(h), 1, 120, None);
            }
            WM_TIMER => {
                let _ = KillTimer(Some(h), 1);
                POPUP.store(4, SeqCst);
                let _ = InvalidateRect(Some(h), None, false);
            }
            WM_PAINT => paint(h, POPUP.load(SeqCst), rgb(40, 80, 220)),
            _ => return DefWindowProcW(h, m, wp, lp),
        }
        LRESULT(0)
    }
    unsafe fn child(owner: HWND, class: PCWSTR, style: WINDOW_STYLE, x: i32, y: i32, w: i32, h: i32) {
        if let Ok(c) = CreateWindowExW(WINDOW_EX_STYLE(0), class, w!("Вопрос"), style, x, y, w, h, Some(owner), None, None, None) {
            CHILD.store(c.0 as isize, SeqCst);
        }
    }

    pub fn stranger(owner: isize) -> Result<()> {
        unsafe {
            let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
            let owner = HWND(owner as *mut _);
            let mut r = RECT::default();
            GetWindowRect(owner, &mut r)?;
            let wc = WNDCLASSW { lpfnWndProc: Some(plain), lpszClassName: w!("MuDemoStranger"), hbrBackground: CreateSolidBrush(rgb(220, 0, 220)), ..Default::default() };
            RegisterClassW(&wc);
            CreateWindowExW(WS_EX_NOACTIVATE, w!("MuDemoStranger"), w!("чужое"), WS_POPUP | WS_VISIBLE, r.left + 100, r.top + 100, 160, 120, Some(owner), None, None, None)?;
            pump();
        }
        Ok(())
    }
    unsafe extern "system" fn plain(h: HWND, m: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
        DefWindowProcW(h, m, wp, lp)
    }
    unsafe fn pump() {
        let mut m = MSG::default();
        while GetMessageW(&mut m, None, 0, 0).0 > 0 {
            DispatchMessageW(&m);
        }
    }

    pub fn run(owned: bool) -> Result<()> {
        unsafe {
            let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
            let inst: HINSTANCE = GetModuleHandleW(None)?.into();
            for (name, f) in [(w!("MuDemoMain"), main_proc as unsafe extern "system" fn(HWND, u32, WPARAM, LPARAM) -> LRESULT), (w!("MuDemoPopup"), popup_proc)] {
                let wc = WNDCLASSW { lpfnWndProc: Some(f), hInstance: inst, lpszClassName: name, ..Default::default() };
                if RegisterClassW(&wc) == 0 {
                    return Err(windows::core::Error::from_win32());
                }
            }
            let owner = if owned { Some(CreateWindowExW(WINDOW_EX_STYLE(0), w!("MuDemoPopup"), w!(""), WS_POPUP, 0, 0, 0, 0, None, None, Some(inst), None)?) } else { None };
            CreateWindowExW(WINDOW_EX_STYLE(0), w!("MuDemoMain"), w!("Проба \"окно\""), WS_OVERLAPPEDWINDOW | WS_VISIBLE, 60, 50, 420, 300, owner, None, Some(inst), None)?;
            pump();
        }
        Ok(())
    }
}
