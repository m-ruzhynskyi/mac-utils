//! Главный цикл: команды от MU Station, окна программы, кадры наружу.
use super::capture::{adapters, Canvas, Gpu, Layer, CLOSING};
use super::encoder::{Encoder, Job, Sink};
use super::sys::{self, code, now100, Hwnd, Process, Wake};
use crate::geo::{canvas_of, Area};
use crate::h264::Unit;
use crate::lock;
use crate::state::{Polish, Seen, Sizing, State, Watch};
use crate::wire::{self, Cmd, FrameInfo, Win, MAX_WINS};
use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::process::ExitCode;
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::sync::{mpsc, Arc, Mutex};

/// stdout: события и кадры пишут разные потоки, каждая запись — целиком.
struct Out {
    to: Mutex<std::io::Stdout>,
    broken: AtomicBool,
}
impl Out {
    fn send(&self, kind: u8, body: &[u8]) {
        let r = wire::record(kind, body);
        let mut o = lock(&self.to);
        if o.write_all(&r).and_then(|()| o.flush()).is_err() {
            self.broken.store(true, SeqCst);
        }
    }
    fn event(&self, json: &str) {
        self.send(wire::EVENT, json.as_bytes());
    }
}

#[derive(Default)]
struct Stats {
    frames: u32,
    fresh: u32,
    sum: i64,
    worst: i64,
}

/// Холст вместе с кодировщиком: меняются только вместе, и это новая эпоха.
struct Video {
    gpu: Gpu,
    canvas: Canvas,
    enc: Encoder,
    hardware: bool,
}
impl Video {
    fn new(at: Area, sink: &Sink, wake: &Arc<Wake>) -> Result<Self, String> {
        let mut last = String::from("нет видеокарты");
        for a in adapters() {
            let r = Gpu::new(Some(&a)).and_then(|gpu| {
                let canvas = Canvas::new(&gpu, at)?;
                let enc = Encoder::new(&gpu, &canvas, true, sink, wake)?;
                Ok(Self { gpu, canvas, enc, hardware: true })
            });
            match r {
                Ok(v) => return Ok(v),
                Err(e) => last = code(&e),
            }
        }
        eprintln!("кодировщика на видеокарте нет ({last}), сжимаю процессором");
        // Сначала видеокарта только для сборки картинки, потом совсем без неё.
        for a in adapters().iter().map(Some).chain([None]) {
            let r = Gpu::new(a).and_then(|gpu| {
                let canvas = Canvas::new(&gpu, at)?;
                let enc = Encoder::new(&gpu, &canvas, false, sink, wake)?;
                Ok(Self { gpu, canvas, enc, hardware: false })
            });
            match r {
                Ok(v) => return Ok(v),
                Err(e) => last = code(&e),
            }
        }
        Err(last)
    }
}

pub fn main() -> ExitCode {
    if let Err(e) = sys::prepare() {
        eprintln!("Media Foundation: {}", code(&e));
        return ExitCode::from(2);
    }
    let wake = match Wake::new() {
        Ok(w) => Arc::new(w),
        Err(e) => {
            eprintln!("событие: {}", code(&e));
            return ExitCode::from(2);
        }
    };
    let (tx, rx) = mpsc::channel();
    let bell = wake.clone();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines() {
            let Ok(line) = line else { break };
            if let Some(c) = wire::parse(&line) {
                if tx.send(c).is_err() {
                    return;
                }
                bell.set();
            }
        }
        // MU Station закрылась или упала: без неё помощник не нужен.
        let _ = tx.send(Cmd::Stop);
        bell.set();
    });
    let out = Arc::new(Out { to: Mutex::new(std::io::stdout()), broken: AtomicBool::new(false) });
    let pid = loop {
        match rx.recv() {
            Ok(Cmd::Attach(p)) => break p,
            Ok(Cmd::Stop) | Err(_) => return ExitCode::SUCCESS,
            Ok(_) => {}
        }
    };
    match Process::open(pid) {
        Ok(p) => match (App { out: out.clone(), wake, rx, process: p }).run() {
            Ok(()) => ExitCode::SUCCESS,
            Err(e) => {
                eprintln!("остановился: {e}");
                out.event(&format!(r#"{{"ev":"error","code":{}}}"#, wire::text(&e)));
                ExitCode::from(1)
            }
        },
        Err(e) => {
            out.event(&format!(r#"{{"ev":"error","code":"{}"}}"#, code(&e)));
            ExitCode::from(1)
        }
    }
}

struct App {
    out: Arc<Out>,
    wake: Arc<Wake>,
    rx: mpsc::Receiver<Cmd>,
    process: Process,
}
impl App {
    fn run(self) -> Result<(), String> {
        let stats = Arc::new(Mutex::new(Stats::default()));
        let sink: Sink = {
            let (out, stats) = (self.out.clone(), stats.clone());
            Arc::new(move |job: Job, unit: Unit| {
                out.send(wire::VIDEO, &wire::video(&job.info, unit.key, &unit.data));
                let mut s = lock(&stats);
                s.frames += 1;
                if let Some(t) = job.since {
                    let d = now100() - t;
                    s.fresh += 1;
                    s.sum += d;
                    s.worst = s.worst.max(d);
                }
            })
        };
        sys::watchdog();
        let (mut watch, mut sizing, mut polish) = (Watch::default(), Sizing::default(), Polish::default());
        let mut main: Hwnd = 0;
        let mut video: Option<Video> = None;
        let mut layers: Vec<Layer> = vec![];
        let mut ids: HashMap<Hwnd, u32> = HashMap::new();
        // Окна, которые Windows пока не даёт снимать: (сколько раз пробовали, когда пробовать снова).
        let mut later: HashMap<Hwnd, (u32, i64)> = HashMap::new();
        let (mut last_id, mut epoch, mut frame) = (0u32, 0u32, 0u32);
        let (mut credit, mut key, mut dirty) = (0u32, false, false);
        let mut since: Option<i64> = None;
        let mut geometry: Vec<(Hwnd, Area)> = vec![];
        let mut title = None;
        let mut told = now100();
        let (mut forced, mut resets) = (0u32, 0u32);
        loop {
            sys::step("ожидание");
            self.wake.wait(6);
            sys::step("команды");
            for c in self.rx.try_iter() {
                match c {
                    Cmd::Go(n) => credit = credit.saturating_add(n).min(600),
                    Cmd::Key => key = true,
                    Cmd::Restore if main != 0 => sys::restore(main),
                    Cmd::Size { n, w, h } if main != 0 => {
                        sys::resize(main, w, h);
                        sizing.asked(now100(), n);
                    }
                    Cmd::Stop => return Ok(()),
                    Cmd::Attach(_) | Cmd::Restore | Cmd::Size { .. } => {}
                }
            }
            if self.out.broken.load(SeqCst) {
                return Ok(());
            }

            // Программа и её главное окно.
            sys::step("главное окно");
            let process = self.process.alive();
            if process && !(main != 0 && sys::visible(main)) {
                main = sys::find_main(self.process.pid).unwrap_or(0);
                title = None;
            }
            let window = process && main != 0;
            let seen = Seen { process, window, minimized: window && sys::minimized(main), hung: window && sys::hung(main) };
            if let Some(s) = watch.see(now100(), seen) {
                self.out.event(&format!(r#"{{"ev":"state","state":"{}"}}"#, s.name()));
            }
            if watch.state() == State::Closed {
                return Ok(());
            }
            if !window || seen.minimized {
                // Последний кадр остаётся на Mac.
                layers.clear();
                geometry.clear();
                continue;
            }
            let t = sys::title(main);
            if title.as_ref() != Some(&t) {
                self.out.event(&format!(r#"{{"ev":"title","title":{}}}"#, wire::text(&t)));
                title = Some(t);
            }
            let r = sys::frame_rect(main);
            if let Some((n, w, h)) = sizing.see(now100(), (r.w(), r.h())) {
                self.out.event(&format!(r#"{{"ev":"size","n":{n},"w":{w},"h":{h}}}"#));
            }

            sys::step("холст");
            // Холст — экран, на котором программа. Сменился экран или умер кодировщик — всё заново.
            let at = canvas_of(sys::monitor(main).0);
            if at.w() < 16 || at.h() < 16 {
                continue;
            }
            if video.as_ref().is_none_or(|v| v.canvas.at != at || v.enc.dead()) {
                if video.as_ref().is_some_and(|v| v.canvas.at == at) {
                    resets += 1;
                    if resets > 5 {
                        return Err("кодировщик не работает".into());
                    }
                }
                layers.clear();
                geometry.clear();
                drop(video.take());
                let v = Video::new(at, &sink, &self.wake)?;
                (epoch, frame, key) = (epoch + 1, 0, true);
                self.out.event(&format!(r#"{{"ev":"video","epoch":{epoch},"w":{},"h":{},"hardware":{}}}"#, at.w(), at.h(), v.hardware));
                video = Some(v);
            }
            let Some(v) = &mut video else { continue };

            sys::step("список окон");
            // Окна: что закрылось, что открылось, что сдвинулось.
            let mut wins = sys::app_windows(self.process.pid, main);
            wins.retain(|(_, a)| !a.cut(&at).empty());
            sys::step("закрытие съёмки");
            layers.retain(|l| {
                let live = wins.iter().any(|w| w.0 == l.hwnd);
                if !live {
                    forced += l.gate.forced;
                }
                live
            });
            sys::step("открытие съёмки");
            ids.retain(|h, _| wins.iter().any(|w| w.0 == *h));
            later.retain(|h, _| wins.iter().any(|w| w.0 == *h));
            for (h, _) in &wins {
                let tries = later.get(h).copied().unwrap_or_default();
                if layers.iter().any(|l| l.hwnd == *h) || now100() < tries.1 {
                    continue;
                }
                let id = *ids.entry(*h).or_insert_with(|| {
                    last_id += 1;
                    last_id
                });
                let mut l = Layer::open(&v.gpu, *h, id, (*h == main).then_some(at), &self.wake);
                let Some(e) = l.error.take() else {
                    if later.remove(h).is_some() {
                        eprintln!("окно {id} снимается с попытки {}", tries.0 + 1);
                    }
                    layers.push(l);
                    continue;
                };
                // Только что открытое окно бывает ещё не готово: сначала пробуем часто, потом раз в секунду.
                let n = tries.0 + 1;
                later.insert(*h, (n, now100() + if n < 20 { 300_000 } else { 10_000_000 }));
                if n == 1 || n == 20 {
                    eprintln!("окно {id} не снимается, попытка {n}: {e}");
                }
                if n == 20 && *h == main {
                    self.out.event(&format!(r#"{{"ev":"error","code":"{e}"}}"#));
                }
            }
            sys::step("кадры окон");
            let mut changed = wins != geometry;
            for l in &mut layers {
                let Some((_, a)) = wins.iter().find(|w| w.0 == l.hwnd) else { continue };
                let news = l.pump(&v.gpu, *a);
                changed |= news.changed;
                since = match (since, news.since) {
                    (Some(x), Some(y)) => Some(x.min(y)),
                    (x, y) => x.or(y),
                };
                if let Some(e) = l.error.take() {
                    eprintln!("окно {} не снимается: {e}", l.id);
                    if l.hwnd == main {
                        self.out.event(&format!(r#"{{"ev":"error","code":"{e}"}}"#));
                    }
                }
            }
            geometry = wins;
            let now = now100();
            if changed {
                polish.changed(now);
            }
            dirty |= changed || polish.due(now);

            // Кадр уходит, только если его ждут, кодировщик свободен и главное окно уже нарисовано.
            let main_ready = layers.iter().any(|l| l.hwnd == main && l.ready());
            if (dirty || key) && credit > 0 && main_ready && v.enc.ready() {
                sys::step("сборка картинки");
                v.canvas.clear(&v.gpu);
                let mut shown = vec![];
                for (h, _) in geometry.iter().rev() {
                    let Some(l) = layers.iter().find(|l| l.hwnd == *h) else { continue };
                    if let Some(a) = l.draw(&v.gpu, &v.canvas) {
                        shown.push(Win { id: l.id, kind: sys::kind(*h, main), radius: l.radius.clamp(0, 255) as u8, at: a });
                    }
                }
                shown.reverse();
                // Окон слишком много — оставляем верхние, но главное всегда.
                if shown.len() > MAX_WINS {
                    let keep = shown.iter().find(|w| w.kind == wire::Kind::Main).copied();
                    shown.truncate(MAX_WINS - 1);
                    if !shown.iter().any(|w| w.kind == wire::Kind::Main) {
                        shown.extend(keep);
                    }
                }
                let info = FrameInfo { epoch, frame, canvas: (at.w() as u16, at.h() as u16), wins: shown };
                sys::step("сжатие");
                match v.enc.encode(&v.gpu, &v.canvas, Job { info, since: since.take() }, key) {
                    Ok(()) => {
                        frame = frame.wrapping_add(1);
                        credit -= 1;
                        (dirty, key) = (false, false);
                    }
                    Err(e) => {
                        eprintln!("кадр не сжался: {}", code(&e));
                        resets += 1;
                        if resets > 5 {
                            return Err(code(&e));
                        }
                        video = None;
                    }
                }
            }

            sys::step("отчёт");
            if now - told > 50_000_000 {
                told = now;
                let s = std::mem::take(&mut *lock(&stats));
                if s.frames > 0 {
                    let closing = CLOSING.load(SeqCst);
                    let ms = |v: i64| v as f64 / 10_000.0;
                    let avg = ms(s.sum) / f64::from(s.fresh.max(1));
                    let bad = forced + layers.iter().map(|l| l.gate.forced).sum::<u32>();
                    self.out.event(&format!(
                        r#"{{"ev":"stats","frames":{},"fresh":{},"ms":{avg:.1},"worst":{:.1},"forced":{bad},"closing":{closing}}}"#,
                        s.frames,
                        s.fresh,
                        ms(s.worst)
                    ));
                }
            }
        }
    }
}
