//! Кадры внутри кодировщика: какой ответ к какому кадру относится, номера и потери.
use std::collections::VecDeque;

/// Столько кадров подряд ждём полного, прежде чем признать кодировщик негодным.
const PATIENCE: u32 = 30;
/// Метки времени соседних кадров различаются не меньше чем на 1000.
const SAME: i64 = 500;

pub struct Flow<T> {
    pending: VecDeque<(i64, T)>,
    /// Номер следующего отправленного кадра. Потерянный кадр номера не тратит.
    next: u32,
    /// Опоры у следующих кадров нет: до полного кадра ничего не отправляем.
    broken: bool,
    lost: u32,
    ask: bool,
    in_row: u32,
}
impl<T> Default for Flow<T> {
    fn default() -> Self {
        Self { pending: VecDeque::new(), next: 0, broken: true, lost: 0, ask: false, in_row: 0 }
    }
}
impl<T> Flow<T> {
    pub fn put(&mut self, time: i64, job: T) {
        self.pending.push_back((time, job));
    }
    /// Кодировщик не принял последний кадр.
    pub fn undo(&mut self) {
        self.pending.pop_back();
    }
    pub fn len(&self) -> usize {
        self.pending.len()
    }
    pub fn is_empty(&self) -> bool {
        self.pending.is_empty()
    }
    /// Пришёл ответ с меткой `time`; `key` — полный ли кадр, None — раскодировать его нельзя.
    /// Some — отправлять, с этим номером.
    pub fn out(&mut self, time: Option<i64>, key: Option<bool>) -> Option<(T, u32)> {
        // Кадры, которые кодировщик пропустил, уходят из очереди: иначе места окон достались бы чужой картинке.
        let at = time.and_then(|t| self.pending.iter().position(|p| (p.0 - t).abs() <= SAME)).unwrap_or(0);
        self.lost += at as u32;
        self.pending.drain(..at);
        let job = self.pending.pop_front();
        match (job, key) {
            (Some((_, job)), Some(key)) if key || !self.broken => {
                (self.broken, self.in_row) = (false, 0);
                let n = self.next;
                self.next = self.next.wrapping_add(1);
                Some((job, n))
            }
            (job, _) => {
                self.lost += u32::from(job.is_some());
                (self.broken, self.ask) = (true, true);
                self.in_row += 1;
                None
            }
        }
    }
    /// (сколько разрешений вернуть, нужен ли полный кадр) с прошлого вопроса.
    pub fn settle(&mut self) -> (u32, bool) {
        (std::mem::take(&mut self.lost), std::mem::take(&mut self.ask))
    }
    pub fn hopeless(&self) -> bool {
        self.in_row >= PATIENCE
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_without_holes() {
        let mut f = Flow::default();
        for i in 0..4i64 {
            f.put(i * 1000, i);
        }
        assert_eq!(f.out(Some(0), Some(true)), Some((0, 0)));
        // Второй раскодировать нельзя: номера он не тратит, следующий без опоры не уходит.
        assert_eq!(f.out(Some(1000), None), None);
        assert_eq!(f.out(Some(2000), Some(false)), None);
        assert_eq!(f.settle(), (2, true));
        assert_eq!(f.out(Some(3000), Some(true)), Some((3, 1)));
        assert_eq!((f.settle(), f.is_empty()), ((0, false), true));
    }
    #[test]
    fn skipped_frame_keeps_places_right() {
        let mut f = Flow::default();
        for i in 0..4i64 {
            f.put(i * 1000, i);
        }
        f.out(Some(0), Some(true));
        // Кодировщик пропустил кадр 1: ответ относится к кадру 2, а не к первому в очереди.
        assert_eq!(f.out(Some(2001), Some(false)), Some((2, 1)));
        assert_eq!(f.settle(), (1, false));
        // Метки нет или она чужая — берём по порядку.
        assert_eq!(f.out(None, Some(false)), Some((3, 2)));
        // Ответ без кадра: опора могла потеряться.
        assert_eq!(f.out(None, Some(false)), None);
        assert_eq!(f.settle(), (0, true));
    }
    #[test]
    fn first_is_always_key_and_patience_ends() {
        let mut f = Flow::default();
        for i in 0..40i64 {
            assert!(!f.hopeless() || i >= 30);
            f.put(i * 1000, i);
            assert_eq!(f.out(Some(i * 1000), Some(false)), None);
        }
        assert!(f.hopeless());
        f.put(99_000, 99);
        assert_eq!(f.out(Some(99_000), Some(true)), Some((99, 0)));
        assert!(!f.hopeless());
    }
}
