//! Розмір вікна програми під екран Mac: пропорції, три крупності, пам'ять про те, як було. Без WinAPI, тестується будь-де.
//! Змінюється лише саме вікно; масштаб і роздільність Windows — ніколи.

use crate::area::Rect;

/// Що менше вікно на ПК, то крупніше воно на Mac: MU Stream розтягує область на все своє вікно.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Zoom {
    /// Дрібніше: вікно на весь екран ПК (без панелі задач).
    Small,
    Medium,
    Large,
}

impl Zoom {
    pub fn parse(text: &str) -> Option<Zoom> {
        match text {
            "1" => Some(Zoom::Small),
            "2" => Some(Zoom::Medium),
            "3" => Some(Zoom::Large),
            _ => None,
        }
    }

    fn percent(self) -> i64 {
        match self {
            Zoom::Small => 100,
            Zoom::Medium => 75,
            Zoom::Large => 60,
        }
    }
}

/// `2560x1664` — екран Mac.
pub fn parse_size(text: &str) -> Option<(i32, i32)> {
    let lower = text.to_lowercase();
    let (w, h) = lower.split_once(['x', '×'])?;
    let size = (w.trim().parse().ok()?, h.trim().parse().ok()?);
    (size.0 > 0 && size.1 > 0).then_some(size)
}

/// Видима рамка вікна: пропорції `ratio`, у лівому верхньому куті робочої частини екрана (`work`, без панелі задач).
pub fn target(work: Rect, ratio: (i32, i32), zoom: Zoom) -> Rect {
    let (rw, rh) = (i64::from(ratio.0.max(1)), i64::from(ratio.1.max(1)));
    let (ww, wh) = (i64::from(work.width()), i64::from(work.height()));
    let full = ww.min(wh * rw / rh);
    let width = full * zoom.percent() / 100;
    let height = width * rh / rw;
    let side = |v: i64| i32::try_from(v).unwrap_or(i32::MAX / 4);
    Rect::new(work.left, work.top, work.left + side(width), work.top + side(height))
}

/// Windows рахує розмір вікна разом із невидимими краями-тінями: рамка `frame` усередині `window` → повний прямокутник для
/// видимої рамки `wanted`.
pub fn with_shadow(wanted: Rect, window: Rect, frame: Rect) -> Rect {
    Rect::new(
        wanted.left - (frame.left - window.left),
        wanted.top - (frame.top - window.top),
        wanted.right + (window.right - frame.right),
        wanted.bottom + (window.bottom - frame.bottom),
    )
}

/// Що сталося після зміни розміру.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Outcome {
    Exact,
    /// Програма не дає меншого (чи більшого) вікна — лишилося ближче з дозволених.
    Limited,
    /// Розмір не змінився зовсім.
    Fixed,
}

pub fn outcome(before: Rect, wanted: Rect, after: Rect) -> Outcome {
    let same = |a: Rect, b: Rect| (a.width() - b.width()).abs() <= 2 && (a.height() - b.height()).abs() <= 2;
    if same(after, wanted) {
        Outcome::Exact
    } else if same(after, before) {
        Outcome::Fixed
    } else {
        Outcome::Limited
    }
}

/// Скільки вікон усередині програми виходить за її рамку: програма сама їх не перебудувала.
pub fn sticking_out(frame: Rect, inner: &[Rect]) -> usize {
    inner.iter().filter(|r| r.right > frame.right || r.bottom > frame.bottom).count()
}

/// Яким вікно було до нас. Числа — як їх дає Windows (`WINDOWPLACEMENT` і повний прямокутник).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Saved {
    pub window: isize,
    pub pid: u32,
    /// Звичайне, згорнуте чи розгорнуте на весь екран (`showCmd`).
    pub show: u32,
    pub flags: u32,
    /// Місце звичайного вікна, навіть якщо зараз воно згорнуте чи розгорнуте.
    pub normal: Rect,
    /// Де воно було насправді (притиснуте до краю екрана вікно від `normal` відрізняється).
    pub rect: Rect,
    /// Програма (`pick::key`): номер вікна Windows згодом може віддати іншій.
    pub program: String,
}

impl Saved {
    fn line(&self) -> String {
        let (n, r) = (self.normal, self.rect);
        format!(
            "{} {} {} {} {} {} {} {} {} {} {} {} {}",
            self.window, self.pid, self.show, self.flags, n.left, n.top, n.right, n.bottom, r.left, r.top, r.right, r.bottom, self.program
        )
    }

    fn parse(line: &str) -> Option<Saved> {
        let mut parts = line.trim().splitn(13, ' ');
        let window = parts.next()?.parse().ok()?;
        let pid = parts.next()?.parse().ok()?;
        let show = parts.next()?.parse().ok()?;
        let flags = parts.next()?.parse().ok()?;
        let mut n = [0i32; 8];
        for value in &mut n {
            *value = parts.next()?.parse().ok()?;
        }
        let program = parts.next()?.to_string();
        let [a, b, c, d, e, f, g, h] = n;
        Some(Saved {
            window,
            pid,
            show,
            flags,
            normal: Rect::new(a, b, c, d),
            rect: Rect::new(e, f, g, h),
            program,
        })
    }
}

pub fn parse_saved(text: &str) -> Vec<Saved> {
    text.lines().filter_map(Saved::parse).collect()
}

pub fn write_saved(list: &[Saved]) -> String {
    list.iter().map(|s| s.line() + "\r\n").collect()
}

/// Запам'ятати вікно, якщо його ще немає: друга зміна розміру не має затерти справжнє початкове місце.
/// `true` — список змінився.
pub fn remember(list: &mut Vec<Saved>, new: Saved) -> bool {
    if list.iter().any(|s| (s.window, s.pid, &s.program) == (new.window, new.pid, &new.program)) {
        return false;
    }
    list.retain(|s| s.window != new.window);
    list.push(new);
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    const MAC: (i32, i32) = (2560, 1664);

    #[test]
    fn target_keeps_mac_proportions_inside_the_work_area() {
        for work in [
            Rect::new(0, 0, 2560, 1568),
            Rect::new(0, 96, 2560, 1664),
            Rect::new(1920, 0, 3840, 1040),
            Rect::new(-1080, 0, 0, 1880),
        ] {
            let sizes = [Zoom::Small, Zoom::Medium, Zoom::Large].map(|z| target(work, MAC, z));
            for r in sizes {
                assert_eq!((r.left, r.top), (work.left, work.top));
                assert!(r.right <= work.right && r.bottom <= work.bottom, "{r:?} у {work:?}");
                assert!((f64::from(r.width()) / f64::from(r.height()) - 2560.0 / 1664.0).abs() < 0.005, "{r:?}");
            }
            assert!(sizes[0].width() > sizes[1].width() && sizes[1].width() > sizes[2].width());
        }
        assert_eq!(target(Rect::new(0, 0, 2560, 1664), MAC, Zoom::Small), Rect::new(0, 0, 2560, 1664));
        assert_eq!(target(Rect::new(0, 0, 2560, 1664), MAC, Zoom::Medium), Rect::new(0, 0, 1920, 1248));
        assert_eq!(target(Rect::new(0, 0, 2560, 1664), MAC, Zoom::Large), Rect::new(0, 0, 1536, 998));
    }

    #[test]
    fn invisible_borders_are_added() {
        let window = Rect::new(93, 100, 907, 707);
        let frame = Rect::new(100, 100, 900, 700);
        assert_eq!(with_shadow(Rect::new(0, 0, 500, 300), window, frame), Rect::new(-7, 0, 507, 307));
    }

    #[test]
    fn outcomes() {
        let (before, wanted) = (Rect::new(0, 0, 1000, 700), Rect::new(0, 0, 600, 400));
        assert_eq!(outcome(before, wanted, Rect::new(5, 5, 604, 405)), Outcome::Exact);
        assert_eq!(
            outcome(before, wanted, Rect::new(0, 0, 800, 500)),
            Outcome::Limited,
            "мінімальний розмір програми"
        );
        assert_eq!(outcome(before, wanted, before), Outcome::Fixed);
        assert_eq!(outcome(before, before, before), Outcome::Exact, "уже потрібного розміру");
    }

    #[test]
    fn inner_windows_that_did_not_follow() {
        let frame = Rect::new(0, 0, 600, 400);
        assert_eq!(
            sticking_out(
                frame,
                &[Rect::new(10, 50, 590, 390), Rect::new(10, 50, 900, 390), Rect::new(10, 50, 300, 700)]
            ),
            2
        );
    }

    #[test]
    fn memory_of_the_original_place() {
        let first = Saved {
            window: 65552,
            pid: 7,
            show: 3,
            flags: 2,
            normal: Rect::new(-10, 5, 900, 700),
            rect: Rect::new(-8, -8, 2568, 1600),
            program: "d:\\мої програми\\lab\\bis.exe".into(),
        };
        let mut list = Vec::new();
        assert!(remember(&mut list, first.clone()));
        assert!(
            !remember(
                &mut list,
                Saved {
                    rect: Rect::new(0, 0, 1, 1),
                    ..first.clone()
                }
            ),
            "початкове не затерто"
        );
        assert!(remember(&mut list, Saved { window: 1, ..first.clone() }));
        assert_eq!(parse_saved(&write_saved(&list)), list);
        assert_eq!(list[0], first);
        assert!(remember(&mut list, Saved { pid: 8, ..first }), "той самий номер — уже інше вікно");
        assert_eq!(list.len(), 2);
        assert_eq!(parse_saved("сміття\r\n1 2 3\r\n\r\n"), []);
    }

    #[test]
    fn sizes_from_text() {
        assert_eq!(parse_size("2560x1664"), Some(MAC));
        assert_eq!(parse_size("2560×1664"), Some(MAC));
        assert_eq!(parse_size("0x5"), None);
        assert_eq!(parse_size("2560"), None);
        assert_eq!(Zoom::parse("4"), None);
    }
}
