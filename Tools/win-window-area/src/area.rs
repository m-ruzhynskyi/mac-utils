//! Чиста логіка без WinAPI: прямокутники, об'єднання, відносно монітора, вивід. Тестується на будь-якій системі.

use crate::fit::{parse_size, Zoom};
use crate::pick::Query;

/// Прямокутник у фізичних пікселях Windows (ліво, верх, право, низ; право й низ — не включно), як `RECT`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Rect {
    pub left: i32,
    pub top: i32,
    pub right: i32,
    pub bottom: i32,
}

impl Rect {
    pub fn new(left: i32, top: i32, right: i32, bottom: i32) -> Self {
        Rect { left, top, right, bottom }
    }

    pub fn width(&self) -> i32 {
        (self.right - self.left).max(0)
    }

    pub fn height(&self) -> i32 {
        (self.bottom - self.top).max(0)
    }

    pub fn is_empty(&self) -> bool {
        self.width() == 0 || self.height() == 0
    }

    /// Найменший прямокутник, що містить обидва. Порожні не рахуються.
    pub fn union(&self, other: &Rect) -> Rect {
        if self.is_empty() {
            return *other;
        }
        if other.is_empty() {
            return *self;
        }
        Rect::new(
            self.left.min(other.left),
            self.top.min(other.top),
            self.right.max(other.right),
            self.bottom.max(other.bottom),
        )
    }

    /// Спільна частина; немає — порожній прямокутник.
    pub fn intersection(&self, other: &Rect) -> Rect {
        let r = Rect::new(
            self.left.max(other.left),
            self.top.max(other.top),
            self.right.min(other.right),
            self.bottom.min(other.bottom),
        );
        if r.is_empty() {
            Rect::new(0, 0, 0, 0)
        } else {
            r
        }
    }
}

/// Що бачить MU Stream: область відносно лівого верхнього кута монітора й розмір монітора — у фізичних пікселях.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Report {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
    pub screen_width: i32,
    pub screen_height: i32,
    /// Номер монітора з 1 (порядок Windows).
    pub monitor: usize,
    /// Масштаб Windows на цьому моніторі, %. Лише читається: за ним MU Stream рахує звичайний розмір вікна на Mac.
    pub scale: u32,
    pub process: String,
    pub title: String,
}

/// Тонші за це вікна — службові (рамки-тіні, приховані вікна 1×1 у кутку екрана): вони лише розтягли б область.
const MIN_SIDE: i32 = 8;

impl Report {
    /// Вікно програми з її меню й діалогами (`windows`) на моніторі `monitor_rect`: об'єднання, обрізане монітором,
    /// відносно його кута. Нічого не видно на моніторі — `None`.
    pub fn new(windows: &[Rect], monitor_rect: Rect, monitor: usize, process: &str, title: &str) -> Option<Report> {
        let joined = windows
            .iter()
            .filter(|w| w.width() >= MIN_SIDE && w.height() >= MIN_SIDE)
            .map(|w| w.intersection(&monitor_rect))
            .fold(Rect::new(0, 0, 0, 0), |acc, r| acc.union(&r));
        if joined.is_empty() {
            return None;
        }
        Some(Report {
            x: joined.left - monitor_rect.left,
            y: joined.top - monitor_rect.top,
            width: joined.width(),
            height: joined.height(),
            screen_width: monitor_rect.width(),
            screen_height: monitor_rect.height(),
            monitor,
            scale: 100,
            process: process.to_string(),
            title: title.to_string(),
        })
    }

    /// Рядок для MU Stream («Вікно → Показати лише область…»): лише числа, без назв.
    pub fn line(&self) -> String {
        format!(
            "MU-AREA x={} y={} w={} h={} screen={}x{} monitor={} scale={}",
            self.x, self.y, self.width, self.height, self.screen_width, self.screen_height, self.monitor, self.scale
        )
    }

    /// Те саме в JSON — у формі майбутнього `app.area` (ТЗ): area, screen, плюс монітор і програма.
    pub fn json(&self) -> String {
        format!(
            "{{\"area\":{{\"x\":{},\"y\":{},\"width\":{},\"height\":{}}},\"screen\":{{\"width\":{},\"height\":{}}},\"monitor\":{},\"scale\":{},\"process\":\"{}\",\"title\":\"{}\"}}",
            self.x,
            self.y,
            self.width,
            self.height,
            self.screen_width,
            self.screen_height,
            self.monitor,
            self.scale,
            json_escape(&self.process),
            json_escape(&self.title)
        )
    }
}

/// Рядок JSON: лапки, зворотна риска й керівні символи.
pub fn json_escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}

/// Аргументи: `[ПРОГРАМА] [--all] [--watch] [--json] [--choose]`.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Args {
    pub query: Option<Query>,
    pub watch: bool,
    pub json_only: bool,
    /// Усі видимі вікна програми однією рамкою, а не лише активне.
    pub all: bool,
    /// Одразу показати список, навіть якщо програму вже запам'ятано.
    pub choose: bool,
    /// Змінити розмір вікна програми.
    pub zoom: Option<Zoom>,
    /// Екран Mac, під пропорції якого; `None` — як у монітора ПК (роздільність стриму зазвичай та сама).
    pub mac: Option<(i32, i32)>,
    /// Повернути вікнам розмір і місце, які були до нас.
    pub back: bool,
}

/// Що шукати, коли програму не задано й не запам'ятано: по черзі, перше знайдене.
pub const DEFAULTS: [&str; 2] = ["Bis.exe", "BRAVO"];

pub fn parse_args<I: IntoIterator<Item = String>>(args: I) -> Result<Args, String> {
    let mut out = Args::default();
    let mut args = args.into_iter();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--watch" | "-w" => out.watch = true,
            "--json" => out.json_only = true,
            "--all" | "-a" => out.all = true,
            "--choose" | "-c" => out.choose = true,
            "--back" => out.back = true,
            "--zoom" => {
                out.zoom = Some(
                    args.next()
                        .as_deref()
                        .and_then(Zoom::parse)
                        .ok_or("--zoom: 1 — дрібніше, 2 — середньо, 3 — крупніше")?,
                );
            }
            "--mac" => {
                out.mac = Some(
                    args.next()
                        .as_deref()
                        .and_then(parse_size)
                        .ok_or("--mac: розмір екрана Mac, наприклад 2560x1664")?,
                )
            }
            "--help" | "-h" | "/?" => return Err(String::new()),
            other if other.starts_with('-') => return Err(format!("невідомий параметр {other}")),
            other => {
                if out.query.is_some() {
                    return Err("програму вже задано; назва з кількох слів — у лапках, файл — один".to_string());
                }
                out.query = Some(Query::parse(other).ok_or("порожня назва")?);
            }
        }
    }
    Ok(out)
}

pub const USAGE: &str = "win-window-area [ПРОГРАМА] [--all] [--watch] [--json] [--choose] [--zoom 1|2|3 [--mac ШxВ]] [--back]
  ПРОГРАМА  шлях до exe (файл можна перетягнути на утиліту) або частина заголовка (і вікон усередині), імені exe чи шляху
            Без неї — вибрана минулого разу, а якщо такої немає — Bis.exe чи BRAVO; не знайшлося — список відкритих програм
  --all     усі видимі вікна програми однією рамкою (типово — активне вікно з його меню й діалогами)
  --choose  вибрати програму зі списку заново
  --watch   друкувати щоразу, коли активним стає інше вікно програми або щось зсувається чи змінює розмір
  --zoom    змінити розмір самого вікна програми під пропорції Mac: 1 — дрібніше (на весь екран), 2 — середньо, 3 — крупніше.
            Масштаб і роздільність Windows не змінюються. --mac — екран Mac, якщо його пропорції не такі, як у монітора ПК
  --back    повернути вікну розмір, місце і стан, які були до --zoom
  --json    лише JSON (без рядка MU-AREA)
Рядок MU-AREA скопіюйте в MU Stream: «Вікно → Показати лише область…».";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn union_and_intersection() {
        let a = Rect::new(100, 100, 300, 200);
        let b = Rect::new(250, 150, 400, 500);
        assert_eq!(a.union(&b), Rect::new(100, 100, 400, 500));
        assert_eq!(a.intersection(&b), Rect::new(250, 150, 300, 200));
        assert!(a.intersection(&Rect::new(500, 500, 600, 600)).is_empty());
        assert_eq!(Rect::new(0, 0, 0, 0).union(&a), a);
    }

    #[test]
    fn report_is_relative_to_monitor_and_clipped() {
        // Другий монітор праворуч (2560 px), вікно трохи виходить за його край, меню нижче вікна.
        let monitor = Rect::new(2560, 0, 2560 + 1920, 1080);
        let window = Rect::new(2600, 50, 2600 + 1280, 50 + 800);
        let menu = Rect::new(2700, 840, 2900, 1200);
        let r = Report::new(&[window, menu], monitor, 2, "bravo.exe", "BRAVO Interface Shell");
        let r = r.unwrap_or_else(|| panic!("вікно на моніторі"));
        assert_eq!(
            (r.x, r.y, r.width, r.height),
            (40, 50, 1280, 1030),
            "меню розширює донизу, але не за монітор"
        );
        assert_eq!((r.screen_width, r.screen_height, r.monitor), (1920, 1080, 2));
        assert_eq!(r.line(), "MU-AREA x=40 y=50 w=1280 h=1030 screen=1920x1080 monitor=2 scale=100");
    }

    #[test]
    fn scaled_monitor_is_in_physical_pixels() {
        // 150 %: вікно 1000×600 логічних = 1500×900 фізичних; DWM уже віддає фізичні — тут лише відносність.
        let monitor = Rect::new(0, 0, 2560, 1664);
        let r = Report::new(&[Rect::new(300, 200, 1800, 1100)], monitor, 1, "p.exe", "t");
        assert_eq!(r.map(|r| (r.x, r.y, r.width, r.height)), Some((300, 200, 1500, 900)));
    }

    #[test]
    fn nothing_on_monitor() {
        let monitor = Rect::new(0, 0, 1920, 1080);
        assert_eq!(Report::new(&[Rect::new(-500, 0, -100, 300)], monitor, 1, "p", "t"), None);
        assert_eq!(Report::new(&[], monitor, 1, "p", "t"), None);
    }

    #[test]
    fn json_shape_and_escaping() {
        let monitor = Rect::new(0, 0, 2560, 1664);
        let r = Report::new(&[Rect::new(10, 20, 110, 220)], monitor, 1, "a\\b.exe", "Назва \"1\"\n");
        assert_eq!(
            r.map(|r| r.json()),
            Some("{\"area\":{\"x\":10,\"y\":20,\"width\":100,\"height\":200},\"screen\":{\"width\":2560,\"height\":1664},\"monitor\":1,\"scale\":100,\"process\":\"a\\\\b.exe\",\"title\":\"Назва \\\"1\\\"\\n\"}".to_string())
        );
    }

    #[test]
    fn service_windows_do_not_stretch_the_area() {
        let monitor = Rect::new(0, 0, 1920, 1080);
        let r = Report::new(
            &[Rect::new(0, 0, 1, 1), Rect::new(300, 200, 1300, 900), Rect::new(1300, 0, 1304, 1080)],
            monitor,
            1,
            "p",
            "t",
        );
        assert_eq!(r.map(|r| (r.x, r.y, r.width, r.height)), Some((300, 200, 1000, 700)));
    }

    #[test]
    fn args() {
        let parse = |a: &[&str]| parse_args(a.iter().map(|s| s.to_string()));
        assert_eq!(parse(&[]), Ok(Args::default()));
        let notepad = Some(Query::Name("Notepad".into()));
        assert_eq!(
            parse(&["Notepad", "-w"]),
            Ok(Args {
                query: notepad,
                watch: true,
                ..Args::default()
            })
        );
        let dropped = Some(Query::Path("C:\\Program Files\\B\\b.exe".into()));
        assert_eq!(
            parse(&["C:\\Program Files\\B\\b.exe"]),
            Ok(Args {
                query: dropped,
                ..Args::default()
            }),
            "перетягнутий exe"
        );
        assert_eq!(
            parse(&["--json", "-c", "-a"]),
            Ok(Args {
                all: true,
                json_only: true,
                choose: true,
                ..Args::default()
            })
        );
        assert!(parse(&["a", "b"]).is_err());
        let zoom = Args {
            zoom: Some(Zoom::Large),
            mac: Some((2560, 1664)),
            ..Args::default()
        };
        assert_eq!(parse(&["--zoom", "3", "--mac", "2560x1664"]), Ok(zoom));
        assert_eq!(
            parse(&["--back"]),
            Ok(Args {
                back: true,
                ..Args::default()
            })
        );
        assert!(parse(&["--zoom"]).is_err() && parse(&["--zoom", "9"]).is_err() && parse(&["--mac", "x"]).is_err());
        assert!(parse(&["--x"]).is_err());
        assert!(parse(&[""]).is_err());
        assert_eq!(parse(&["--help"]), Err(String::new()));
    }
}
