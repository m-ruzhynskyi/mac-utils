//! Главный цикл: команды от MU Station, окна программы, кадры наружу.
use super::capture::{adapters, stuck, Canvas, Gpu, Layer};
use super::encoder::{Encoder, Job, Sink};
use super::log::{no_dumps, quit, say};
use super::sys::{self, code, now100, Hwnd, Process, Wake};
use crate::geo::{canvas_of, Area};
use crate::h264::Unit;
use crate::lock;
use crate::state::{Polish, Resets, Seen, Sizing, Stall, State, Watch};
use crate::wire::{self, Cmd, Fault, FrameInfo, Win, MAX_WINS};
use std::collections::HashMap;
use std::io::{BufRead, Write};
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
    fn new(at: Area, try_hardware: bool, sink: &Sink, wake: &Arc<Wake>) -> Result<Self, String> {
        let mut last = String::from("нет видеокарты");
        for a in adapters().into_iter().filter(|_| try_hardware) {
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
        say(format!("кодировщика на видеокарте нет ({last}), сжимаю процессором"));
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

/// Коды выхода: 0 — закончил, 1 — ошибка, 2 — не начал, 3 — встал главный цикл, 4 — паника.
pub fn main() -> ! {
    no_dumps();
    quit(work())
}
fn work() -> u32 {
    if let Err(e) = sys::prepare() {
        say(format!("Media Foundation: {}", code(&e)));
        return 2;
    }
    let wake = match Wake::new() {
        Ok(w) => Arc::new(w),
        Err(e) => {
            say(format!("событие: {}", code(&e)));
            return 2;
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
    let (pid, epoch) = loop {
        match rx.recv() {
            Ok(Cmd::Attach(p, e)) => break (p, e),
            Ok(Cmd::Stop) | Err(_) => return 0,
            Ok(_) => {}
        }
    };
    match Process::open(pid) {
        Ok(p) => match (App { out: out.clone(), wake, rx, process: p, epoch }).run() {
            Ok(()) => 0,
            Err(e) => {
                say(format!("остановился: {e}"));
                out.event(&format!(r#"{{"ev":"error","code":{}}}"#, wire::text(&e)));
                1
            }
        },
        Err(e) => {
            out.event(&format!(r#"{{"ev":"error","code":"{}"}}"#, code(&e)));
            1
        }
    }
}

struct App {
    out: Arc<Out>,
    wake: Arc<Wake>,
    rx: mpsc::Receiver<Cmd>,
    process: Process,
    epoch: u32,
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
        let (mut last_id, mut epoch) = (0u32, self.epoch);
        // Сколько холстов уже было: у каждого своя эпоха.
        let mut canvases = 0u32;
        let (mut credit, mut key, mut dirty) = (0u32, false, false);
        let mut since: Option<i64> = None;
        let mut geometry: Vec<(Hwnd, Area)> = vec![];
        let mut title = None;
        let mut told = now100();
        let mut told_stuck = 0;
        let mut forced = 0u32;
        let (mut resets, mut stall) = (Resets::default(), Stall::default());
        // Что сломалось и до какого времени подождать, прежде чем заводить съёмку заново.
        let mut broken: Option<&str> = None;
        let mut pause = 0i64;
        let mut too_big = false;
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
                    Cmd::Fault(Fault::Broken) => broken = Some("проверка"),
                    Cmd::Fault(Fault::Hang) => std::thread::sleep(std::time::Duration::from_secs(60)),
                    Cmd::Fault(Fault::Panic) => panic!("проверка"),
                    Cmd::Attach(..) | Cmd::Restore | Cmd::Size { .. } => {}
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
            let screen = sys::monitor(main).0;
            let Some(at) = canvas_of(screen) else {
                if screen.w() >= 16 && screen.h() >= 16 && !std::mem::replace(&mut too_big, true) {
                    self.out.event(r#"{"ev":"error","code":"screen-too-big"}"#);
                }
                layers.clear();
                geometry.clear();
                credit = (credit + video.take().map_or(0, |v| v.enc.retire())).min(600);
                continue;
            };
            too_big = false;
            if let Some(v) = &video {
                if v.gpu.lost() {
                    broken = Some("видеокарта сброшена");
                } else if v.enc.dead() {
                    broken = Some("кодировщик остановился");
                }
            }
            let now = now100();
            if let Some(why) = broken.take() {
                say(format!("съёмка заново: {why}"));
                if !resets.again(now) {
                    return Err(why.into());
                }
                layers.clear();
                geometry.clear();
                credit = (credit + video.take().map_or(0, |v| v.enc.retire())).min(600);
                // Драйверу после сброса нужно время, иначе видеокарты ещё не будет в списке.
                pause = now + 10_000_000;
            }
            if now < pause {
                continue;
            }
            if video.as_ref().is_none_or(|v| v.canvas.at != at) {
                layers.clear();
                geometry.clear();
                credit = (credit + video.take().map_or(0, |v| v.enc.retire())).min(600);
                let v = match Video::new(at, !resets.no_hardware(), &sink, &self.wake) {
                    Ok(v) => v,
                    Err(e) => {
                        say(format!("съёмка не началась: {e}"));
                        broken = Some("съёмка не начинается");
                        continue;
                    }
                };
                if canvases > 0 {
                    epoch = epoch.checked_add(1).ok_or("эпохи кончились")?;
                }
                canvases += 1;
                (key, stall) = (true, Stall::default());
                self.out.event(&format!(r#"{{"ev":"video","epoch":{epoch},"w":{},"h":{},"hardware":{}}}"#, at.w(), at.h(), v.hardware));
                video = Some(v);
            }
            let Some(v) = &mut video else { continue };

            sys::step("список окон");
            // Окна: что закрылось, что открылось, что сдвинулось.
            let mut wins = sys::app_windows(self.process.pid);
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
                        say(format!("окно {id} снимается с попытки {}", tries.0 + 1));
                    }
                    layers.push(l);
                    continue;
                };
                // Только что открытое окно бывает ещё не готово: сначала пробуем часто, потом раз в секунду.
                let n = tries.0 + 1;
                later.insert(*h, (n, now100() + if n < 20 { 300_000 } else { 10_000_000 }));
                if n == 1 || n == 20 {
                    say(format!("окно {id} не снимается, попытка {n}: {e}"));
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
                    say(format!("окно {} не снимается: {e}", l.id));
                    if l.hwnd == main {
                        self.out.event(&format!(r#"{{"ev":"error","code":"{e}"}}"#));
                    }
                }
            }
            geometry = wins;
            // Окно раз за разом не отдаёт кадры — открываем его съёмку заново.
            layers.retain(|l| {
                if l.fails >= 10 {
                    say(format!("окно {}: съёмка заново", l.id));
                    later.insert(l.hwnd, (0, now100() + 10_000_000));
                }
                l.fails < 10
            });
            let now = now100();
            if changed {
                polish.changed(now);
            }
            dirty |= changed || polish.due(now);

            // Потерянные кадры: разрешения на них возвращаются, дальше нужен полный кадр.
            let (back, ask) = v.enc.settle();
            credit = credit.saturating_add(back).min(600);
            key |= ask;

            // Кадр уходит, только если его ждут, кодировщик свободен и главное окно уже нарисовано.
            let main_ready = layers.iter().any(|l| l.hwnd == main && l.ready());
            let wanted = (dirty || key) && credit > 0 && main_ready;
            let ready = v.enc.ready();
            if stall.see(now, wanted && !ready) {
                broken = Some("кодировщик не отвечает");
                continue;
            }
            if wanted && ready {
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
                // Главное окно целиком за краем экрана: показывать нечего.
                if !shown.iter().any(|w| w.kind == wire::Kind::Main) {
                    (dirty, key) = (false, true);
                    continue;
                }
                // Номер кадру даёт отправка: потерянный кадр не оставит дырки.
                let info = FrameInfo { epoch, frame: 0, canvas: (at.w() as u16, at.h() as u16), wins: shown };
                sys::step("сжатие");
                match v.enc.encode(&v.gpu, &v.canvas, Job { info, since: since.take() }, key) {
                    Ok(()) => {
                        credit -= 1;
                        (dirty, key) = (false, false);
                    }
                    Err(e) => {
                        say(format!("кадр не сжался: {}", code(&e)));
                        broken = Some("кадр не сжимается");
                    }
                }
            }

            sys::step("отчёт");
            if now - told > 50_000_000 {
                told = now;
                let s = std::mem::take(&mut *lock(&stats));
                if s.frames > 0 {
                    let old = stuck(&mut told_stuck);
                    let ms = |v: i64| v as f64 / 10_000.0;
                    let avg = ms(s.sum) / f64::from(s.fresh.max(1));
                    let bad = forced + layers.iter().map(|l| l.gate.forced).sum::<u32>();
                    self.out.event(&format!(r#"{{"ev":"stats","frames":{},"fresh":{},"ms":{avg:.1},"worst":{:.1},"forced":{bad},"stuck":{old}}}"#, s.frames, s.fresh, ms(s.worst)));
                }
            }
        }
    }
}
