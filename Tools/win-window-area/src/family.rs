//! Які вікна програми показати: активне з його меню й діалогами або всі разом. Без WinAPI, тестується будь-де.

use crate::area::Rect;

/// Видиме верхнє вікно. Списки вікон — завжди згори вниз.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Window {
    pub id: isize,
    pub pid: u32,
    pub title: String,
    pub rect: Rect,
    /// Вікно-власник; 0 — немає.
    pub owner: isize,
    /// Має свою кнопку на панелі задач: самостійне вікно, а не меню, діалог чи панель при ньому.
    pub button: bool,
    pub minimized: bool,
}

/// Вікна без заголовка, менші за це, — підказки й службові.
const MIN_UNTITLED: i32 = 100;

fn big(w: &Window) -> bool {
    w.rect.width() >= MIN_UNTITLED && w.rect.height() >= MIN_UNTITLED
}

/// Самостійні вікна програми. Немає жодного з кнопкою й заголовком — беремо те, що схоже на вікно.
pub fn main_windows(windows: &[Window]) -> Vec<&Window> {
    let tests: [fn(&Window) -> bool; 3] = [
        |w| w.button && !w.title.trim().is_empty() && (w.minimized || big(w)),
        |w| w.button && big(w),
        |w| !w.title.trim().is_empty() || big(w),
    ];
    tests
        .iter()
        .map(|t| windows.iter().filter(|w| t(w)).collect::<Vec<_>>())
        .find(|v| !v.is_empty())
        .unwrap_or_default()
}

/// Самостійне вікно, до якого належить `index`: воно саме, його власник, а без видимого власника — найближче під ним.
fn main_of(windows: &[Window], mains: &[&Window], index: usize) -> Option<isize> {
    let is_main = |id: isize| mains.iter().any(|m| m.id == id);
    let mut current = windows.get(index)?;
    for _ in 0..windows.len() {
        if is_main(current.id) {
            return Some(current.id);
        }
        match windows.iter().find(|w| w.id == current.owner) {
            Some(owner) => current = owner,
            None => break,
        }
    }
    windows.iter().skip(index + 1).find(|w| !w.minimized && is_main(w.id)).map(|w| w.id)
}

/// Активне вікно програми й прямокутники, які показати. `foreground` — вікно з фокусом у системі (може бути чужим: тоді
/// береться верхнє вікно програми, тобто останнє активне). `all` — усі видимі вікна програми. Усе згорнуто — `None`.
pub fn pick(windows: &[Window], foreground: isize, all: bool) -> Option<(&Window, Vec<Rect>)> {
    let mains = main_windows(windows);
    let shown = |id: isize| windows.iter().find(|w| w.id == id && !w.minimized);
    let focused = windows.iter().position(|w| w.id == foreground);
    let main = focused
        .into_iter()
        .chain(0..windows.len())
        .filter(|i| windows.get(*i).is_some_and(|w| !w.minimized))
        .find_map(|i| main_of(windows, &mains, i).and_then(shown))?;
    let rects = windows
        .iter()
        .enumerate()
        .filter(|(i, w)| !w.minimized && (all || main_of(windows, &mains, *i) == Some(main.id)))
        .map(|(_, w)| w.rect)
        .collect();
    Some((main, rects))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn win(id: isize, title: &str, x: i32) -> Window {
        Window {
            id,
            pid: 1,
            title: title.into(),
            rect: Rect::new(x, 0, x + 500, 400),
            button: true,
            ..Default::default()
        }
    }

    fn attached(id: isize, title: &str, x: i32, owner: isize) -> Window {
        Window {
            owner,
            button: false,
            ..win(id, title, x)
        }
    }

    fn picked(windows: &[Window], foreground: isize, all: bool) -> Option<(isize, Vec<i32>)> {
        pick(windows, foreground, all).map(|(m, r)| (m.id, r.iter().map(|r| r.left).collect()))
    }

    #[test]
    fn many_windows_take_the_active_one() {
        let list = [win(1, "Журнал А", 0), win(2, "Журнал Б", 1000), win(3, "Довідник", 2000)];
        assert_eq!(picked(&list, 2, false), Some((2, vec![1000])), "вікно з фокусом");
        assert_eq!(picked(&list, 99, false), Some((1, vec![0])), "фокус у чужому — верхнє вікно програми");
        assert_eq!(picked(&list, 2, true), Some((2, vec![0, 1000, 2000])), "усі вікна");
    }

    #[test]
    fn minimized_are_skipped() {
        let hidden = |w: Window| Window { minimized: true, ..w };
        let list = [hidden(win(1, "А", 0)), win(2, "Б", 1000)];
        assert_eq!(picked(&list, 1, false), Some((2, vec![1000])));
        assert_eq!(picked(&list, 0, true), Some((2, vec![1000])));
        assert_eq!(picked(&[hidden(win(1, "А", 0))], 1, false), None);
        assert_eq!(picked(&[], 0, true), None);
    }

    #[test]
    fn dialog_and_menu_go_with_their_window() {
        // Меню без власника — над активним вікном; діалог — у власника, навіть якщо над іншим вікном.
        let list = [attached(10, "", 50, 0), win(1, "А", 0), attached(11, "Друк", 1100, 2), win(2, "Б", 1000)];
        assert_eq!(picked(&list, 1, false), Some((1, vec![50, 0])));
        assert_eq!(picked(&list, 11, false), Some((2, vec![1100, 1000])), "фокус у діалозі — його вікно");
    }

    #[test]
    fn dialog_of_a_hidden_owner_goes_with_the_window_below() {
        let list = [attached(11, "Друк", 100, 777), win(1, "А", 0), win(2, "Б", 1000)];
        assert_eq!(picked(&list, 11, false), Some((1, vec![100, 0])));
    }

    #[test]
    fn windows_owned_by_the_main_one_stay_separate() {
        // Головне вікно володіє журналами, але в кожного своя кнопка на панелі задач.
        let journal = |id, x| Window {
            owner: 1,
            ..win(id, "Журнал", x)
        };
        let list = [journal(2, 1000), journal(3, 2000), win(1, "Головне", 0)];
        assert_eq!(picked(&list, 3, false), Some((3, vec![2000])));
        assert_eq!(picked(&list, 1, false), Some((1, vec![0])));
    }

    #[test]
    fn untitled_program_is_still_found() {
        let tip = Window {
            rect: Rect::new(0, 0, 60, 20),
            ..win(1, "", 0)
        };
        let list = [tip, win(2, "", 1000)];
        assert_eq!(picked(&list, 0, false).map(|p| p.0), Some(2));
        assert_eq!(main_windows(&list).len(), 1);
    }

    #[test]
    fn owner_loop_does_not_hang() {
        let list = [attached(1, "", 0, 2), attached(2, "", 0, 1), win(3, "А", 1000)];
        assert_eq!(picked(&list, 1, false).map(|p| p.0), Some(3));
    }
}
