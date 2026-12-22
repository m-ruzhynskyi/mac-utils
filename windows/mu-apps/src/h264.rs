//! Поток H.264 (Annex B): полный кадр всегда должен нести свои SPS и PPS, взятые из самого потока.

/// Блоки NAL без стартовых кодов.
pub fn nals(data: &[u8]) -> Vec<&[u8]> {
    let mut starts = vec![];
    let mut i = 0;
    while i + 3 <= data.len() {
        if data[i..i + 3] == [0, 0, 1] {
            starts.push(i);
            i += 3;
        } else {
            i += 1;
        }
    }
    let mut v = vec![];
    for (k, &s) in starts.iter().enumerate() {
        let mut end = starts.get(k + 1).copied().unwrap_or(data.len());
        // Нули перед следующим стартовым кодом к блоку не относятся.
        while end > s + 3 && data[end - 1] == 0 {
            end -= 1;
        }
        if end > s + 3 {
            v.push(&data[s + 3..end]);
        }
    }
    v
}

#[derive(Default)]
pub struct Stream {
    sps: Vec<u8>,
    pps: Vec<u8>,
    /// Описание от кодировщика: берём, только если в самом потоке его нет.
    hint: (Vec<u8>, Vec<u8>),
}
pub struct Unit {
    pub data: Vec<u8>,
    pub key: bool,
}
impl Stream {
    pub fn has_header(&self) -> bool {
        !self.sps.is_empty() && !self.pps.is_empty()
    }
    pub fn set_hint(&mut self, blob: &[u8]) {
        for n in nals(blob) {
            match n[0] & 31 {
                7 => self.hint.0 = n.to_vec(),
                8 => self.hint.1 = n.to_vec(),
                _ => {}
            }
        }
    }
    /// Один сжатый кадр в виде для отправки. None — показывать нечего или его не с чем раскодировать.
    pub fn unit(&mut self, raw: &[u8]) -> Option<Unit> {
        let all = nals(raw);
        let mut header = (false, false);
        for n in &all {
            match n[0] & 31 {
                7 => (self.sps, header.0) = (n.to_vec(), true),
                8 => (self.pps, header.1) = (n.to_vec(), true),
                _ => {}
            }
        }
        let key = all.iter().any(|n| n[0] & 31 == 5);
        if !all.iter().any(|n| matches!(n[0] & 31, 1 | 5)) {
            return None;
        }
        let mut data = Vec::with_capacity(raw.len() + 64);
        let mut put = |n: &[u8]| {
            data.extend_from_slice(&[0, 0, 0, 1]);
            data.extend_from_slice(n);
        };
        if key && header != (true, true) {
            let sps = if self.sps.is_empty() { &self.hint.0 } else { &self.sps };
            let pps = if self.pps.is_empty() { &self.hint.1 } else { &self.pps };
            if sps.is_empty() || pps.is_empty() {
                return None;
            }
            put(sps);
            put(pps);
            all.iter().filter(|n| !matches!(n[0] & 31, 7..=9)).for_each(|n| put(n));
        } else {
            // Разделители кадров (9) получателю не нужны, остальное — как есть.
            all.iter().filter(|n| n[0] & 31 != 9).for_each(|n| put(n));
        }
        Some(Unit { data, key })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const SPS: &[u8] = &[0, 0, 0, 1, 0x67, 77, 0, 40, 9];
    const PPS: &[u8] = &[0, 0, 1, 0x68, 0xEE];
    const AUD: &[u8] = &[0, 0, 0, 1, 9, 0x10];
    const IDR: &[u8] = &[0, 0, 1, 0x65, 1, 2];
    const P: &[u8] = &[0, 0, 0, 1, 0x41, 7];

    fn kinds(u: &Unit) -> Vec<u8> {
        nals(&u.data).iter().map(|n| n[0] & 31).collect()
    }

    #[test]
    fn header_goes_with_every_key_frame() {
        let mut s = Stream::default();
        s.set_hint(&[&[0, 0, 0, 1, 0x67, 1, 1], PPS].concat());
        let u = s.unit(&[AUD, SPS, PPS, IDR].concat()).unwrap();
        assert!(u.key && kinds(&u) == [7, 8, 5] && s.has_header());
        assert_eq!(kinds(&s.unit(&[AUD, P].concat()).unwrap()), [1]);
        // Второй полный кадр без описания: добавляем то, что было в потоке, а не подсказку.
        let u = s.unit(IDR).unwrap();
        assert_eq!(kinds(&u), [7, 8, 5]);
        assert_eq!(nals(&u.data)[0], &SPS[4..]);
    }

    #[test]
    fn hint_only_when_stream_is_silent() {
        let mut s = Stream::default();
        assert!(s.unit(IDR).is_none());
        s.set_hint(&[SPS, PPS].concat());
        assert_eq!(kinds(&s.unit(IDR).unwrap()), [7, 8, 5]);
        assert!(!s.has_header());
    }

    #[test]
    fn garbage() {
        let mut s = Stream::default();
        for d in [&[][..], &[0, 0, 1], &[0, 0, 0, 1, 0, 0, 1], &[1, 2, 3], SPS] {
            assert!(s.unit(d).is_none());
        }
        assert_eq!(nals(&[0, 0, 1, 0x65, 5, 0, 0, 0, 1, 0x41]), [&[0x65, 5][..], &[0x41]]);
    }
}
