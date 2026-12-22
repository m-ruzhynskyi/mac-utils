//! Прямоугольники и углы окон. Физические пиксели экрана.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct Area {
    pub l: i32,
    pub t: i32,
    pub r: i32,
    pub b: i32,
}
impl Area {
    pub const fn new(l: i32, t: i32, r: i32, b: i32) -> Self {
        Self { l, t, r, b }
    }
    pub fn moved(&self, x: i32, y: i32) -> Self {
        Self::new(self.l + x, self.t + y, self.r + x, self.b + y)
    }
    pub fn w(&self) -> i32 {
        self.r - self.l
    }
    pub fn h(&self) -> i32 {
        self.b - self.t
    }
    pub fn cut(&self, o: &Area) -> Area {
        Area { l: self.l.max(o.l), t: self.t.max(o.t), r: self.r.min(o.r), b: self.b.min(o.b) }
    }
    pub fn empty(&self) -> bool {
        self.w() <= 0 || self.h() <= 0
    }
    pub fn inside(&self, o: &Area) -> bool {
        self.l >= o.l && self.t >= o.t && self.r <= o.r && self.b <= o.b
    }
}

/// Радиус скругления по первой строке картинки: сколько её точек слева прозрачны.
/// `alpha` — прозрачность первых точек строки, `middle` — точки посередине верхнего края.
pub fn corner_radius(alpha: &[u8], middle: u8) -> i32 {
    let n = alpha.iter().take_while(|a| **a == 0).count();
    if n == 0 || n == alpha.len() || middle == 0 {
        return 0;
    }
    (n as f64 + (n as f64).sqrt() + 0.7).round() as i32
}

/// Куски окна без скруглённых углов, относительно его левого верхнего угла: под углом должна
/// остаться картинка нижнего окна, а не чёрный треугольник.
pub fn rounded_parts(w: i32, h: i32, radius: i32) -> Vec<Area> {
    let r = radius.clamp(0, w.min(h) / 2);
    let mut v = vec![Area::new(0, r, w, h - r)];
    for y in 0..r {
        let d = f64::from(r) - f64::from(y) - 0.5;
        let x = (f64::from(r) - (f64::from(r * r) - d * d).max(0.0).sqrt()).round() as i32;
        v.push(Area::new(x, y, w - x, y + 1));
        v.push(Area::new(x, h - 1 - y, w - x, h - y));
    }
    v.retain(|p| !p.empty());
    v
}

/// Возьмёт ли H.264 такую картинку: сторона до 4096, всего до 36 864 блоков 16×16 (4096×2304 или 2160×3840).
pub fn canvas_ok(w: i32, h: i32) -> bool {
    let side = |v: i32| (16..=4096).contains(&v) && v & 1 == 0;
    side(w) && side(h) && ((w + 15) / 16) * ((h + 15) / 16) <= 36_864
}
/// Холст: экран программы, стороны чётные. None — экран больше предела; обрезать его нельзя,
/// окно за обрезанным краем пропало бы молча.
pub fn canvas_of(monitor: Area) -> Option<Area> {
    let c = Area { r: monitor.l + (monitor.w() & !1), b: monitor.t + (monitor.h() & !1), ..monitor };
    canvas_ok(c.w(), c.h()).then_some(c)
}

/// Куда поставить окно, чтобы его видимая часть стала `w`×`h` и целиком осталась на экране.
/// `frame` — видимые границы, `outer` — границы вместе с прозрачными полями.
pub fn place_window(frame: Area, outer: Area, work: Area, w: i32, h: i32) -> Area {
    let (w, h) = (w.clamp(1, work.w().max(1)), h.clamp(1, work.h().max(1)));
    let x = frame.l.min(work.r - w).max(work.l);
    let y = frame.t.min(work.b - h).max(work.t);
    Area::new(x - (frame.l - outer.l), y - (frame.t - outer.t), x + w + (outer.r - frame.r), y + h + (outer.b - frame.b))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn window_stays_on_screen() {
        let work = Area::new(0, 0, 1920, 1040);
        let frame = Area::new(1000, 500, 1800, 1000);
        let outer = Area::new(993, 500, 1807, 1007);
        // Не влезает справа и снизу — сдвигается, поля сохраняются.
        assert_eq!(place_window(frame, outer, work, 1200, 900), Area::new(713, 140, 1927, 1047));
        // Больше экрана — размер экрана.
        assert_eq!(place_window(frame, outer, work, 5000, 5000), Area::new(-7, 0, 1927, 1047));
        // Второй экран левее главного.
        let left = Area::new(-1280, 0, 0, 1000);
        assert_eq!(place_window(Area::new(-1200, 10, -800, 400), Area::new(-1200, 10, -800, 400), left, 600, 500), Area::new(-1200, 10, -600, 510));
    }

    #[test]
    fn canvas_is_even_and_limited() {
        assert_eq!(canvas_of(Area::new(-1367, 0, 0, 767)), Some(Area::new(-1367, 0, -1, 766)));
        let fits = |w, h| canvas_of(Area::new(0, 0, w, h)).is_some();
        assert!(fits(4096, 2304) && fits(3840, 2160) && fits(2160, 3840) && fits(1920, 1080));
        assert!(!fits(5120, 1440) && !fits(5120, 2880) && !fits(4096, 2306) && !fits(8, 600));
    }

    #[test]
    fn corners() {
        assert_eq!(corner_radius(&[0, 0, 0, 0, 0, 90, 255, 255], 255), 8);
        assert_eq!(corner_radius(&[255; 8], 255), 0);
        // Прозрачность нигде не заполнена: углы ни при чём.
        assert_eq!(corner_radius(&[0; 8], 0), 0);
        assert_eq!(rounded_parts(100, 50, 0), vec![Area::new(0, 0, 100, 50)]);
        let p = rounded_parts(100, 50, 8);
        let has = |x: i32, y: i32| p.iter().any(|r| x >= r.l && x < r.r && y >= r.t && y < r.b);
        assert!(!has(0, 0) && !has(99, 49) && !has(0, 49) && !has(1, 1));
        assert!(has(8, 0) && has(50, 0) && has(0, 8) && has(99, 25) && has(3, 3));
        // Куски не накладываются и ничего лишнего не выкидывают.
        let area: i32 = p.iter().map(|r| r.w() * r.h()).sum();
        assert!((4900..5000).contains(&area), "{area}");
    }
}
