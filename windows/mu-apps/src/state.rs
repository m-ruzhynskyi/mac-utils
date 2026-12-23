//! Что с программой и чем закончилась просьба о размере. Время в 100 нс.

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub enum State {
    /// Процесс есть, окна ещё (или уже) нет.
    #[default]
    Starting,
    Ready,
    Minimized,
    Hung,
    Closed,
}
impl State {
    pub fn name(self) -> &'static str {
        match self {
            State::Starting => "starting",
            State::Ready => "ready",
            State::Minimized => "minimized",
            State::Hung => "hung",
            State::Closed => "closed",
        }
    }
}

/// Что видно прямо сейчас.
#[derive(Clone, Copy, Debug, Default)]
pub struct Seen {
    pub process: bool,
    pub window: bool,
    pub minimized: bool,
    pub hung: bool,
}

/// Одно окно сменилось другим (вход → главное): столько времени это не считается пропажей.
const SWAP: i64 = 15_000_000;

#[derive(Default)]
pub struct Watch {
    state: State,
    told: bool,
    lost: Option<i64>,
}
impl Watch {
    /// Some — состояние изменилось, о нём надо сказать.
    pub fn see(&mut self, now: i64, s: Seen) -> Option<State> {
        let next = if !s.process {
            State::Closed
        } else if !s.window {
            if self.told && self.state != State::Starting && now - *self.lost.get_or_insert(now) < SWAP {
                return None;
            }
            State::Starting
        } else if s.hung {
            State::Hung
        } else if s.minimized {
            State::Minimized
        } else {
            State::Ready
        };
        if s.window {
            self.lost = None;
        }
        let new = !self.told || next != self.state;
        (self.state, self.told) = (next, true);
        new.then_some(next)
    }
    pub fn state(&self) -> State {
        self.state
    }
}

/// Программа меняет размер не сразу и не всегда на тот, что просили. Отвечаем тем, что вышло.
#[derive(Default)]
pub struct Sizing {
    ask: Option<(u32, i64)>,
    last: (i32, i32),
    since: i64,
}
/// Размер не менялся столько — он окончательный.
const STILL: i64 = 1_000_000;
/// Программа размер не меняет вовсе: столько ждём хоть какого-то ответа.
const PATIENCE: i64 = 5_000_000;

impl Sizing {
    pub fn asked(&mut self, now: i64, n: u32) {
        self.ask = Some((n, now));
        self.since = now;
    }
    /// Звать постоянно; Some((номер просьбы, ширина, высота)) — ответ готов.
    /// Смена размера самим человеком на ПК приходит с номером 0.
    pub fn see(&mut self, now: i64, size: (i32, i32)) -> Option<(u32, i32, i32)> {
        if size != self.last {
            let first = self.last == (0, 0);
            (self.last, self.since) = (size, now);
            if self.ask.is_none() {
                self.ask = Some((0, if first { now - PATIENCE } else { now }));
            }
            // Размер сдвинулся: дальше ждём только тишины.
            if let Some(a) = &mut self.ask {
                a.1 = a.1.min(now - PATIENCE);
            }
        }
        let (n, at) = self.ask?;
        if now - self.since >= STILL && now - at >= PATIENCE {
            self.ask = None;
            return Some((n, size.0, size.1));
        }
        None
    }
}

/// Когда пересжать ту же картинку: после остановки движения мелкий текст становится чётче.
#[derive(Default)]
pub struct Polish {
    changed: i64,
    done: usize,
}
const POLISH: [i64; 3] = [800_000, 2_500_000, 6_000_000];
impl Polish {
    pub fn changed(&mut self, now: i64) {
        (self.changed, self.done) = (now, 0);
    }
    pub fn due(&mut self, now: i64) -> bool {
        let yes = self.changed > 0 && POLISH.get(self.done).is_some_and(|d| now - self.changed >= *d);
        self.done += usize::from(yes);
        yes
    }
}

/// Кадр ждут, а кодировщик его не берёт: события от видеокарты могли прекратиться совсем.
#[derive(Default)]
pub struct Stall(Option<i64>);
impl Stall {
    /// true — ждём уже три секунды подряд, пора заводить кодировщик заново.
    pub fn see(&mut self, now: i64, waiting: bool) -> bool {
        if !waiting {
            self.0 = None;
            return false;
        }
        let hung = now - *self.0.get_or_insert(now) >= 30_000_000;
        if hung {
            self.0 = None;
        }
        hung
    }
}

/// Сколько раз подряд съёмку заводили заново. Минута без сбоев — счёт с начала.
#[derive(Default)]
pub struct Resets {
    n: u32,
    last: i64,
}
impl Resets {
    /// Ещё один сбой; false — чинить бесполезно.
    pub fn again(&mut self, now: i64) -> bool {
        if now - self.last > 600_000_000 {
            self.n = 0;
        }
        (self.n, self.last) = (self.n + 1, now);
        self.n <= 5
    }
    /// Видеокарта подводит раз за разом: дальше сжимаем процессором.
    pub fn no_hardware(&self) -> bool {
        self.n >= 3
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const MS: i64 = 10_000;
    fn up() -> Seen {
        Seen { process: true, window: true, ..Default::default() }
    }

    #[test]
    fn life() {
        let mut w = Watch::default();
        let gone = Seen { window: false, ..up() };
        assert_eq!(w.see(0, gone), Some(State::Starting));
        assert_eq!(w.see(1, gone), None);
        assert_eq!(w.see(2, up()), Some(State::Ready));
        assert_eq!(w.see(3, Seen { minimized: true, ..up() }), Some(State::Minimized));
        // Зависшая важнее свёрнутой.
        assert_eq!(w.see(4, Seen { minimized: true, hung: true, ..up() }), Some(State::Hung));
        assert_eq!(w.see(5, up()), Some(State::Ready));
        assert_eq!(w.see(6, Seen::default()), Some(State::Closed));
    }

    #[test]
    fn login_window_replaced_by_main() {
        let mut w = Watch::default();
        w.see(0, up());
        let gone = Seen { window: false, ..up() };
        assert_eq!(w.see(100, gone), None);
        assert_eq!(w.see(500 * MS, gone), None);
        assert_eq!(w.see(600 * MS, up()), None);
        // Окно пропало надолго.
        assert_eq!(w.see(1000 * MS, gone), None);
        assert_eq!(w.see(2600 * MS, gone), Some(State::Starting));
        assert_eq!(w.see(2700 * MS, up()), Some(State::Ready));
    }

    #[test]
    fn size_answers() {
        let mut s = Sizing::default();
        // Первый размер сообщаем без просьбы.
        assert_eq!(s.see(0, (800, 600)), None);
        assert_eq!(s.see(100 * MS, (800, 600)), Some((0, 800, 600)));
        assert_eq!(s.see(200 * MS, (800, 600)), None);
        // Программа согласилась на другое, в два шага.
        s.asked(300 * MS, 7);
        assert_eq!(s.see(350 * MS, (1000, 600)), None);
        assert_eq!(s.see(400 * MS, (1000, 700)), None);
        assert_eq!(s.see(499 * MS, (1000, 700)), None);
        assert_eq!(s.see(500 * MS, (1000, 700)), Some((7, 1000, 700)));
        // Отказалась менять размер: ответ всё равно есть.
        s.asked(1000 * MS, 8);
        assert_eq!(s.see(1300 * MS, (1000, 700)), None);
        assert_eq!(s.see(1500 * MS, (1000, 700)), Some((8, 1000, 700)));
        // Человек потянул окно на ПК.
        assert_eq!(s.see(2000 * MS, (900, 700)), None);
        assert_eq!(s.see(2100 * MS, (900, 700)), Some((0, 900, 700)));
    }

    #[test]
    fn polish_three_times_then_quiet() {
        let mut p = Polish::default();
        assert!(!p.due(5_000 * MS));
        p.changed(100 * MS);
        let hits = (0..200).filter(|i| p.due((100 + i * 16) * MS)).count();
        assert_eq!(hits, 3);
        p.changed(9000 * MS);
        assert!(!p.due(9010 * MS) && p.due(9080 * MS));
    }

    #[test]
    fn stall_needs_three_seconds_in_a_row() {
        let mut s = Stall::default();
        assert!(!s.see(0, true) && !s.see(29_000_000, true) && !s.see(29_500_000, false));
        assert!(!s.see(31_000_000, true) && !s.see(60_000_000, true) && s.see(61_000_000, true));
        assert!(!s.see(61_100_000, true));
    }
    #[test]
    fn resets_are_forgiven_after_a_minute() {
        let mut r = Resets::default();
        // Сбой раз в две минуты — сколько угодно.
        for i in 1..50 {
            assert!(r.again(i * 1_200_000_000) && !r.no_hardware());
        }
        let t = 100_000_000_000;
        assert_eq!((0..6).map(|i| r.again(t + i * 10_000_000)).collect::<Vec<_>>(), [true, true, true, true, true, false]);
        assert!(r.no_hardware());
    }
}
