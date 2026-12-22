//! Временная проверка: какие окна Windows разрешает снимать.
#![allow(unsafe_op_in_unsafe_fn, clippy::undocumented_unsafe_blocks, clippy::unwrap_used)]
#[cfg(not(windows))]
fn main() {}

#[cfg(windows)]
fn main() {
    use windows::core::w;
    use windows::Graphics::Capture::GraphicsCaptureItem;
    use windows::Win32::Foundation::*;
    use windows::Win32::Graphics::Gdi::*;
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::System::WinRT::Graphics::Capture::IGraphicsCaptureItemInterop;
    use windows::Win32::System::WinRT::{RoInitialize, RO_INIT_MULTITHREADED};
    use windows::Win32::UI::WindowsAndMessaging::*;
    unsafe extern "system" fn wp(h: HWND, m: u32, a: WPARAM, b: LPARAM) -> LRESULT {
        DefWindowProcW(h, m, a, b)
    }
    unsafe {
        let _ = RoInitialize(RO_INIT_MULTITHREADED);
        let inst: HINSTANCE = GetModuleHandleW(None).unwrap().into();
        let wc = WNDCLASSW { lpfnWndProc: Some(wp), hInstance: inst, lpszClassName: w!("K"), hbrBackground: HBRUSH(6 as *mut _), ..Default::default() };
        RegisterClassW(&wc);
        let f = windows::core::factory::<GraphicsCaptureItem, IGraphicsCaptureItemInterop>().unwrap();
        let main = CreateWindowExW(WINDOW_EX_STYLE(0), w!("K"), w!("m"), WS_OVERLAPPEDWINDOW | WS_VISIBLE, 50, 50, 400, 300, None, None, Some(inst), None).unwrap();
        let none = WINDOW_EX_STYLE(0);
        let cases = [
            ("popup, владелец", none, WS_POPUP, true),
            ("popup, без владельца", none, WS_POPUP, false),
            ("popup+caption, владелец", none, WS_POPUP | WS_CAPTION, true),
            ("popup+caption+sysmenu, владелец", none, WS_POPUP | WS_CAPTION | WS_SYSMENU, true),
            ("popup, без владельца, toolwindow", WS_EX_TOOLWINDOW, WS_POPUP, false),
            ("popup, без владельца, topmost+toolwindow", WS_EX_TOOLWINDOW | WS_EX_TOPMOST, WS_POPUP, false),
            ("popup, владелец, toolwindow", WS_EX_TOOLWINDOW, WS_POPUP, true),
            ("popup, владелец, appwindow", WS_EX_APPWINDOW, WS_POPUP, true),
            ("overlapped, владелец", none, WS_OVERLAPPEDWINDOW, true),
        ];
        let pump = || {
            let mut m = MSG::default();
            for _ in 0..20 {
                while PeekMessageW(&mut m, None, 0, 0, PM_REMOVE).as_bool() {
                    DispatchMessageW(&m);
                }
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
        };
        pump();
        let tell = |name: &str, h: HWND| {
            let r: windows::core::Result<GraphicsCaptureItem> = f.CreateForWindow(h);
            let id = windows::UI::WindowId { Value: h.0 as u64 };
            let t = GraphicsCaptureItem::TryCreateFromWindowId(id);
            println!("{name}: ForWindow {:?}; FromWindowId {:?}", r.map(|i| i.Size()).map_err(|e| e.code()), t.map(|i| i.Size()).map_err(|e| e.code()));
        };
        tell("главное", main);
        for (name, ex, st, owned) in cases {
            let h = CreateWindowExW(ex, w!("K"), w!("x"), st | WS_VISIBLE, 200, 200, 200, 160, owned.then_some(main), None, Some(inst), None).unwrap();
            pump();
            tell(name, h);
            let _ = DestroyWindow(h);
        }
    }
}
