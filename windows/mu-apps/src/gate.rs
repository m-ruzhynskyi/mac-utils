//! Что показывать: прежняя картинка остаётся, пока новое окно или новый размер не нарисованы целиком.
//! Время везде в 100 нс.
use crate::geo::Area;

pub fn near(a: [u8; 3], b: [u8; 3], tol: i32) -> bool {
    (0..3).all(|i| (a[i] as i32 - b[i] as i32).abs() <= tol)
}

pub const GRID_X: usize = 64;
pub const GRID_Y: usize = 40;

/// Точки сетки, на которых сравниваем кадры (с отступом 3 px от края).
pub fn grid(w: i32, h: i32) -> impl Iterator<Item = (i32, i32)> {
    let (iw, ih) = ((w - 7).max(0), (h - 7).max(0));
    (0..GRID_Y as i32).flat_map(move |j| (0..GRID_X as i32).map(move |i| (3 + iw * i / (GRID_X as i32 - 1), 3 + ih * j / (GRID_Y as i32 - 1))))
}

/// Сколько точек сетки попало в чёрные пятна — незакрашенные куски окна, которые Windows отдаёт
/// чистым чёрным. Пятно — сплошной блок от 24 px или чёрный край; буквы и линии не считаются.
pub fn black_area(p: &[[u8; 3]], w: i32, h: i32) -> usize {
    if p.len() != GRID_X * GRID_Y {
        return 0;
    }
    let b: Vec<bool> = p.iter().map(|c| near(*c, [0, 0, 0], 2)).collect();
    let cells = |size: i32, n: usize| ((24 * (n - 1)).div_ceil((size - 7).max(1) as usize) + 1).max(3);
    let (kx, ky) = (cells(w, GRID_X), cells(h, GRID_Y));
    let mut hit = vec![false; b.len()];
    if kx <= GRID_X && ky <= GRID_Y {
        for y in 0..=GRID_Y - ky {
            for x in 0..=GRID_X - kx {
                if (y..y + ky).all(|j| (x..x + kx).all(|i| b[j * GRID_X + i])) {
                    (y..y + ky).for_each(|j| hit[j * GRID_X + x..j * GRID_X + x + kx].fill(true));
                }
            }
        }
    }
    // Узкая новая полоса справа или снизу: подряд идущие чёрные точки на самом краю.
    let right: Vec<usize> = (0..GRID_Y).map(|y| y * GRID_X + GRID_X - 1).collect();
    let bottom: Vec<usize> = (0..GRID_X).map(|x| (GRID_Y - 1) * GRID_X + x).collect();
    for (line, k) in [(right, ky.max(4)), (bottom, kx.max(4))] {
        for run in line.windows(k.min(line.len())).filter(|r| r.iter().all(|&i| b[i])) {
            run.iter().for_each(|&i| hit[i] = true);
        }
    }
    let n = hit.iter().filter(|x| **x).count();
    // Маленькое окно почти целиком чёрное — блоки там не помещаются.
    let all = b.iter().filter(|x| **x).count();
    if all * 10 > p.len() * 3 {
        n.max(all)
    } else {
        n
    }
}

/// Сколько самое большее держать прежнюю картинку: по-настоящему чёрное окно тоже надо показать. Всё в 100 нс.
pub const HOLD: i64 = 5_000_000;
/// Сколько после показа ещё проверять кадры.
const WATCH: i64 = 10_000_000;
/// Новый размер дорисован: столько не приходило новых кадров.
const CALM: i64 = 500_000;
/// Программа рисует без остановки (или окно всё ещё тянут): целый кадр показываем не позже.
const TURN: i64 = 2_000_000;

/// Смена размера на ходу.
#[derive(Debug, Clone, Copy)]
struct Turn {
    first: i64,
    /// Последнее изменение размера.
    from: i64,
    /// Последний кадр нужного размера.
    last: Option<i64>,
    bad: bool,
}
#[derive(Debug, PartialEq, Clone, Copy)]
pub enum Tick {
    Nothing,
    /// Показать придержанный кадр.
    Show,
    /// Кадра нового размера так и нет: прежняя картинка на новом месте.
    Move,
}

/// Решает, какой кадр окна показывать и где.
#[derive(Default, Debug)]
pub struct Gate {
    shown: Option<i64>,
    held: Option<i64>,
    turn: Option<Turn>,
    rect: Area,
    shown_rect: Area,
    shown_size: (i32, i32),
    /// Чёрное, которое и раньше было частью картинки.
    shown_black: usize,
    next: ((i32, i32), usize),
    /// Сколько придерживали новое окно, 100 нс.
    pub waited: i64,
    /// Окно или размер показали, не дождавшись целой картинки.
    pub forced: u32,
    pub turns: u32,
    /// Самая долгая смена размера: от изменения до показа.
    pub worst_turn: i64,
}
impl Gate {
    /// Где окно сейчас; звать перед кадрами.
    pub fn at(&mut self, now: i64, r: Area) {
        let resized = self.shown.is_some() && (r.w(), r.h()) != (self.rect.w(), self.rect.h());
        self.rect = r;
        if resized {
            self.start(now);
        }
    }
    fn start(&mut self, now: i64) {
        let first = self.turn.map_or(now, |t| t.first);
        self.turn = Some(Turn { first, from: now, last: None, bad: false });
    }
    /// Куда рисовать то, что показываем: прежний кадр остаётся на прежнем месте.
    pub fn place(&self) -> Area {
        if self.turn.is_some() {
            self.shown_rect
        } else {
            self.rect
        }
    }
    /// Нужно ли искать в кадре чёрные места.
    pub fn check(&self, now: i64, size: (i32, i32)) -> bool {
        self.turn.is_some() || size != self.shown_size || self.shown.is_none_or(|t| now - t < WATCH)
    }
    /// Пришёл кадр; true — его можно показывать.
    pub fn frame(&mut self, now: i64, size: (i32, i32), black: usize) -> bool {
        self.next = (size, black);
        if self.shown.is_some() && size != self.shown_size && self.turn.is_none() {
            self.start(now);
        }
        let bad = black > self.shown_black + self.shown_black / 4;
        if let Some(t) = &mut self.turn {
            let want = (self.rect.w() + self.shown_size.0 - self.shown_rect.w(), self.rect.h() + self.shown_size.1 - self.shown_rect.h());
            let fits = (size.0 - want.0).abs() <= 2 && (size.1 - want.1).abs() <= 2;
            // Поля окна могли измениться вместе с размером, например при разворачивании.
            let other = size != self.shown_size && now - t.from >= 1_500_000;
            t.last = (fits || other).then_some(now);
            t.bad = bad;
            return self.tick(now) == Tick::Show;
        }
        if bad && now - *self.held.get_or_insert(now) < HOLD {
            return false;
        }
        self.publish(now, bad);
        true
    }
    /// Звать постоянно, даже без новых кадров.
    pub fn tick(&mut self, now: i64) -> Tick {
        if let Some(t) = self.turn {
            let whole = t.last.is_some_and(|l| !t.bad && (now - l >= CALM || now - t.first >= TURN));
            let late = now - t.from >= HOLD;
            if whole || late && t.last.is_some() {
                self.turns += 1;
                self.worst_turn = self.worst_turn.max(now - t.first);
                self.publish(now, !whole);
                return Tick::Show;
            }
            if late {
                self.turn = None;
                self.shown_rect = self.rect;
                return Tick::Move;
            }
        } else if self.held.is_some_and(|t| now - t >= HOLD) {
            self.publish(now, true);
            return Tick::Show;
        }
        Tick::Nothing
    }
    fn publish(&mut self, now: i64, forced: bool) {
        self.waited += self.held.take().map_or(0, |t| now - t);
        self.forced += forced as u32;
        if self.shown.is_none() || self.turn.take().is_some() {
            self.shown = Some(now);
        }
        self.shown_rect = self.rect;
        (self.shown_size, self.shown_black) = self.next;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Картинка BGRA без отступов в строках.
    #[derive(Clone)]
    struct Img {
        w: i32,
        h: i32,
        px: Vec<u8>,
    }
    impl Img {
        fn at(&self, x: i32, y: i32) -> Option<[u8; 3]> {
            if x < 0 || y < 0 || x >= self.w || y >= self.h {
                return None;
            }
            let i = ((y as usize) * (self.w as usize) + x as usize) * 4;
            self.px.get(i..i + 3).map(|p| [p[0], p[1], p[2]])
        }
    }
    fn pic(f: impl Fn(usize, usize) -> bool) -> Vec<[u8; 3]> {
        (0..GRID_Y).flat_map(|y| (0..GRID_X).map(move |x| (x, y))).map(|(x, y)| if f(x, y) { [0; 3] } else { [240; 3] }).collect()
    }

    #[test]
    fn black_spots() {
        let big = |f: &dyn Fn(usize, usize) -> bool| black_area(&pic(f), 2417, 1530);
        assert_eq!(big(&|_, _| true), GRID_X * GRID_Y);
        assert!(big(&|_, y| y > 5) > 0 && big(&|_, y| y >= 35) > 0);
        // Маленький незакрашенный кусок и узкие новые полосы.
        assert_eq!(big(&|x, y| (30..34).contains(&x) && (10..14).contains(&y)), 16);
        assert!(big(&|x, _| x == 63) > 0 && big(&|x, y| y == 39 && x > 40) > 0);
        // Текст, рамка таблицы, левая граница.
        assert_eq!(big(&|x, y| (x * 7 + y * 3) % 8 == 0), 0);
        assert_eq!(big(&|x, y| x == 20 || y == 7), 0);
        assert_eq!(big(&|_, _| false), 0);
        // Подсказка 150×21: чёрные буквы — не пятно, целиком чёрная — пятно.
        assert_eq!(black_area(&pic(|x, y| x % 6 == 0 && y % 9 < 5), 150, 21), 0);
        assert!(black_area(&pic(|_, _| true), 150, 21) > 0);
    }

    #[test]
    fn gate_new_window() {
        let r = Area { l: 0, t: 0, r: 100, b: 50 };
        let z = (100, 50);
        // Чёрный, чёрный, нарисованный: на экран попадает только третий.
        let mut g = Gate::default();
        g.at(0, r);
        assert_eq!([(0, 9), (200_000, 9), (500_000, 0)].map(|(t, b)| g.frame(t, z, b)), [false, false, true]);
        assert_eq!((g.waited, g.forced), (500_000, 0));
        assert!(!g.frame(1_000_000, z, 9) && g.tick(1_100_000) == Tick::Nothing && g.frame(1_200_000, z, 0));
        assert!(g.check(5_000_000, z) && !g.check(20_000_000, z) && g.check(20_000_000, (101, 50)));
        // По-настоящему чёрное окно показываем через полсекунды.
        let mut g = Gate::default();
        g.at(0, r);
        assert!(!g.frame(0, z, 9) && g.tick(HOLD - 1) == Tick::Nothing && g.tick(HOLD) == Tick::Show && g.forced == 1);
        let mut g = Gate::default();
        g.at(0, r);
        assert!(g.frame(0, z, 0));
    }

    /// Окно на холсте 640×416. Программа рисует новый размер по частям, как в video-2: сначала почти всё
    /// чёрное, потом куски старой картинки, потом целиком.
    struct Sim {
        out: Vec<Img>,
        /// Ширина показанного окна на каждом шаге.
        widths: Vec<i32>,
        worst: i64,
        forced: u32,
    }
    const BLUE: [u8; 3] = [96, 72, 40];
    fn window(w: i32, h: i32, done: f64, old: (i32, i32)) -> Img {
        let mut px = Vec::with_capacity((w * h * 4) as usize);
        for y in 0..h {
            for x in 0..w {
                let own = |w: i32| {
                    if y < 18 {
                        [200, 120, 40]
                    } else if x % 60 < 2 || y % 20 < 1 {
                        [90, 90, 90]
                    } else if x > w - 30 {
                        [180, 220, 180]
                    } else {
                        [245, 245, 245]
                    }
                };
                let c = if y as f64 >= h as f64 * (1.0 - done) || done >= 1.0 {
                    own(w)
                } else if done > 0.3 && x < old.0 / 2 && y < old.1 / 2 {
                    own(old.0)
                } else {
                    [0, 0, 0]
                };
                px.extend([c[0], c[1], c[2], 255]);
            }
        }
        Img { w, h, px }
    }
    fn sample(i: &Img) -> Vec<[u8; 3]> {
        grid(i.w, i.h).map(|(x, y)| i.at(x, y).unwrap_or_default()).collect()
    }
    /// `steps`: (когда менять размер, новый размер), мс. Кадр каждые 16 мс, дорисовка за `paint` мс.
    fn play(steps: &[(i64, Area)], paint: i64, guard: bool) -> Sim {
        let mut g = Gate::default();
        let mut rect = steps[0].1;
        let (mut old, mut since) = ((rect.w(), rect.h()), -10_000);
        let (mut tex, mut next): (Option<Img>, Option<Img>) = (None, None);
        let mut s = Sim { out: vec![], widths: vec![], worst: 0, forced: 0 };
        let mut drawn = false;
        for n in 0..90i64 {
            let t = n * 16;
            for (at, r) in &steps[1..] {
                if *at <= t && *at > t - 16 {
                    (old, since, drawn) = ((rect.w(), rect.h()), t, false);
                    rect = *r;
                }
            }
            let now = t * 10_000;
            g.at(now, rect);
            if g.tick(now) == Tick::Show && guard {
                std::mem::swap(&mut tex, &mut next);
            }
            // Кадр нового размера приходит на шаг позже самого размера; дорисованное окно кадров не шлёт.
            if t - since >= 16 && !drawn {
                let done = ((t - since - 16) as f64 / paint as f64).min(1.0);
                drawn = done >= 1.0;
                let i = window(rect.w(), rect.h(), done, old);
                let black = if g.check(now, (i.w, i.h)) { black_area(&sample(&i), i.w, i.h) } else { 0 };
                let show = g.frame(now, (i.w, i.h), black);
                if guard {
                    next = Some(i);
                    if show {
                        std::mem::swap(&mut tex, &mut next);
                    }
                } else {
                    tex = Some(i);
                }
            }
            let mut c = Img { w: 640, h: 416, px: BLUE.iter().chain(&[255]).copied().cycle().take(640 * 416 * 4).collect() };
            if let Some(i) = &tex {
                let p = if guard { g.place() } else { rect };
                for y in 0..i.h.min(416 - p.t) {
                    let (a, b) = (((y + p.t) * 640 + p.l) as usize * 4, (y * i.w) as usize * 4);
                    let n = i.w.min(640 - p.l) as usize * 4;
                    c.px[a..a + n].copy_from_slice(&i.px[b..b + n]);
                }
                s.widths.push(i.w);
            }
            s.out.push(c);
        }
        (s.worst, s.forced) = (g.worst_turn, g.forced);
        s
    }
    fn rc(l: i32, t: i32, w: i32, h: i32) -> Area {
        Area { l, t, r: l + w, b: t + h }
    }
    fn black_frames(s: &Sim) -> usize {
        s.out.iter().filter(|i| i.px.as_chunks::<4>().0.iter().filter(|p| p[..3] == [0, 0, 0]).count() > 200).count()
    }

    #[test]
    fn enlarging_keeps_old_picture() {
        let grow = [(0, rc(40, 30, 260, 160)), (400, rc(10, 10, 600, 390))];
        // Без защиты вспышка есть — проверка ловит именно её.
        assert!(black_frames(&play(&grow, 80, false)) >= 4);
        let s = play(&grow, 80, true);
        assert_eq!((black_frames(&s), s.forced), (0, 0));
        // Сначала прежний кадр на прежнем месте, потом сразу целый новый; промежуточных нет.
        let at = s.widths.iter().position(|w| *w == 600).unwrap();
        assert!(s.widths[..at].iter().all(|w| *w == 260) && s.widths[at..].iter().all(|w| *w == 600));
        let before = window(260, 160, 1.0, (0, 0));
        assert!(s.out[at - 1].at(40, 30) == before.at(0, 0) && s.out[at - 1].at(15, 15) == Some(BLUE));
        let full = window(600, 390, 1.0, (0, 0));
        assert!((0..390).step_by(7).all(|y| (0..600).step_by(7).all(|x| s.out[at].at(10 + x, 10 + y) == full.at(x, y))));
        assert!(s.worst <= 2_000_000, "{}", s.worst);
    }

    #[test]
    fn other_resizes() {
        // Уменьшение, туда и обратно, долгое перетаскивание, просто перенос.
        let shrink = [(0, rc(10, 10, 600, 390)), (400, rc(10, 10, 260, 160))];
        let back = [(0, rc(10, 10, 300, 200)), (400, rc(10, 10, 600, 390)), (448, rc(10, 10, 300, 200))];
        let drag: Vec<_> = (0..20).map(|i| (400 * (i > 0) as i64 + i * 32, rc(10, 10, 300 + i as i32 * 15, 200 + i as i32 * 9))).collect();
        for (steps, w) in [(&shrink[..], 260), (&back[..], 300), (&drag[..], 585)] {
            let s = play(steps, 48, true);
            assert_eq!((black_frames(&s), s.forced, *s.widths.last().unwrap()), (0, 0, w));
        }
        let s = play(&[(0, rc(10, 10, 300, 200)), (400, rc(200, 90, 300, 200))], 48, true);
        assert_eq!((s.worst, s.out[27].at(12, 12)), (0, Some(BLUE)));
        // Программа рисует дольше полсекунды: ждём сколько можно, потом показываем и считаем это.
        assert_eq!(play(&[(0, rc(40, 30, 260, 160)), (400, rc(10, 10, 600, 390))], 900, true).forced, 1);
    }

    #[test]
    fn size_without_frames() {
        // Размер изменился, а кадра нет: место обновляем через полсекунды.
        let mut g = Gate::default();
        g.at(0, rc(0, 0, 100, 50));
        assert!(g.frame(0, (100, 50), 0));
        g.at(100, rc(5, 5, 200, 90));
        assert_eq!(g.place(), rc(0, 0, 100, 50));
        assert_eq!((g.tick(HOLD), g.tick(HOLD + 100), g.place()), (Tick::Nothing, Tick::Move, rc(5, 5, 200, 90)));
    }
}
