//! Съёмка окон (Windows Graphics Capture) и сборка их на холст.
//!
//! WGC снимает ровно одно окно, а меню, списки и диалоги — отдельные окна. Каждое снимается своим
//! сеансом и кладётся на своё место. Окон других процессов на холсте нет (см. `sys::app_windows`).
use super::log::say;
use super::sys::*;
use super::Shared;
use crate::gate::{black_area, grid, Gate, Tick};
use crate::geo::{corner_radius, rounded_parts, Area};
use crate::lock;
use std::sync::{Arc, Mutex};
use windows::core::{Interface, Result};
use windows::Foundation::TypedEventHandler;
use windows::Graphics::Capture::*;
use windows::Graphics::DirectX::Direct3D11::IDirect3DDevice;
use windows::Graphics::DirectX::DirectXPixelFormat;
use windows::Graphics::SizeInt32;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct3D::*;
use windows::Win32::Graphics::Direct3D11::*;
use windows::Win32::Graphics::Dxgi::Common::*;
use windows::Win32::Graphics::Dxgi::*;
use windows::Win32::System::WinRT::Direct3D11::*;
use windows::Win32::System::WinRT::Graphics::Capture::IGraphicsCaptureItemInterop;

/// Цвет холста вокруг окон.
const BACK: [f32; 4] = [0.16, 0.28, 0.38, 1.0];
const FMT: DirectXPixelFormat = DirectXPixelFormat::B8G8R8A8UIntNormalized;

/// Устройство и всё, что от него создаётся.
pub struct Gpu {
    pub dev: ID3D11Device,
    pub ctx: ID3D11DeviceContext,
    winrt: Shared<IDirect3DDevice>,
}
fn null() -> windows::core::Error {
    E_POINTER.into()
}

/// Видеокарты без программной.
pub fn adapters() -> Vec<IDXGIAdapter1> {
    let mut v = vec![];
    // SAFETY: обычный перебор DXGI, указатели держит crate `windows`.
    unsafe {
        let Ok(f) = CreateDXGIFactory1::<IDXGIFactory1>() else { return v };
        let mut i = 0;
        while let Ok(a) = f.EnumAdapters1(i) {
            i += 1;
            if a.GetDesc1().is_ok_and(|d| d.Flags & DXGI_ADAPTER_FLAG_SOFTWARE.0 as u32 == 0) {
                v.push(a);
            }
        }
    }
    v
}

impl Gpu {
    /// None — без видеокарты, силами процессора.
    pub fn new(a: Option<&IDXGIAdapter1>) -> Result<Self> {
        let (mut d, mut c) = (None, None);
        // SAFETY: выходные переменные свои, COM считает ссылки сам.
        unsafe {
            match a {
                Some(a) => {
                    let a: IDXGIAdapter = a.cast()?;
                    let flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
                    D3D11CreateDevice(&a, D3D_DRIVER_TYPE_UNKNOWN, HMODULE::default(), flags, None, D3D11_SDK_VERSION, Some(&mut d), None, Some(&mut c))?;
                }
                None => {
                    D3D11CreateDevice(None, D3D_DRIVER_TYPE_WARP, HMODULE::default(), D3D11_CREATE_DEVICE_BGRA_SUPPORT, None, D3D11_SDK_VERSION, Some(&mut d), None, Some(&mut c))?;
                }
            }
            let (dev, ctx): (ID3D11Device, ID3D11DeviceContext) = (d.ok_or_else(null)?, c.ok_or_else(null)?);
            // Кодировщик и захват ходят к устройству из своих потоков.
            let _ = ctx.cast::<ID3D11Multithread>()?.SetMultithreadProtected(true);
            let winrt = CreateDirect3D11DeviceFromDXGIDevice(&dev.cast::<IDXGIDevice>()?)?.cast()?;
            Ok(Self { dev, ctx, winrt: Shared(winrt) })
        }
    }

    /// Видеокарта отвалилась: сброс или обновление драйвера. Всё, что от неё создано, больше не работает.
    pub fn lost(&self) -> bool {
        // SAFETY: только чтение состояния.
        unsafe { self.dev.GetDeviceRemovedReason() }.is_err()
    }

    pub fn texture(&self, w: i32, h: i32, staging: bool) -> Result<ID3D11Texture2D> {
        let d = D3D11_TEXTURE2D_DESC {
            Width: w.max(1) as u32,
            Height: h.max(1) as u32,
            MipLevels: 1,
            ArraySize: 1,
            Format: DXGI_FORMAT_B8G8R8A8_UNORM,
            SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
            Usage: if staging { D3D11_USAGE_STAGING } else { D3D11_USAGE_DEFAULT },
            BindFlags: if staging { 0 } else { (D3D11_BIND_RENDER_TARGET.0 | D3D11_BIND_SHADER_RESOURCE.0) as u32 },
            CPUAccessFlags: if staging { D3D11_CPU_ACCESS_READ.0 as u32 } else { 0 },
            MiscFlags: 0,
        };
        let mut t = None;
        // SAFETY: описание и выходная переменная живут до конца вызова.
        unsafe { self.dev.CreateTexture2D(&d, None, Some(&mut t))? };
        t.ok_or_else(null)
    }

    /// Копирует текстуру в `st` и даёт прочитать её строки: `f(байты, шаг строки)`.
    pub fn read<T>(&self, st: &ID3D11Texture2D, src: &ID3D11Texture2D, h: i32, f: impl FnOnce(&[u8], usize) -> T) -> Result<T> {
        // SAFETY: после Map память на `RowPitch * h` байт доступна до Unmap; срез дальше `f` не уходит.
        unsafe {
            self.ctx.CopyResource(st, src);
            let mut m = D3D11_MAPPED_SUBRESOURCE::default();
            self.ctx.Map(st, 0, D3D11_MAP_READ, 0, Some(&mut m))?;
            let r = f(std::slice::from_raw_parts(m.pData as *const u8, m.RowPitch as usize * h.max(0) as usize), m.RowPitch as usize);
            self.ctx.Unmap(st, 0);
            Ok(r)
        }
    }
}

/// Холст: на нём собираются окна, его и сжимаем.
pub struct Canvas {
    pub at: Area,
    pub tex: ID3D11Texture2D,
    view: ID3D11RenderTargetView,
}
impl Canvas {
    pub fn new(g: &Gpu, at: Area) -> Result<Self> {
        let tex = g.texture(at.w(), at.h(), false)?;
        let mut view = None;
        // SAFETY: выходная переменная своя.
        unsafe { g.dev.CreateRenderTargetView(&tex, None, Some(&mut view))? };
        Ok(Self { at, tex, view: view.ok_or_else(null)? })
    }
    pub fn clear(&self, g: &Gpu) {
        // SAFETY: цвет — массив из четырёх чисел, как и требуется.
        unsafe { g.ctx.ClearRenderTargetView(&self.view, &BACK) };
    }
}

type Tex = (ID3D11Texture2D, i32, i32);
/// Когда пришёл самый старый из ещё не забранных кадров.
type Arrived = Arc<Mutex<Option<i64>>>;
/// Съёмки, которые сейчас закрываются: номер окна, начало, шаг.
static CLOSING: Mutex<Vec<(u32, i64, &str)>> = Mutex::new(vec![]);
/// Сколько съёмок закрывается дольше пяти секунд. Новые называет в журнале.
pub fn stuck(told: &mut usize) -> usize {
    let now = now100();
    let old: Vec<_> = lock(&CLOSING).iter().filter(|c| now - c.1 > 50_000_000).copied().collect();
    for (id, _, at) in old.iter().skip(*told) {
        say(format!("съёмка окна {id} не закрывается: {at}"));
    }
    *told = old.len();
    old.len()
}
fn closing(begin: i64, at: &'static str) {
    if let Some(c) = lock(&CLOSING).iter_mut().find(|c| c.1 == begin) {
        c.2 = at;
    }
}

/// Одно снимаемое окно.
pub struct Layer {
    pub hwnd: Hwnd,
    pub id: u32,
    pub radius: i32,
    pub gate: Gate,
    pub error: Option<String>,
    /// Сколько кадров подряд не удалось забрать.
    pub fails: u32,
    pool: Option<Direct3D11CaptureFramePool>,
    session: Option<GraphicsCaptureSession>,
    pool_size: SizeInt32,
    /// Что показываем.
    tex: Option<Tex>,
    /// Последний кадр, который ещё не показан, или место под следующий.
    next: Option<Tex>,
    next_radius: i32,
    stage: Option<Tex>,
    arrived: Arrived,
    token: i64,
}
impl Drop for Layer {
    fn drop(&mut self) {
        let (Some(pool), Some(session)) = (self.pool.take(), self.session.take()) else { return };
        let (own, token, id) = (Shared((pool, session)), self.token, self.id);
        let begin = now100();
        lock(&CLOSING).push((id, begin, "ожидание"));
        // Окно обычно закрылось только что, и Windows сама ещё убирает его съёмку. Закрывать её в этот же миг
        // опасно: вызов может застрять внутри Windows навсегда. Поэтому отдельный поток и пауза.
        std::thread::spawn(move || {
            let (pool, session) = own.get();
            let _ = pool.RemoveFrameArrived(token);
            std::thread::sleep(std::time::Duration::from_millis(500));
            closing(begin, "сеанс");
            let _ = session.Close();
            closing(begin, "кадры");
            while let Ok(f) = pool.TryGetNextFrame() {
                let _ = f.Close();
            }
            closing(begin, "пул");
            let _ = pool.Close();
            closing(begin, "объекты");
            drop(own);
            lock(&CLOSING).retain(|c| c.1 != begin);
        });
    }
}

/// Что принёс один обход окна.
#[derive(Default)]
pub struct News {
    pub changed: bool,
    /// Время самого старого кадра, который попал в показанную картинку.
    pub since: Option<i64>,
}

impl Layer {
    /// `room` — запас под рост окна: тогда при увеличении пул не пересоздаётся.
    pub fn open(g: &Gpu, hwnd: Hwnd, id: u32, room: Option<Area>, wake: &Arc<Wake>) -> Self {
        let arrived = Arrived::default();
        let mut l = Layer {
            hwnd,
            id,
            radius: 0,
            gate: Gate::default(),
            error: None,
            fails: 0,
            pool: None,
            session: None,
            pool_size: SizeInt32::default(),
            tex: None,
            next: None,
            next_radius: 0,
            stage: None,
            arrived: arrived.clone(),
            token: 0,
        };
        if let Err(e) = l.start(g, room, arrived, wake.clone()) {
            l.error = Some(code(&e));
        }
        l
    }
    fn start(&mut self, g: &Gpu, room: Option<Area>, arrived: Arrived, wake: Arc<Wake>) -> Result<()> {
        let f = windows::core::factory::<GraphicsCaptureItem, IGraphicsCaptureItemInterop>()?;
        // SAFETY: окно могло исчезнуть, тогда вернётся ошибка.
        let item: GraphicsCaptureItem = unsafe { f.CreateForWindow(hw(self.hwnd)) }?;
        let s = item.Size()?;
        let size = SizeInt32 { Width: s.Width.max(room.map_or(1, |r| r.w())), Height: s.Height.max(room.map_or(1, |r| r.h())) };
        let pool = Direct3D11CaptureFramePool::CreateFreeThreaded(g.winrt.get(), FMT, 2, size)?;
        // Обработчик только будит главный цикл. Забирать кадр здесь нельзя: это другой поток, и закрытие сеанса
        // в главном цикле ждало бы его внутри Windows вечно.
        self.token = pool.FrameArrived(&TypedEventHandler::new(move |_: windows::core::Ref<Direct3D11CaptureFramePool>, _| {
            lock(&arrived).get_or_insert_with(now100);
            wake.set();
            Ok(())
        }))?;
        let session = pool.CreateCaptureSession(&item)?;
        let _ = session.SetIsCursorCaptureEnabled(false);
        let _ = session.SetIsBorderRequired(false);
        (self.pool, self.session, self.pool_size) = (Some(pool), Some(session.clone()), size);
        session.StartCapture()
    }

    pub fn ready(&self) -> bool {
        self.tex.is_some()
    }

    fn swap(&mut self) {
        std::mem::swap(&mut self.tex, &mut self.next);
        self.radius = self.next_radius;
    }

    /// Забирает новые кадры и решает, пора ли сменить картинку.
    pub fn pump(&mut self, g: &Gpu, at: Area) -> News {
        let mut news = News::default();
        let now = now100();
        self.gate.at(now, at);
        match self.gate.tick(now) {
            Tick::Nothing => {}
            Tick::Show => {
                self.swap();
                news.changed = true;
            }
            Tick::Move => news.changed = true,
        }
        let mut newest: Option<Direct3D11CaptureFrame> = None;
        let mut oldest = i64::MAX;
        let arrived = lock(&self.arrived).take().unwrap_or(now);
        // В пуле два кадра; пока забираем, может прийти ещё один.
        for f in std::iter::from_fn(|| self.pool.as_ref()?.TryGetNextFrame().ok()).take(4) {
            // Метка Windows — момент показа и бывает в будущем.
            oldest = oldest.min(f.SystemRelativeTime().map_or(arrived, |t| t.Duration.min(arrived)));
            if let Some(old) = newest.replace(f) {
                let _ = old.Close();
            }
        }
        if let Some(f) = newest {
            match self.take(g, &f) {
                Ok(show) => {
                    self.fails = 0;
                    if show {
                        (news.changed, news.since) = (true, Some(oldest));
                    }
                }
                Err(e) => {
                    self.fails += 1;
                    // В журнал — только первая ошибка подряд.
                    if self.fails == 1 {
                        self.error = Some(code(&e));
                    }
                }
            }
            let _ = f.Close();
        }
        news
    }

    fn take(&mut self, g: &Gpu, f: &Direct3D11CaptureFrame) -> Result<bool> {
        let cs = f.ContentSize()?;
        let mut td = D3D11_TEXTURE2D_DESC::default();
        // SAFETY: текстура кадра жива, пока жив сам кадр.
        let src: ID3D11Texture2D = unsafe { f.Surface()?.cast::<IDirect3DDxgiInterfaceAccess>()?.GetInterface()? };
        // SAFETY: пишет в свою переменную.
        unsafe { src.GetDesc(&mut td) };
        let (w, h) = (cs.Width.min(td.Width as i32).max(1), cs.Height.min(td.Height as i32).max(1));
        let next = match self.next.take() {
            Some(t) if (t.1, t.2) == (w, h) => t,
            _ => (g.texture(w, h, false)?, w, h),
        };
        copy(g, &next.0, (0, 0), &src, Area::new(0, 0, w, h));
        if let (Some(pool), true) = (&self.pool, cs.Width > self.pool_size.Width || cs.Height > self.pool_size.Height) {
            self.pool_size = SizeInt32 { Width: cs.Width.max(self.pool_size.Width), Height: cs.Height.max(self.pool_size.Height) };
            pool.Recreate(g.winrt.get(), FMT, 2, self.pool_size)?;
        }
        let mut black = 0;
        self.next_radius = self.radius;
        if self.gate.check(now100(), (w, h)) {
            let stage = match self.stage.take() {
                Some(t) if (t.1, t.2) == (w, h) => t,
                _ => (g.texture(w, h, true)?, w, h),
            };
            let (pts, radius) = g.read(&stage.0, &next.0, h, |b, pitch| {
                let at = |x: i32, y: i32| b.get(y as usize * pitch + x as usize * 4..).and_then(|p| p.first_chunk::<4>()).copied().unwrap_or_default();
                let pts: Vec<[u8; 3]> = grid(w, h).map(|(x, y)| at(x, y)).map(|p| [p[0], p[1], p[2]]).collect();
                let row: Vec<u8> = (0..w.min(24)).map(|x| at(x, 0)[3]).collect();
                (pts, corner_radius(&row, at(w / 2, 0)[3]))
            })?;
            self.stage = Some(stage);
            self.next_radius = radius;
            black = black_area(&pts, w, h);
        }
        self.next = Some(next);
        let show = self.gate.frame(now100(), (w, h), black);
        if show {
            self.swap();
        }
        Ok(show)
    }

    /// Рисует окно на холст. Ответ — видимая часть в координатах холста; None — рисовать нечего.
    pub fn draw(&self, g: &Gpu, c: &Canvas) -> Option<Area> {
        let (tex, w, h) = self.tex.as_ref()?;
        let p = self.gate.place();
        let full = Area::new(p.l, p.t, p.l + w, p.t + h);
        if full.cut(&c.at).empty() {
            return None;
        }
        for part in rounded_parts(*w, *h, self.radius) {
            let v = part.moved(full.l, full.t).cut(&c.at);
            if !v.empty() {
                copy(g, &c.tex, (v.l - c.at.l, v.t - c.at.t), tex, v.moved(-full.l, -full.t));
            }
        }
        Some(full.cut(&c.at).moved(-c.at.l, -c.at.t))
    }
}

fn copy(g: &Gpu, to: &ID3D11Texture2D, at: (i32, i32), from: &ID3D11Texture2D, a: Area) {
    let b = D3D11_BOX { left: a.l as u32, top: a.t as u32, front: 0, right: a.r as u32, bottom: a.b as u32, back: 1 };
    // SAFETY: куски заранее обрезаны по обеим текстурам, числа не отрицательные.
    unsafe { g.ctx.CopySubresourceRegion(to, 0, at.0 as u32, at.1 as u32, 0, from, 0, Some(&b)) };
}
