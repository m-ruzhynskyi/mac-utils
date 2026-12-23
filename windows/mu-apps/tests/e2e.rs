//! Настоящий `mu-apps.exe` снимает тестовую программу на настоящем рабочем столе Windows.
//! Сжатый поток разбирает независимый декодер (ffmpeg), и каждый кадр проверяется на чёрное.
#![cfg(windows)]
#![allow(clippy::undocumented_unsafe_blocks, clippy::unwrap_used, clippy::expect_used)]

use mu_apps::wire::{read_video, FrameInfo, Kind, EVENT, VIDEO};
use std::io::{Read, Write};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};
use windows::core::w;
use windows::Win32::Foundation::*;
use windows::Win32::UI::WindowsAndMessaging::*;

struct Frame {
    info: FrameInfo,
    key: bool,
    h264: Vec<u8>,
}
enum Rec {
    Event(String),
    Frame(Frame),
}
/// Процесс, который не переживёт тест.
struct Kill(Child);
impl Drop for Kill {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn demo_exe() -> PathBuf {
    PathBuf::from(env!("CARGO_BIN_EXE_mu-apps")).parent().unwrap().join("examples/demo.exe")
}

struct Rig {
    demo: Kill,
    main: isize,
    helper: Kill,
    rx: mpsc::Receiver<Rec>,
    events: Vec<String>,
    frames: Vec<Frame>,
}
impl Rig {
    fn start(mode: &[&str]) -> Self {
        let bin = PathBuf::from(env!("CARGO_BIN_EXE_mu-apps"));
        let demo = Kill(Command::new(demo_exe()).args(mode).spawn().unwrap());
        let end = Instant::now() + Duration::from_secs(10);
        let main = loop {
            if let Ok(h) = unsafe { FindWindowW(w!("MuDemoMain"), None) } {
                break h.0 as isize;
            }
            assert!(Instant::now() < end, "тестовая программа не открылась");
            std::thread::sleep(Duration::from_millis(50));
        };
        let mut helper = Kill(Command::new(bin).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap());
        let mut o = helper.0.stdout.take().unwrap();
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || loop {
            let mut head = [0; 5];
            if o.read_exact(&mut head).is_err() {
                return;
            }
            let n = u32::from_be_bytes([head[0], head[1], head[2], head[3]]) as usize;
            assert!((1..8 << 20).contains(&n), "длина записи {n}");
            let mut body = vec![0; n - 1];
            o.read_exact(&mut body).unwrap();
            let r = match head[4] {
                EVENT => Rec::Event(String::from_utf8(body).unwrap()),
                VIDEO => {
                    let (info, key, data) = read_video(&body).expect("кадр не разобран");
                    Rec::Frame(Frame { info, key, h264: data.to_vec() })
                }
                k => panic!("незнакомый вид {k}"),
            };
            if tx.send(r).is_err() {
                return;
            }
        });
        let mut s = Self { demo, main, helper, rx, events: vec![], frames: vec![] };
        let pid = s.demo.0.id();
        s.say(&format!("attach {pid} 7"));
        s
    }
    fn say(&mut self, line: &str) {
        writeln!(self.helper.0.stdin.as_mut().unwrap(), "{line}").unwrap();
    }
    fn tell(&self, n: u32) {
        unsafe { PostMessageW(Some(HWND(self.main as *mut _)), WM_APP + n, WPARAM(0), LPARAM(0)) }.unwrap();
    }
    fn take(&mut self, wait: Duration) -> bool {
        match self.rx.recv_timeout(wait) {
            Ok(Rec::Event(e)) => {
                println!("{e}");
                self.events.push(e);
            }
            Ok(Rec::Frame(f)) => self.frames.push(f),
            Err(_) => return false,
        }
        true
    }
    /// Ждёт событие, которое пришло после `from`-го.
    fn event(&mut self, from: usize, what: &str, secs: u64) -> String {
        let end = Instant::now() + Duration::from_secs(secs);
        loop {
            if let Some(e) = self.events[from..].iter().find(|e| e.contains(what)) {
                return e.clone();
            }
            assert!(Instant::now() < end, "не дождались «{what}», были: {:?}", self.events);
            self.take(Duration::from_millis(50));
        }
    }
    /// Ждёт новый кадр, для которого верно `f`.
    fn frame(&mut self, what: &str, f: impl Fn(&FrameInfo) -> bool) -> FrameInfo {
        let from = self.frames.len();
        let end = Instant::now() + Duration::from_secs(10);
        loop {
            if let Some(x) = self.frames[from..].iter().find(|x| f(&x.info)) {
                return x.info.clone();
            }
            if Instant::now() >= end {
                let last = self.frames.last().map(|f| f.info.clone());
                // Кто застрял: тестовая программа не закрыла окно или помощник не видит этого.
                let popup = unsafe { FindWindowW(w!("MuDemoPopup"), None) }.is_ok_and(|h| unsafe { IsWindowVisible(h) }.as_bool());
                let n = self.frames.len();
                self.say("key");
                self.rest(2000);
                let alive = self.frames.len() - n;
                panic!("не дождались кадра «{what}»; второе окно на ПК: {popup}; кадров по просьбе: {alive}; последний: {last:?}");
            }
            self.take(Duration::from_millis(50));
        }
    }
    fn rest(&mut self, ms: u64) {
        let end = Instant::now() + Duration::from_millis(ms);
        while Instant::now() < end {
            self.take(Duration::from_millis(20));
        }
    }
}

fn of(i: &FrameInfo, k: Kind) -> Option<mu_apps::geo::Area> {
    i.wins.iter().find(|w| w.kind == k).map(|w| w.at)
}

#[test]
fn whole_life() {
    let mut r = Rig::start(&[]);
    r.event(0, r#""state":"ready""#, 10);
    // Заголовок с кавычками доходит целым.
    assert!(r.event(0, r#""ev":"title""#, 5).contains(r#"Проба \"окно\""#));
    // Без разрешения кадров нет.
    r.rest(700);
    assert!(r.frames.is_empty());
    r.say("go 600");
    let first = r.frame("главное окно", |i| of(i, Kind::Main).is_some());
    assert!(r.frames[0].key && r.frames[0].info.frame == 0 && first.epoch == 7);
    r.rest(900);

    // Размер: по запросу, и в ответ — что вышло на деле.
    for (n, w, h) in [(1, 700, 500), (2, 400, 260), (3, 760, 560)] {
        let from = r.events.len();
        r.say(&format!("size {n} {w} {h}"));
        let e = r.event(from, &format!(r#""ev":"size","n":{n},"#), 5);
        assert!(e.contains(&format!(r#""w":{w},"h":{h}"#)), "{e}");
        r.frame("новый размер", |i| of(i, Kind::Main).is_some_and(|a| (a.w() - w).abs() <= 2 && (a.h() - h).abs() <= 2));
        r.rest(400);
    }
    let from = r.events.len();
    r.say("size 4 420 300");
    r.event(from, r#""n":4"#, 5);
    r.rest(500);

    // Чужой процесс положил своё окно поверх и назвал владельцем окно программы. На Mac его быть не должно.
    let stranger = Kill(Command::new(demo_exe()).args(["stranger", &r.main.to_string()]).spawn().unwrap());
    let end = Instant::now() + Duration::from_secs(10);
    let h = loop {
        match unsafe { FindWindowW(w!("MuDemoStranger"), None) } {
            Ok(h) if unsafe { IsWindowVisible(h) }.as_bool() => break h,
            _ => assert!(Instant::now() < end, "чужое окно не открылось"),
        }
        r.rest(50);
    };
    assert_eq!(unsafe { GetWindow(h, GW_OWNER) }.unwrap().0 as isize, r.main, "владелец не тот, тест ничего не проверяет");
    r.rest(700);
    let from = r.frames.len();
    r.say("key");
    r.rest(700);
    assert!(r.frames.len() > from, "нет кадров при чужом окне");
    for f in &r.frames[from..] {
        assert_eq!(f.info.wins.len(), 1, "чужое окно попало в картинку: {:?}", f.info);
    }
    drop(stranger);
    r.rest(300);

    // Список за краем: сначала чёрный, показать его можно только нарисованным.
    r.tell(1);
    let i = r.frame("список", |i| i.wins.len() == 2);
    let (m, p) = (of(&i, Kind::Main).unwrap(), of(&i, Kind::Other).unwrap());
    assert!(p.r > m.r && p.b > m.b, "список не вышел за край: {i:?}");
    assert_eq!(i.wins[0].kind, Kind::Other, "список должен быть сверху");
    r.rest(500);
    r.tell(2);
    r.frame("список закрыт", |i| i.wins.len() == 1);

    // Окно с вопросом.
    r.tell(3);
    r.frame("вопрос", |i| of(i, Kind::Dialog).is_some());
    r.rest(500);
    r.tell(4);
    r.frame("вопрос закрыт", |i| i.wins.len() == 1);

    // Полный кадр по просьбе.
    let from = r.frames.len();
    r.say("key");
    r.rest(700);
    assert!(r.frames[from..].iter().any(|f| f.key), "нет полного кадра по просьбе");

    // Свернули и развернули.
    let from = r.events.len();
    unsafe {
        let _ = ShowWindowAsync(HWND(r.main as *mut _), SW_MINIMIZE);
    }
    r.event(from, "minimized", 5);
    r.say("restore");
    r.event(from, r#""state":"ready""#, 5);
    r.frame("после разворачивания", |i| of(i, Kind::Main).is_some());
    r.rest(500);

    // Зависла и ожила.
    let from = r.events.len();
    r.tell(5);
    unsafe { PostMessageW(Some(HWND(r.main as *mut _)), WM_NULL, WPARAM(0), LPARAM(0)) }.unwrap();
    r.event(from, "hung", 9);
    r.event(from, r#""state":"ready""#, 9);
    r.event(0, r#""ev":"stats""#, 6);

    // Закрылась: помощник говорит об этом и выходит сам.
    let from = r.events.len();
    unsafe { PostMessageW(Some(HWND(r.main as *mut _)), WM_CLOSE, WPARAM(0), LPARAM(0)) }.unwrap();
    r.event(from, "closed", 5);
    let end = Instant::now() + Duration::from_secs(5);
    while r.helper.0.try_wait().unwrap().is_none() {
        assert!(Instant::now() < end, "помощник не вышел");
        std::thread::sleep(Duration::from_millis(50));
    }

    // Номера кадров без дыр, каждый раз новая эпоха начинается с полного кадра.
    for (a, b) in r.frames.iter().zip(&r.frames[1..]) {
        if a.info.epoch == b.info.epoch {
            assert_eq!(b.info.frame, a.info.frame + 1);
        } else {
            assert!(b.key && b.info.frame == 0);
        }
    }
    assert!(r.events.iter().rev().find(|e| e.contains("stats")).unwrap().contains(r#""forced":0"#), "показано недорисованное");
    decode(&r.frames);
}

/// Главное окно со спрятанным владельцем — тоже главное.
#[test]
fn hidden_owner() {
    let mut r = Rig::start(&["owned"]);
    r.event(0, r#""state":"ready""#, 10);
    r.say("go 60");
    r.frame("главное окно", |i| of(i, Kind::Main).is_some());
}

/// Съёмка сломалась: новая эпоха с полного кадра, прежняя больше не появляется, разрешения не теряются.
#[test]
fn recovers() {
    let mut r = Rig::start(&[]);
    r.event(0, r#""state":"ready""#, 10);
    r.say("go 600");
    r.frame("первая эпоха", |i| i.epoch == 7);
    for epoch in 8..=10 {
        r.say("test-broken");
        r.frame("новая эпоха", |i| i.epoch == epoch);
        r.rest(500);
    }
    for (a, b) in r.frames.iter().zip(&r.frames[1..]) {
        let next = if a.info.epoch == b.info.epoch { b.info.frame == a.info.frame + 1 } else { b.info.epoch == a.info.epoch + 1 && b.info.frame == 0 && b.key };
        assert!(next, "порядок кадров: {:?} → {:?}", a.info, b.info);
    }
    // Чинить без конца нельзя: шестая поломка за минуту завершает помощника.
    for _ in 0..3 {
        r.say("test-broken");
        r.rest(1500);
    }
    assert_eq!(r.helper.0.wait().unwrap().code(), Some(1));
}

/// Помощник встал или упал, а его журнал никто не читает: выйти он всё равно обязан.
#[test]
fn dies_without_reader() {
    for (what, code) in [("test-hang", 3), ("test-panic", 4)] {
        let demo = Kill(Command::new(demo_exe()).spawn().unwrap());
        let mut c = Kill(Command::new(env!("CARGO_BIN_EXE_mu-apps")).stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::piped()).spawn().unwrap());
        drop(c.0.stderr.take());
        let mut to = c.0.stdin.take().unwrap();
        writeln!(to, "attach {} 1", demo.0.id()).unwrap();
        std::thread::sleep(Duration::from_secs(2));
        writeln!(to, "{what}").unwrap();
        let end = Instant::now() + Duration::from_secs(14);
        let got = loop {
            if let Some(s) = c.0.try_wait().unwrap() {
                break s.code();
            }
            assert!(Instant::now() < end, "{what}: помощник не вышел");
            std::thread::sleep(Duration::from_millis(50));
        };
        assert_eq!(got, Some(code), "{what}");
    }
}

/// Помощник без MU Station жить не должен.
#[test]
fn dies_with_parent() {
    let mut c = Command::new(env!("CARGO_BIN_EXE_mu-apps")).stdin(Stdio::piped()).stdout(Stdio::null()).spawn().unwrap();
    std::thread::sleep(Duration::from_millis(500));
    assert!(c.try_wait().unwrap().is_none());
    drop(c.stdin.take());
    let end = Instant::now() + Duration::from_secs(5);
    while c.try_wait().unwrap().is_none() {
        assert!(Instant::now() < end, "помощник остался жить");
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// Память помощника, КБ.
fn memory(pid: u32) -> u64 {
    let o = Command::new("tasklist").args(["/fi", &format!("PID eq {pid}"), "/fo", "csv", "/nh"]).output().unwrap();
    let t = String::from_utf8_lossy(&o.stdout).into_owned();
    t.rsplit("\",\"").next().unwrap().chars().filter(char::is_ascii_digit).collect::<String>().parse().expect("память не прочитана")
}

/// Долгая работа: размер, списки и вопросы по кругу. Сколько секунд — `MU_SOAK`.
#[test]
#[ignore = "долгий: cargo test --test e2e soak -- --ignored"]
fn soak() {
    let secs: u64 = std::env::var("MU_SOAK").ok().and_then(|s| s.parse().ok()).unwrap_or(60);
    let mut r = Rig::start(&[]);
    r.event(0, r#""state":"ready""#, 10);
    let pid = r.helper.0.id();
    let begin = Instant::now();
    let (mut round, mut early, mut last) = (0, 0, 0);
    while begin.elapsed() < Duration::from_secs(secs) {
        round += 1;
        r.say("go 600");
        let (w, h) = (360 + round * 37 % 400, 260 + round * 53 % 300);
        let from = r.events.len();
        r.say(&format!("size {round} {w} {h}"));
        let e = r.event(from, &format!(r#""ev":"size","n":{round},"#), 5);
        assert!(e.contains(&format!(r#""w":{w},"h":{h}"#)), "круг {round}: {e}");
        r.rest(350);
        for open in [1, 3] {
            r.tell(open);
            r.frame("второе окно", |i| i.wins.len() == 2);
            r.rest(150);
            r.tell(open + 1);
            r.frame("второе окно закрыто", |i| i.wins.len() == 1);
        }
        if round % 10 == 0 {
            last = memory(pid);
            if round == 20 {
                early = last;
            }
        }
    }
    let state = r.events.iter().filter(|e| e.contains(r#""ev":"state""#) || e.contains(r#""ev":"error""#)).count();
    println!("кругов {round}, память: {early} → {last} КБ, событий состояния {state}");
    assert!(round > 20 && last < early + 40_000, "память растёт: {early} → {last} КБ");
    assert!(!r.events.iter().any(|e| e.contains(r#""ev":"error""#)), "были ошибки: {:?}", r.events);
    let stuck = r.events.iter().rev().find_map(|e| e.split(r#""stuck":"#).nth(1)).unwrap().trim_end_matches('}').parse::<u32>().unwrap();
    assert!(stuck == 0, "съёмки не закрываются: {stuck}");
    decode(&r.frames);
}

/// Весь поток — ffmpeg: ни одной ошибки, кадров столько же, внутри окон нет чёрного.
fn decode(frames: &[Frame]) {
    let (w, h) = (usize::from(frames[0].info.canvas.0), usize::from(frames[0].info.canvas.1));
    assert!(frames.iter().all(|f| f.info.epoch == 7), "холст сменился, а не должен был");
    let mut c = Command::new(std::env::var("MU_FFMPEG").unwrap_or("ffmpeg".into()))
        .args(["-v", "error", "-xerror", "-f", "h264", "-i", "pipe:0", "-fps_mode", "passthrough", "-f", "rawvideo", "-pix_fmt", "bgr24", "pipe:1"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("нужен ffmpeg");
    let mut to = c.stdin.take().unwrap();
    let all: Vec<u8> = frames.iter().flat_map(|f| f.h264.clone()).collect();
    let feed = std::thread::spawn(move || {
        let _ = to.write_all(&all);
    });
    let mut from = c.stdout.take().unwrap();
    let mut pic = vec![0u8; w * h * 3];
    let mut n = 0;
    let mut worst = 0.0f64;
    let mut bad = vec![];
    while from.read_exact(&mut pic).is_ok() {
        let info = &frames[n].info;
        // Цвет чужого окна: его нет ни в одном кадре, даже кусочком.
        let alien = pic.as_chunks::<3>().0.iter().filter(|p| p[0] > 150 && p[1] < 70 && p[2] > 150).count();
        assert!(alien < 20, "в кадре {n} видно чужое окно: {alien} точек");
        for win in &info.wins {
            let (mut black, mut all) = (0u32, 0u32);
            // Рамку и тень не считаем.
            let a = win.at;
            for y in (a.t + 34..a.b - 10).step_by(3).filter(|y| (0..h as i32).contains(y)) {
                for x in (a.l + 10..a.r - 10).step_by(3).filter(|x| (0..w as i32).contains(x)) {
                    let p = &pic[(y as usize * w + x as usize) * 3..][..3];
                    all += 1;
                    black += u32::from(p.iter().all(|c| *c < 24));
                }
            }
            let share = f64::from(black) / f64::from(all.max(1));
            worst = worst.max(share);
            if share > 0.02 {
                bad.push((n, win.kind, share));
            }
        }
        n += 1;
    }
    feed.join().unwrap();
    let r = c.wait_with_output().unwrap();
    println!("кадров {}, раскодировано {n}, холст {w}×{h}, худшая доля чёрного {worst:.4}", frames.len());
    assert!(r.status.success() && r.stderr.is_empty(), "ffmpeg: {}", String::from_utf8_lossy(&r.stderr));
    assert_eq!(n, frames.len());
    assert!(bad.is_empty(), "чёрное в кадрах: {bad:?}");
}
