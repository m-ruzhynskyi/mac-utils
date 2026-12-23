//! H.264 через Media Foundation: видеокартой, а если её кодировщика нет — процессором.
use super::capture::{Canvas, Gpu};
use super::log::say;
use super::sys::{code, now100, Wake};
use super::Shared;
use crate::flow::Flow;
use crate::h264::{nals, Stream, Unit};
use crate::lock;
use crate::nv12;
use crate::wire::FrameInfo;
use std::mem::ManuallyDrop;
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering::SeqCst};
use std::sync::{Arc, Mutex};
use windows::core::{Interface, Result, GUID};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct3D11::*;
use windows::Win32::Graphics::Dxgi::Common::*;
use windows::Win32::Media::MediaFoundation::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::Variant::VARIANT;

/// Что уехало вместе с кадром.
pub struct Job {
    pub info: FrameInfo,
    /// Когда Windows отдала самый старый кадр этой картинки; None — повтор прежней.
    pub since: Option<i64>,
}
pub type Sink = Arc<dyn Fn(Job, Unit) + Send + Sync>;

const RING: usize = 6;
const BITRATE: u32 = 20_000_000;

/// Общее у обоих путей: очередь отданных кадров и сборка потока.
struct Tail {
    flow: Mutex<Flow<Job>>,
    stream: Mutex<Stream>,
    sink: Sink,
    /// Кодировщик списан. Держится на время отправки: после `close` не уйдёт ни одного его кадра.
    closed: Mutex<bool>,
}
impl Tail {
    fn done(&self, mft: &IMFTransform, id: u32, (data, time): &Packet) {
        let mut s = lock(&self.stream);
        let mut unit = s.unit(data);
        if unit.is_none() && !s.has_header() {
            if let Some(h) = header(mft, id) {
                s.set_hint(&h);
                unit = s.unit(data);
            }
        }
        drop(s);
        // Одно описание потока без картинки — не кадр.
        if unit.is_none() && !nals(data).iter().any(|n| matches!(n[0] & 31, 1..=5)) {
            return;
        }
        let closed = lock(&self.closed);
        if *closed {
            return;
        }
        let sent = lock(&self.flow).out(*time, unit.as_ref().map(|u| u.key));
        if let (Some((mut job, n)), Some(unit)) = (sent, unit) {
            job.info.frame = n;
            (self.sink)(job, unit);
        }
    }
    fn close(&self) {
        *lock(&self.closed) = true;
    }
    fn left(&self) -> u32 {
        let mut f = lock(&self.flow);
        f.settle().0 + f.len() as u32
    }
}
/// Сжатые данные и метка времени.
type Packet = (Vec<u8>, Option<i64>);

enum Path {
    /// Видеокарта: кадры отдаёт отдельный поток по событиям.
    Hard { convert: Convert, credits: Arc<AtomicI32>, dead: Arc<AtomicBool> },
    /// Процессор: всё здесь же.
    Soft { stage: ID3D11Texture2D, broken: bool },
}
pub struct Encoder {
    act: IMFActivate,
    mft: IMFTransform,
    api: Option<ICodecAPI>,
    ids: (u32, u32),
    tail: Arc<Tail>,
    path: Path,
    size: (i32, i32),
    last: i64,
    t0: i64,
}

fn pair(a: u32, b: u32) -> u64 {
    u64::from(a) << 32 | u64::from(b)
}
fn none() -> windows::core::Error {
    E_POINTER.into()
}

fn find(hardware: bool) -> Result<Vec<IMFActivate>> {
    let inp = MFT_REGISTER_TYPE_INFO { guidMajorType: MFMediaType_Video, guidSubtype: MFVideoFormat_NV12 };
    let out = MFT_REGISTER_TYPE_INFO { guidMajorType: MFMediaType_Video, guidSubtype: MFVideoFormat_H264 };
    let flags = if hardware { MFT_ENUM_FLAG_HARDWARE } else { MFT_ENUM_FLAG_SYNCMFT } | MFT_ENUM_FLAG_SORTANDFILTER;
    let mut list: *mut Option<IMFActivate> = std::ptr::null_mut();
    let mut n = 0;
    // SAFETY: Windows выделяет массив из `n` ссылок; каждую забираем один раз, массив освобождаем.
    unsafe {
        MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER, flags, Some(&inp), Some(&out), &mut list, &mut n)?;
        let v = (0..n as usize).filter_map(|i| std::ptr::read(list.add(i))).collect();
        CoTaskMemFree(Some(list as *const _));
        Ok(v)
    }
}

impl Encoder {
    pub fn new(g: &Gpu, c: &Canvas, hardware: bool, sink: &Sink, wake: &Arc<Wake>) -> Result<Self> {
        let mut last = windows::core::Error::from(MF_E_TOPO_CODEC_NOT_FOUND);
        for a in find(hardware)? {
            match Self::with(&a, g, c, hardware, sink, wake) {
                Ok(e) => return Ok(e),
                Err(e) => {
                    // SAFETY: объект этого кодировщика больше не используем.
                    let _ = unsafe { a.ShutdownObject() };
                    last = e;
                }
            }
        }
        Err(last)
    }

    fn with(act: &IMFActivate, g: &Gpu, c: &Canvas, hardware: bool, sink: &Sink, wake: &Arc<Wake>) -> Result<Self> {
        let (w, h) = (c.at.w() as u32, c.at.h() as u32);
        // SAFETY: обычная настройка кодировщика; все ссылки держит crate `windows`, строки и буферы не передаём.
        unsafe {
            let mft: IMFTransform = act.ActivateObject()?;
            let mut manager = None;
            if hardware {
                let attrs = mft.GetAttributes()?;
                attrs.SetUINT32(&MF_TRANSFORM_ASYNC_UNLOCK, 1)?;
                let _ = attrs.SetUINT32(&MF_LOW_LATENCY, 1);
                let (mut token, mut m) = (0, None);
                MFCreateDXGIDeviceManager(&mut token, &mut m)?;
                let m: IMFDXGIDeviceManager = m.ok_or_else(none)?;
                m.ResetDevice(&g.dev, token)?;
                mft.ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, m.as_raw() as usize)?;
                manager = Some(m);
            }
            let api = mft.cast::<ICodecAPI>().ok();
            if let Some(api) = &api {
                let set = |g: &GUID, v: VARIANT| {
                    let _ = api.SetValue(g, &v);
                };
                set(&CODECAPI_AVLowLatencyMode, VARIANT::from(true));
                set(&CODECAPI_AVEncCommonRateControlMode, VARIANT::from(eAVEncCommonRateControlMode_CBR.0 as u32));
                set(&CODECAPI_AVEncCommonMeanBitRate, VARIANT::from(BITRATE));
                set(&CODECAPI_AVEncMPVDefaultBPictureCount, VARIANT::from(0u32));
                set(&CODECAPI_AVEncMPVGOPSize, VARIANT::from(120u32));
            }
            let (mut ins, mut outs) = ([0u32; 1], [0u32; 1]);
            let ids = mft.GetStreamIDs(&mut ins, &mut outs).map_or((0, 0), |()| (ins[0], outs[0]));
            let common = |t: &IMFMediaType| -> Result<()> {
                t.SetUINT64(&MF_MT_FRAME_SIZE, pair(w, h))?;
                t.SetUINT64(&MF_MT_FRAME_RATE, pair(60, 1))?;
                t.SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, pair(1, 1))?;
                t.SetUINT32(&MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive.0 as u32)
            };
            let ot = MFCreateMediaType()?;
            ot.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
            ot.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_H264)?;
            ot.SetUINT32(&MF_MT_AVG_BITRATE, BITRATE)?;
            ot.SetUINT32(&MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Main.0 as u32)?;
            common(&ot)?;
            mft.SetOutputType(ids.1, &ot, 0)?;
            let it = (0..32).map_while(|i| mft.GetInputAvailableType(ids.0, i).ok()).find(|t| t.GetGUID(&MF_MT_SUBTYPE).ok() == Some(MFVideoFormat_NV12)).map_or_else(
                || {
                    let t = MFCreateMediaType()?;
                    t.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
                    t.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_NV12)?;
                    Ok(t)
                },
                Ok::<_, windows::core::Error>,
            )?;
            common(&it)?;
            mft.SetInputType(ids.0, &it, 0)?;

            let tail = Arc::new(Tail { flow: Mutex::default(), stream: Mutex::default(), sink: sink.clone(), closed: Mutex::default() });
            let path = if hardware {
                Path::Hard { convert: Convert::new(g, c)?, credits: Arc::default(), dead: Arc::default() }
            } else {
                Path::Soft { stage: g.texture(c.at.w(), c.at.h(), true)?, broken: false }
            };
            mft.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0)?;
            mft.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0)?;
            if let Path::Hard { credits, dead, .. } = &path {
                let shared = Shared((mft.cast::<IMFMediaEventGenerator>()?, mft.clone(), manager));
                let (credits, dead, tail, wake) = (credits.clone(), dead.clone(), tail.clone(), wake.clone());
                std::thread::spawn(move || {
                    let (events, mft, _manager) = shared.get();
                    let r = listen(events, mft, ids.1, &credits, &tail, &wake);
                    if let Err(e) = r {
                        say(format!("кодировщик остановился: {}", code(&e)));
                    }
                    dead.store(true, SeqCst);
                    wake.set();
                });
            }
            Ok(Self { act: act.clone(), mft, api, ids, tail, path, size: (c.at.w(), c.at.h()), last: -1, t0: now100() })
        }
    }

    /// Возьмёт ли кадр прямо сейчас.
    pub fn ready(&self) -> bool {
        match &self.path {
            Path::Hard { credits, .. } => !self.dead() && credits.load(SeqCst) > 0 && lock(&self.tail.flow).len() < RING - 2,
            Path::Soft { .. } => !self.dead(),
        }
    }
    /// (сколько разрешений на кадр вернуть, нужен ли полный кадр).
    pub fn settle(&self) -> (u32, bool) {
        lock(&self.tail.flow).settle()
    }
    /// Списать кодировщик: больше ни одного кадра. Ответ — сколько разрешений он не израсходовал.
    pub fn retire(&self) -> u32 {
        self.tail.close();
        self.tail.left()
    }
    pub fn dead(&self) -> bool {
        if lock(&self.tail.flow).hopeless() {
            return true;
        }
        match &self.path {
            Path::Hard { dead, .. } => dead.load(SeqCst),
            Path::Soft { broken, .. } => *broken,
        }
    }

    /// Сжимает холст. Звать, только если `ready()`.
    pub fn encode(&mut self, g: &Gpu, c: &Canvas, job: Job, key: bool) -> Result<()> {
        if let (Some(api), true) = (&self.api, key) {
            // SAFETY: значение живёт до конца вызова.
            let _ = unsafe { api.SetValue(&CODECAPI_AVEncVideoForceKeyFrame, &VARIANT::from(1u32)) };
        }
        let buf = match &mut self.path {
            Path::Hard { convert, .. } => convert.run()?,
            Path::Soft { stage, .. } => {
                let (w, h) = self.size;
                let v = g.read(stage, &c.tex, h, |b, pitch| nv12::convert(b, pitch, w as usize, h as usize))?.ok_or_else(none)?;
                memory(&v)?
            }
        };
        let time = (now100() - self.t0).max(self.last + 1000);
        self.last = time;
        // SAFETY: образец с одним буфером; кодировщик держит его сам, сколько нужно.
        let r = unsafe {
            let s = MFCreateSample()?;
            s.AddBuffer(&buf)?;
            s.SetSampleTime(time)?;
            s.SetSampleDuration(166_667)?;
            lock(&self.tail.flow).put(time, job);
            if let Path::Hard { credits, .. } = &self.path {
                credits.fetch_sub(1, SeqCst);
            }
            self.mft.ProcessInput(self.ids.0, &s, 0)
        };
        if let Err(e) = r {
            lock(&self.tail.flow).undo();
            return Err(e);
        }
        if let Path::Soft { broken, .. } = &mut self.path {
            loop {
                match output(&self.mft, self.ids.1) {
                    Ok(Some(d)) => self.tail.done(&self.mft, self.ids.1, &d),
                    Ok(None) => break,
                    Err(e) => {
                        *broken = true;
                        return Err(e);
                    }
                }
            }
        }
        Ok(())
    }
}
impl Drop for Encoder {
    fn drop(&mut self) {
        self.tail.close();
        let dead = match &self.path {
            Path::Hard { dead, .. } => Some(dead.clone()),
            Path::Soft { .. } => None,
        };
        let own = Shared((self.mft.clone(), self.act.clone()));
        // Кодировщик мог зависнуть, поэтому прощаемся с ним в отдельном потоке.
        std::thread::spawn(move || {
            let (mft, act) = own.get();
            // SAFETY: кадры этому кодировщику больше не идут; его поток событий дочитает остаток или получит ошибку.
            unsafe {
                let _ = mft.ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
                let _ = mft.ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0);
            }
            for _ in 0..100 {
                if dead.as_ref().is_none_or(|d| d.load(SeqCst)) {
                    break;
                }
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            // SAFETY: освобождает сеанс видеокарты; их мало, и сами они не возвращаются.
            let _ = unsafe { act.ShutdownObject() };
        });
    }
}

fn memory(v: &[u8]) -> Result<IMFMediaBuffer> {
    // SAFETY: буфер создан на `v.len()` байт, пишем столько же между Lock и Unlock.
    unsafe {
        let b = MFCreateMemoryBuffer(v.len() as u32)?;
        let mut p = std::ptr::null_mut();
        b.Lock(&mut p, None, None)?;
        std::ptr::copy_nonoverlapping(v.as_ptr(), p, v.len());
        b.Unlock()?;
        b.SetCurrentLength(v.len() as u32)?;
        Ok(b)
    }
}

fn header(mft: &IMFTransform, id: u32) -> Option<Vec<u8>> {
    // SAFETY: длину спрашиваем у самого типа и передаём буфер ровно такой длины.
    unsafe {
        let t = mft.GetOutputCurrentType(id).ok()?;
        let mut b = vec![0u8; t.GetBlobSize(&MF_MT_MPEG_SEQUENCE_HEADER).ok()? as usize];
        t.GetBlob(&MF_MT_MPEG_SEQUENCE_HEADER, &mut b, None).ok()?;
        Some(b)
    }
}

fn listen(events: &IMFMediaEventGenerator, mft: &IMFTransform, id: u32, credits: &AtomicI32, tail: &Tail, wake: &Wake) -> Result<()> {
    loop {
        // SAFETY: ждём события своего кодировщика; ссылки держит вызывающий поток.
        let kind = unsafe {
            let e = events.GetEvent(MEDIA_EVENT_GENERATOR_GET_EVENT_FLAGS(0))?;
            e.GetStatus()?.ok()?;
            e.GetType()? as i32
        };
        if kind == METransformNeedInput.0 {
            credits.fetch_add(1, SeqCst);
            wake.set();
        } else if kind == METransformHaveOutput.0 {
            if let Some(d) = output(mft, id)? {
                tail.done(mft, id, &d);
                wake.set();
            }
        } else if kind == METransformDrainComplete.0 {
            return Ok(());
        } else if kind == MEError.0 {
            return Err(E_FAIL.into());
        }
    }
}

/// Один сжатый кадр; None — пока нечего.
fn output(mft: &IMFTransform, id: u32) -> Result<Option<Packet>> {
    // SAFETY: образец и событие из ответа забираем ровно один раз; данные копируем до Unlock.
    unsafe {
        let info = mft.GetOutputStreamInfo(id)?;
        let theirs = (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES.0 | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES.0) as u32;
        let own = if info.dwFlags & theirs != 0 {
            None
        } else {
            let s = MFCreateSample()?;
            s.AddBuffer(&MFCreateMemoryBuffer(info.cbSize.max(4 << 20))?)?;
            Some(s)
        };
        let mut b = [MFT_OUTPUT_DATA_BUFFER { dwStreamID: id, pSample: ManuallyDrop::new(own), dwStatus: 0, pEvents: ManuallyDrop::new(None) }];
        let mut status = 0;
        let r = mft.ProcessOutput(0, &mut b, &mut status);
        let sample = ManuallyDrop::take(&mut b[0].pSample);
        ManuallyDrop::drop(&mut b[0].pEvents);
        match r {
            Err(e) if e.code() == MF_E_TRANSFORM_STREAM_CHANGE => {
                let t = mft.GetOutputAvailableType(id, 0)?;
                mft.SetOutputType(id, &t, 0)?;
                return Ok(None);
            }
            Err(e) if e.code() == MF_E_TRANSFORM_NEED_MORE_INPUT => return Ok(None),
            r => r?,
        }
        let Some(s) = sample else { return Ok(None) };
        let time = s.GetSampleTime().ok();
        let buf = s.ConvertToContiguousBuffer()?;
        let (mut p, mut n) = (std::ptr::null_mut(), 0);
        buf.Lock(&mut p, None, Some(&mut n))?;
        let data = std::slice::from_raw_parts(p, n as usize).to_vec();
        let _ = buf.Unlock();
        Ok(Some((data, time)))
    }
}

/// BGRA → NV12 видеоблоком, в кольцо текстур для кодировщика.
struct Convert {
    dev: ID3D11VideoDevice,
    ctx: ID3D11VideoContext,
    list: ID3D11VideoProcessorEnumerator,
    unit: ID3D11VideoProcessor,
    canvas: ID3D11Texture2D,
    ring: Vec<(ID3D11Texture2D, ID3D11VideoProcessorOutputView)>,
    next: usize,
}
impl Convert {
    fn new(g: &Gpu, c: &Canvas) -> Result<Self> {
        let (w, h) = (c.at.w() as u32, c.at.h() as u32);
        let rate = DXGI_RATIONAL { Numerator: 60, Denominator: 1 };
        let desc = D3D11_VIDEO_PROCESSOR_CONTENT_DESC {
            InputFrameFormat: D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
            InputFrameRate: rate,
            InputWidth: w,
            InputHeight: h,
            OutputFrameRate: rate,
            OutputWidth: w,
            OutputHeight: h,
            Usage: D3D11_VIDEO_USAGE_OPTIMAL_SPEED,
        };
        // SAFETY: все описания живут до конца вызовов, выходные переменные свои.
        unsafe {
            let dev: ID3D11VideoDevice = g.dev.cast()?;
            let ctx: ID3D11VideoContext = g.ctx.cast()?;
            let list = dev.CreateVideoProcessorEnumerator(&desc)?;
            let unit = dev.CreateVideoProcessor(&list, 0)?;
            // Вход: RGB 0–255. Выход: BT.709, 16–235.
            ctx.VideoProcessorSetStreamColorSpace(&unit, 0, &D3D11_VIDEO_PROCESSOR_COLOR_SPACE { _bitfield: 0 });
            ctx.VideoProcessorSetOutputColorSpace(&unit, &D3D11_VIDEO_PROCESSOR_COLOR_SPACE { _bitfield: 1 << 2 | 1 << 4 });
            ctx.VideoProcessorSetStreamAutoProcessingMode(&unit, 0, false);
            let mut ring = vec![];
            for _ in 0..RING {
                let mut td = D3D11_TEXTURE2D_DESC {
                    Width: w,
                    Height: h,
                    MipLevels: 1,
                    ArraySize: 1,
                    Format: DXGI_FORMAT_NV12,
                    SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 },
                    Usage: D3D11_USAGE_DEFAULT,
                    BindFlags: (D3D11_BIND_RENDER_TARGET.0 | D3D11_BIND_VIDEO_ENCODER.0) as u32,
                    ..Default::default()
                };
                let mut t = None;
                if g.dev.CreateTexture2D(&td, None, Some(&mut t)).is_err() {
                    td.BindFlags = D3D11_BIND_RENDER_TARGET.0 as u32;
                    g.dev.CreateTexture2D(&td, None, Some(&mut t))?;
                }
                let t: ID3D11Texture2D = t.ok_or_else(none)?;
                let vd = D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC { ViewDimension: D3D11_VPOV_DIMENSION_TEXTURE2D, ..Default::default() };
                let mut v = None;
                dev.CreateVideoProcessorOutputView(&t, &list, &vd, Some(&mut v))?;
                ring.push((t, v.ok_or_else(none)?));
            }
            Ok(Self { dev, ctx, list, unit, canvas: c.tex.clone(), ring, next: 0 })
        }
    }

    fn run(&mut self) -> Result<IMFMediaBuffer> {
        let (tex, view) = &self.ring[self.next % RING];
        self.next += 1;
        let d = D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC { FourCC: 0, ViewDimension: D3D11_VPIV_DIMENSION_TEXTURE2D, ..Default::default() };
        // SAFETY: вид входа освобождаем сразу после Blt; текстура кольца не переписывается, пока кодировщик её читает
        // (в работе не больше RING - 2 кадров, см. `ready`).
        unsafe {
            let mut iv = None;
            self.dev.CreateVideoProcessorInputView(&self.canvas, &self.list, &d, Some(&mut iv))?;
            let mut st = [D3D11_VIDEO_PROCESSOR_STREAM { Enable: true.into(), pInputSurface: ManuallyDrop::new(iv), ..Default::default() }];
            let r = self.ctx.VideoProcessorBlt(&self.unit, view, 0, &st);
            ManuallyDrop::drop(&mut st[0].pInputSurface);
            r?;
            let buf = MFCreateDXGISurfaceBuffer(&ID3D11Texture2D::IID, tex, 0, false)?;
            if let Ok(n) = buf.cast::<IMF2DBuffer>().and_then(|b| b.GetContiguousLength()) {
                let _ = buf.SetCurrentLength(n);
            }
            Ok(buf)
        }
    }
}
