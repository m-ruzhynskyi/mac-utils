//! Разговор с MU Station через stdin и stdout. Сети здесь нет.
//!
//! stdin — строки: `attach <pid>`, `size <n> <w> <h>`, `go <кадров>`, `key`, `restore`, `stop`.
//! Закрылся stdin — помощник выходит.
//! stdout — записи `длина u32 (big-endian) | вид u8 | тело`: вид 1 — событие JSON, вид 2 — кадр видео.
use crate::geo::Area;
use std::fmt::Write as _;

#[derive(Debug, PartialEq, Clone, Copy)]
pub enum Cmd {
    Attach(u32),
    /// Номер просьбы и желаемый видимый размер окна.
    Size {
        n: u32,
        w: i32,
        h: i32,
    },
    /// Можно отдать ещё столько кадров: без разрешения не сжимаем, и память не растёт.
    Go(u32),
    /// Нужен полный кадр.
    Key,
    /// Развернуть свёрнутое.
    Restore,
    Stop,
}
/// Незнакомая или кривая строка — None, её пропускают.
pub fn parse(line: &str) -> Option<Cmd> {
    let mut p = line.split_ascii_whitespace();
    let name = p.next()?;
    let mut nums = vec![];
    for x in p {
        // Только цифры: «+5» и «-5» не числа протокола.
        if x.len() > 10 || !x.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        nums.push(x.parse::<u32>().ok()?);
    }
    let side = |v: u32| (16..=16384).contains(&v).then_some(v as i32);
    match (name, nums.as_slice()) {
        ("attach", &[pid]) if pid > 4 => Some(Cmd::Attach(pid)),
        ("size", &[n, w, h]) => Some(Cmd::Size { n, w: side(w)?, h: side(h)? }),
        ("go", &[n]) if n <= 600 => Some(Cmd::Go(n)),
        ("key", []) => Some(Cmd::Key),
        ("restore", []) => Some(Cmd::Restore),
        ("stop", []) => Some(Cmd::Stop),
        _ => None,
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub enum Kind {
    Main = 0,
    Menu = 1,
    Dialog = 2,
    List = 3,
    Tip = 4,
    #[default]
    Other = 5,
}
/// Вид окна по стандартному классу Windows; своё окно с заголовком, которое запретило главное, — диалог.
pub fn kind_of(class: &str, caption: bool, main_disabled: bool) -> Kind {
    match class {
        "#32768" => Kind::Menu,
        "#32770" => Kind::Dialog,
        "ComboLBox" => Kind::List,
        "tooltips_class32" => Kind::Tip,
        _ if caption && main_disabled => Kind::Dialog,
        _ => Kind::Other,
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Win {
    pub id: u32,
    pub kind: Kind,
    pub radius: u8,
    /// Место на холсте; может выходить за его край.
    pub at: Area,
}
#[derive(Clone, PartialEq, Debug, Default)]
pub struct FrameInfo {
    pub epoch: u32,
    pub frame: u32,
    pub canvas: (u16, u16),
    /// Сверху вниз.
    pub wins: Vec<Win>,
}
pub const MAX_WINS: usize = 32;

pub const EVENT: u8 = 1;
pub const VIDEO: u8 = 2;
pub fn record(kind: u8, body: &[u8]) -> Vec<u8> {
    let mut v = Vec::with_capacity(body.len() + 5);
    v.extend_from_slice(&(body.len() as u32 + 1).to_be_bytes());
    v.push(kind);
    v.extend_from_slice(body);
    v
}

/// Тело кадра: полный ли, номера, холст, окна, H.264. Числа big-endian.
pub fn video(i: &FrameInfo, key: bool, h264: &[u8]) -> Vec<u8> {
    let wins = &i.wins[..i.wins.len().min(MAX_WINS)];
    let mut v = Vec::with_capacity(h264.len() + 14 + wins.len() * 22);
    v.push(u8::from(key));
    v.extend_from_slice(&i.epoch.to_be_bytes());
    v.extend_from_slice(&i.frame.to_be_bytes());
    v.extend_from_slice(&i.canvas.0.to_be_bytes());
    v.extend_from_slice(&i.canvas.1.to_be_bytes());
    v.push(wins.len() as u8);
    for w in wins {
        v.extend_from_slice(&w.id.to_be_bytes());
        v.extend_from_slice(&[w.kind as u8, w.radius]);
        for x in [w.at.l, w.at.t, w.at.w(), w.at.h()] {
            v.extend_from_slice(&x.to_be_bytes());
        }
    }
    v.extend_from_slice(h264);
    v
}
/// Обратный разбор; лишнее, короткое и невозможное — None.
pub fn read_video(b: &[u8]) -> Option<(FrameInfo, bool, &[u8])> {
    struct R<'a>(&'a [u8]);
    impl<'a> R<'a> {
        fn take<const N: usize>(&mut self) -> Option<[u8; N]> {
            let (a, rest) = self.0.split_first_chunk::<N>()?;
            self.0 = rest;
            Some(*a)
        }
    }
    let mut r = R(b);
    let [key] = r.take()?;
    let (epoch, frame) = (u32::from_be_bytes(r.take()?), u32::from_be_bytes(r.take()?));
    let canvas = (u16::from_be_bytes(r.take()?), u16::from_be_bytes(r.take()?));
    let [n] = r.take()?;
    if key > 1 || !(1..=MAX_WINS).contains(&usize::from(n)) || !(16..=4096).contains(&canvas.0) || !(16..=2304).contains(&canvas.1) || canvas.0 % 2 + canvas.1 % 2 != 0 {
        return None;
    }
    let mut wins = vec![];
    for _ in 0..n {
        let id = u32::from_be_bytes(r.take()?);
        let [kind, radius] = r.take()?;
        let kind = [Kind::Main, Kind::Menu, Kind::Dialog, Kind::List, Kind::Tip, Kind::Other].get(usize::from(kind)).copied()?;
        let [x, y, w, h] = [r.take()?, r.take()?, r.take()?, r.take()?].map(i32::from_be_bytes);
        if ![x, y].iter().all(|v| (-32768..=32768).contains(v)) || ![w, h].iter().all(|v| (1..=16384).contains(v)) {
            return None;
        }
        wins.push(Win { id, kind, radius, at: Area::new(x, y, x + w, y + h) });
    }
    Some((FrameInfo { epoch, frame, canvas, wins }, key == 1, r.0))
}

pub fn text(s: &str) -> String {
    let mut o = String::from("\"");
    for c in s.chars() {
        match c {
            '"' | '\\' => o.extend(['\\', c]),
            c if c.is_control() || matches!(c, '\u{2028}' | '\u{2029}') => {
                let _ = write!(o, "\\u{:04x}", c as u32);
            }
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commands() {
        assert_eq!(parse("attach 1234\r"), Some(Cmd::Attach(1234)));
        assert_eq!(parse("size 3 1200 800"), Some(Cmd::Size { n: 3, w: 1200, h: 800 }));
        assert_eq!((parse("key"), parse("go 2"), parse("stop"), parse("restore")), (Some(Cmd::Key), Some(Cmd::Go(2)), Some(Cmd::Stop), Some(Cmd::Restore)));
        for bad in [
            "",
            " ",
            "attach",
            "attach 0",
            "attach -5",
            "attach 5 6",
            "attach C:\\a.exe",
            "size 1 2 3",
            "size 1 99999 800",
            "size 1 +800 800",
            "go 99999999999",
            "go 601",
            "key 1",
            "run calc.exe",
        ] {
            assert_eq!(parse(bad), None, "{bad}");
        }
    }

    #[test]
    fn frame_there_and_back() {
        let i = FrameInfo {
            epoch: 2,
            frame: 77,
            canvas: (2560, 1600),
            wins: vec![Win { id: 9, kind: Kind::Menu, radius: 8, at: Area::new(-20, 5, 300, 400) }, Win { id: 1, kind: Kind::Main, radius: 0, at: Area::new(0, 0, 1200, 800) }],
        };
        let b = video(&i, true, &[0, 0, 0, 1, 0x65]);
        assert_eq!(b.len(), 14 + 44 + 5);
        assert_eq!(read_video(&b), Some((i.clone(), true, &[0, 0, 0, 1, 0x65][..])));
        // Обрезанное не читается и не роняет.
        assert!((0..58).all(|n| read_video(&b[..n]).is_none()));
        // Любой испорченный байт заголовка — без паники.
        for at in 0..58 {
            for v in [0, 1, 0x7F, 0x80, 0xFF] {
                let mut c = b.clone();
                c[at] = v;
                let _ = read_video(&c);
            }
        }
        assert!(read_video(&video(&FrameInfo { wins: vec![], ..i }, false, &[])).is_none());
    }

    #[test]
    fn records_and_text() {
        assert_eq!(record(EVENT, b"{}"), [0, 0, 0, 3, 1, b'{', b'}']);
        assert_eq!(text("а\"\\\n\u{0}"), "\"а\\\"\\\\\\u000a\\u0000\"");
    }

    #[test]
    fn kinds() {
        assert_eq!(kind_of("#32770", true, false), Kind::Dialog);
        assert_eq!(kind_of("ComboLBox", false, true), Kind::List);
        assert_eq!(kind_of("TForm1", true, true), Kind::Dialog);
        assert_eq!(kind_of("TForm1", true, false), Kind::Other);
        assert_eq!(kind_of("TPopup", false, true), Kind::Other);
    }
}
